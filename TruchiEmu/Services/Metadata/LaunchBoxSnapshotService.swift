import Foundation

/// Reads the LaunchBox snapshot that ships inside the app.
///
/// The snapshot holds the metadata of every game of the LaunchBox GamesDB. The
/// file is small. The app installs the file on the first run. The app never
/// downloads the full database without the user's action.
@MainActor
final class LaunchBoxSnapshotService: ObservableObject {
    static let shared = LaunchBoxSnapshotService()

    @Published private(set) var isInstalled = false
    @Published private(set) var buildDate: Date?
    @Published private(set) var isRefreshingFullDatabase = false

    /// The number of days between two full database refreshes.
    static let fullDatabaseRefreshIntervalDays = 30

    /// The size of the download of the full database.
    static let fullDatabaseDownloadSize = "110 MB"

    private static let fullDatabaseRefreshKey = "launchbox_full_database_refresh"

    private var index: [String: [LaunchBoxSnapshotEntry]] = [:]
    private var isLoaded = false

    /// The games of the snapshot with their search names.
    private var searchableEntries: [(name: String, entry: LaunchBoxSnapshotEntry)]?

    private init() {}

    // MARK: - Full database

    /// The date of the last refresh of the full database.
    var fullDatabaseLastRefresh: Date? {
        let interval = AppSettings.getDouble(Self.fullDatabaseRefreshKey, defaultValue: 0)
        guard interval > 0 else { return nil }
        return Date(timeIntervalSince1970: interval)
    }

    /// True when the user may refresh the full database now.
    ///
    /// The app refuses a second refresh within 30 days. The full database is
    /// large, and the servers of LaunchBox must not receive too many requests.
    var canRefreshFullDatabase: Bool {
        guard !isRefreshingFullDatabase else { return false }
        guard let last = fullDatabaseLastRefresh else { return true }
        let interval = TimeInterval(Self.fullDatabaseRefreshIntervalDays) * 86_400
        return Date().timeIntervalSince(last) > interval
    }

    /// The date when the user may refresh the full database again.
    var nextFullDatabaseRefreshDate: Date? {
        guard let last = fullDatabaseLastRefresh else { return nil }
        let interval = TimeInterval(Self.fullDatabaseRefreshIntervalDays) * 86_400
        return last.addingTimeInterval(interval)
    }

    /// Downloads the full database and reads it.
    ///
    /// The method does nothing when the user refreshed the full database less
    /// than 30 days ago.
    @discardableResult
    func refreshFullDatabase() async -> Bool {
        guard canRefreshFullDatabase else { return false }
        isRefreshingFullDatabase = true
        defer { isRefreshingFullDatabase = false }

        let ok = await LaunchBoxMetadataService.shared.downloadAndParseIfNeeded(force: true)
        guard ok else { return false }
        AppSettings.setDouble(Self.fullDatabaseRefreshKey, value: Date().timeIntervalSince1970)
        return true
    }

    // MARK: - Files

    /// The folder of the LaunchBox data.
    private var storageDir: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("TruchiEmu/LaunchBox", isDirectory: true)
    }

    /// The file of the snapshot on the disk.
    private var snapshotURL: URL {
        storageDir.appendingPathComponent("launchbox-metadata.zlib")
    }

    /// The file of the snapshot inside the app.
    private var bundledURL: URL? {
        Bundle.main.url(forResource: "launchbox-metadata", withExtension: "zlib")
    }

    /// The file of the snapshot that the app reads. The app uses the file on
    /// the disk. It uses the file of the app when the file on the disk is not
    /// there.
    private var snapshotFileURL: URL {
        if FileManager.default.fileExists(atPath: snapshotURL.path) { return snapshotURL }
        return bundledURL ?? snapshotURL
    }

    // MARK: - Install

    /// Installs the snapshot of the app on the disk. The method does nothing
    /// when the file is already there.
    @discardableResult
    func installBundledSnapshotIfNeeded() -> Bool {
        guard let bundledURL else { return false }
        if FileManager.default.fileExists(atPath: snapshotURL.path) {
            isInstalled = true
            return true
        }
        do {
            try FileManager.default.createDirectory(at: storageDir, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: bundledURL, to: snapshotURL)
            isInstalled = true
            #if LOG_DEBUG
            LoggerService.debug(category: "LaunchBoxMD", "Installed the bundled LaunchBox snapshot")
            #endif
            return true
        } catch {
            #if LOG_DEBUG
            LoggerService.debug(category: "LaunchBoxMD", "Could not install the LaunchBox snapshot: \(error)")
            #endif
            return false
        }
    }

    /// Removes the snapshot from the disk.
    func removeSnapshot() {
        try? FileManager.default.removeItem(at: snapshotURL)
        isInstalled = false
        index = [:]
        isLoaded = false
    }

    // MARK: - Read

    /// True when the app can read the snapshot.
    var isAvailable: Bool {
        FileManager.default.fileExists(atPath: snapshotURL.path)
    }

    /// The number of games in the snapshot.
    var gameCount: Int {
        loadIndex().values.reduce(0) { $0 + $1.count }
    }

    /// The game of the snapshot that matches a name and a platform.
    func entry(for name: String, platform: String) -> LaunchBoxSnapshotEntry? {
        LaunchBoxSnapshotMatcher.entry(for: name, platform: platform, in: loadIndex())
    }

    /// The games of the snapshot that match a query. The search looks in all
    /// platforms. The method reads the file off the main thread the first
    /// time. The method also searches off the main thread.
    func games(matching query: String, limit: Int) async -> [LaunchBoxSnapshotEntry] {
        let tokens = LaunchBoxSnapshotMatcher.searchTokens(query)
        guard !tokens.isEmpty else { return [] }

        if searchableEntries == nil {
            let url = snapshotFileURL
            let entries = await Task.detached(priority: .userInitiated) {
                Self.readEntries(at: url)
            }.value
            searchableEntries = entries.map { (LaunchBoxSnapshotMatcher.normalize($0.name), $0) }
        }

        guard let searchableEntries else { return [] }
        return await Task.detached(priority: .userInitiated) {
            var results: [LaunchBoxSnapshotEntry] = []
            for (name, entry) in searchableEntries {
                guard tokens.allSatisfy({ GameMatchCandidate.containsWord(name, startingWith: $0) }) else { continue }
                results.append(entry)
                if results.count >= limit { break }
            }
            return results
        }.value
    }

    /// Reads the file and builds the index. The method reads the file only
    /// once.
    private func loadIndex() -> [String: [LaunchBoxSnapshotEntry]] {
        if isLoaded { return index }
        isLoaded = true

        var result: [String: [LaunchBoxSnapshotEntry]] = [:]
        for entry in Self.readEntries(at: snapshotFileURL) {
            result[entry.normalizedPlatform, default: []].append(entry)
        }
        index = result
        return result
    }

    /// Reads the snapshot file and builds the list of games. The method works
    /// outside the main actor, so the app can read the file on a background
    /// thread.
    nonisolated static func readEntries(at url: URL) -> [LaunchBoxSnapshotEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        guard let raw = CompressedData.inflate(data) else { return [] }
        guard let payload = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let rows = payload["games"] as? [[Any?]]
        else { return [] }

        var result: [LaunchBoxSnapshotEntry] = []
        result.reserveCapacity(rows.count)
        for row in rows {
            let entry = LaunchBoxSnapshotEntry(row: row)
            guard !entry.name.isEmpty else { continue }
            result.append(entry)
        }
        return result
    }

    // MARK: - Helpers

}
