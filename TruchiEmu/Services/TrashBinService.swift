import Foundation
import Combine

// A file or folder that the Storage Health tool moved into the app-owned trash.
// The payload lives at Trash/<id>/payload and this record at Trash/<id>/item.json.
struct TrashedItem: Codable, Identifiable, Hashable {
    let id: UUID
    let originalPath: String
    let category: String
    let displayName: String
    let deletedAt: Date
    let sizeBytes: Int64
    let isDirectory: Bool

    var originalURL: URL { URL(fileURLWithPath: originalPath) }
    var expiresAt: Date { deletedAt.addingTimeInterval(TrashBinService.retentionInterval) }
    var daysRemaining: Int {
        max(0, Int(ceil(expiresAt.timeIntervalSinceNow / 86_400)))
    }
}

// One file or folder to move into the app trash. The scan already measured the
// size, so pass it in and skip a second full directory walk.
struct TrashRequest: Sendable {
    let url: URL
    let category: String
    let sizeBytes: Int64
}

// App-owned trash. Files stay here for 30 days, then a purge deletes them.
// Unlike the macOS Trash, this bin has an in-app restore list.
//
// Every filesystem call runs off the main thread. The published `items` list is
// updated in memory after each operation, so the Trash folder is only read once
// (at launch or when the sheet first opens), never after every single move.
@MainActor
final class TrashBinService: ObservableObject {
    static let shared = TrashBinService()

    nonisolated static var retentionDays: Int { 30 }
    nonisolated static var retentionInterval: TimeInterval { TimeInterval(retentionDays) * 86_400 }

    @Published private(set) var items: [TrashedItem] = []

    private let fileManager = FileManager.default
    private var hasLoaded = false

    nonisolated static var rootDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("TruchiEmu/Trash", isDirectory: true)
    }

    private init() {
        try? fileManager.createDirectory(at: Self.rootDirectory, withIntermediateDirectories: true)
    }

    // MARK: - Move into the app trash

    // Moves every request into its own trash entry, off the main thread. The new
    // entries are merged into `items`; the folder is not read again.
    @discardableResult
    func moveToTrash(_ requests: [TrashRequest]) async -> Int {
        guard !requests.isEmpty else { return 0 }
        let moved = await Task.detached(priority: .userInitiated) {
            Self.performMoveToTrash(requests)
        }.value
        guard !moved.isEmpty else { return 0 }
        items.append(contentsOf: moved)
        items.sort { $0.deletedAt > $1.deletedAt }
        LoggerService.info(category: "StorageHealth", "Batch: \(moved.count) file(s) moved to app trash.")
        return moved.count
    }

    nonisolated private static func performMoveToTrash(_ requests: [TrashRequest]) -> [TrashedItem] {
        let fm = FileManager.default
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var moved: [TrashedItem] = []

        for request in requests {
            let url = request.url
            guard fm.fileExists(atPath: url.path) else { continue }
            let id = UUID()
            let entryDir = entryDirectory(for: id)
            let payload = entryDir.appendingPathComponent("payload")
            do {
                try fm.createDirectory(at: entryDir, withIntermediateDirectories: true)
                let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                // Reuse the size from the scan; only measure when it is unknown.
                let size = request.sizeBytes > 0
                    ? request.sizeBytes
                    : (isDirectory ? directorySize(url) : fileSize(url))
                try moveItem(from: url, to: payload)

                let item = TrashedItem(
                    id: id,
                    originalPath: url.path,
                    category: request.category,
                    displayName: url.lastPathComponent,
                    deletedAt: Date(),
                    sizeBytes: size,
                    isDirectory: isDirectory
                )
                try encoder.encode(item).write(
                    to: entryDir.appendingPathComponent("item.json"),
                    options: .atomic
                )
                moved.append(item)
                LoggerService.info(
                    category: "StorageHealth",
                    "Moved to app trash: \(url.path) (\(size.formattedByteSize), \(request.category))"
                )
            } catch {
                LoggerService.error(category: "StorageHealth", "Failed to move \(url.path) to app trash: \(error)")
                // Never lose the file: put the payload back where it came from.
                if fm.fileExists(atPath: payload.path), !fm.fileExists(atPath: url.path) {
                    try? moveItem(from: payload, to: url)
                }
                try? fm.removeItem(at: entryDir)
            }
        }
        return moved
    }

    // Moves every URL to the macOS Trash, off the main thread.
    @discardableResult
    func moveToSystemTrash(_ urls: [URL]) async -> Int {
        guard !urls.isEmpty else { return 0 }
        let moved = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var moved = 0
            for url in urls where fm.fileExists(atPath: url.path) {
                do {
                    try fm.trashItem(at: url, resultingItemURL: nil)
                    moved += 1
                    LoggerService.info(category: "StorageHealth", "Moved to Mac Trash: \(url.path)")
                } catch {
                    LoggerService.error(category: "StorageHealth", "Failed to move \(url.path) to Mac Trash: \(error)")
                }
            }
            return moved
        }.value
        if moved > 0 {
            LoggerService.info(category: "StorageHealth", "Batch: \(moved) file(s) moved to Mac Trash.")
        }
        return moved
    }

    // MARK: - Restore

    // Moves the payload back to its original path. If something already lives
    // there, a numbered "(restored)" name is used instead of overwriting.
    @discardableResult
    func restore(_ item: TrashedItem) async -> Bool {
        let destination = await Task.detached(priority: .userInitiated) {
            Self.performRestore(item)
        }.value
        guard let destination else { return false }
        items.removeAll { $0.id == item.id }
        LoggerService.info(
            category: "StorageHealth",
            "Restored from app trash: \(destination.path) (\(item.sizeBytes.formattedByteSize))"
        )
        return true
    }

    nonisolated private static func performRestore(_ item: TrashedItem) -> URL? {
        let fm = FileManager.default
        let payload = payloadURL(for: item.id)
        guard fm.fileExists(atPath: payload.path) else {
            LoggerService.error(category: "StorageHealth", "Trash payload missing for \(item.displayName)")
            return nil
        }

        let destination = uniqueDestination(for: item.originalURL, isDirectory: item.isDirectory)
        do {
            try fm.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try moveItem(from: payload, to: destination)
            try? fm.removeItem(at: entryDirectory(for: item.id))
            return destination
        } catch {
            LoggerService.error(category: "StorageHealth", "Failed to restore \(item.displayName): \(error)")
            return nil
        }
    }

    // MARK: - Delete

    func deletePermanently(_ item: TrashedItem) async {
        await Task.detached(priority: .userInitiated) {
            try? FileManager.default.removeItem(at: Self.entryDirectory(for: item.id))
        }.value
        items.removeAll { $0.id == item.id }
        LoggerService.info(
            category: "StorageHealth",
            "Deleted from app trash: \(item.originalPath) (\(item.sizeBytes.formattedByteSize))"
        )
    }

    func emptyTrash() async {
        let count = items.count
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            try? fm.removeItem(at: Self.rootDirectory)
            try? fm.createDirectory(at: Self.rootDirectory, withIntermediateDirectories: true)
        }.value
        items = []
        LoggerService.info(category: "StorageHealth", "Emptied app trash: \(count) item(s).")
    }

    // Deletes entries older than the retention window.
    func purgeExpired() async {
        if !hasLoaded { await reload() }
        let expired = items.filter { Date().timeIntervalSince($0.deletedAt) > Self.retentionInterval }
        guard !expired.isEmpty else { return }

        await Task.detached(priority: .utility) {
            let fm = FileManager.default
            for item in expired {
                try? fm.removeItem(at: Self.entryDirectory(for: item.id))
                LoggerService.info(category: "StorageHealth", "Purged expired trash item: \(item.originalPath)")
            }
        }.value

        let ids = Set(expired.map { $0.id })
        items.removeAll { ids.contains($0.id) }
        LoggerService.info(category: "StorageHealth", "Purged \(expired.count) expired trash item(s).")
    }

    // MARK: - Load

    // Reads every trash entry off the main thread, then publishes on main.
    func reload() async {
        let loaded = await Task.detached(priority: .utility) {
            Self.loadItems()
        }.value
        items = loaded
        hasLoaded = true
    }

    nonisolated private static func loadItems() -> [TrashedItem] {
        let fm = FileManager.default
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        guard let entries = try? fm.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var loaded: [TrashedItem] = []
        loaded.reserveCapacity(entries.count)
        for entry in entries {
            guard (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            guard let data = try? Data(contentsOf: entry.appendingPathComponent("item.json")) else { continue }
            guard let item = try? decoder.decode(TrashedItem.self, from: data) else { continue }
            loaded.append(item)
        }
        return loaded.sorted { $0.deletedAt > $1.deletedAt }
    }

    // MARK: - Paths

    nonisolated private static func entryDirectory(for id: UUID) -> URL {
        rootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    nonisolated private static func payloadURL(for id: UUID) -> URL {
        entryDirectory(for: id).appendingPathComponent("payload")
    }

    // MARK: - Helpers

    nonisolated private static func uniqueDestination(for original: URL, isDirectory: Bool) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: original.path) else { return original }

        let directory = original.deletingLastPathComponent()
        let base = isDirectory ? original.lastPathComponent : original.deletingPathExtension().lastPathComponent
        let ext = isDirectory ? "" : original.pathExtension

        func candidateName(_ suffix: String) -> String {
            ext.isEmpty ? base + suffix : base + suffix + "." + ext
        }

        for index in 1...999 {
            let suffix = index == 1 ? " (restored)" : " (restored \(index))"
            let candidate = directory.appendingPathComponent(candidateName(suffix))
            if !fm.fileExists(atPath: candidate.path) { return candidate }
        }
        return directory.appendingPathComponent(candidateName("-\(UUID().uuidString)"))
    }

    // FileManager.moveItem fails across volumes. Fall back to copy + delete.
    nonisolated private static func moveItem(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        do {
            try fm.moveItem(at: source, to: destination)
        } catch {
            try fm.copyItem(at: source, to: destination)
            try fm.removeItem(at: source)
        }
    }

    nonisolated static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }

    nonisolated static func directorySize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
        if !isDirectory.boolValue { return fileSize(url) }

        var total: Int64 = 0
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               values.isRegularFile == true,
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }
}
