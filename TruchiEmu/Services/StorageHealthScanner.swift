import Foundation
import Combine

// MARK: - Category

enum OrphanCategory: String, CaseIterable, Identifiable, Sendable {
    case saveStates
    case saveFiles
    case boxArt
    case titleScreens
    case screenshots
    case thumbnails
    case holoMasks
    case bezels
    case cheats
    case extractedCache
    case cores

    var id: String { rawValue }

    var localizationKey: String { "storage.category.\(rawValue)" }

    var icon: String {
        switch self {
        case .saveStates: return "externaldrive.fill"
        case .saveFiles: return "memorychip"
        case .boxArt: return "photo.stack.fill"
        case .titleScreens: return "text.below.photo"
        case .screenshots: return "camera.fill"
        case .thumbnails: return "square.grid.2x2.fill"
        case .holoMasks: return "sparkles"
        case .bezels: return "rectangle.on.rectangle"
        case .cheats: return "wand.and.stars"
        case .extractedCache: return "internaldrive"
        case .cores: return "cpu.fill"
        }
    }
}

// MARK: - Item

// One deletable unit. Most categories have a single URL; save states group the
// state file, its thumbnail, and its metadata sidecar; extracted archives and
// broken core folders use a directory URL.
struct StorageOrphanItem: Identifiable, Hashable, Sendable {
    let id: String
    let category: OrphanCategory
    let title: String
    // System ID, source archive path, or another raw context string.
    let subtitle: String
    // Localization key that explains why the item is orphaned.
    let reasonKey: String
    let urls: [URL]
    let sizeBytes: Int64
    let fileCount: Int

    var primaryURL: URL { urls.first ?? URL(fileURLWithPath: "/") }
}

// MARK: - Snapshot

// Immutable value snapshot of everything the background scan needs, so the
// filesystem walk never touches @MainActor state.
struct StorageScanSnapshot: Sendable {
    struct ROMInfo: Sendable {
        let id: String
        let systemID: String
        let displayName: String
        let path: URL
        let boxArtDir: URL
        // Lowercased name variants used for box art prefixes, cheats, saves.
        let stems: [String]
        let ownedArtPaths: [String]
        let bezelNames: [String]
        let saveTokens: [String]
    }

    struct StateGroup: Sendable {
        let systemID: String
        let prefix: String
        let displayName: String
        let files: [URL]
    }

    let roms: [ROMInfo]
    let stateGroups: [StateGroup]
    let libraryFolders: [URL]
    let bezelRoot: URL?
    let installedCorePaths: [String]
    let runningGamePaths: [String]
    let skipCores: Bool

    let statesDirectory: URL
    let savefilesDirectory: URL
    let holoMasksDirectory: URL
    let cheatsRoots: [URL]
    let coresDirectory: URL
    let extractedCacheDirectory: URL
}

// MARK: - Scanner

@MainActor
final class StorageHealthScanner: ObservableObject {
    @Published private(set) var items: [StorageOrphanItem] = []
    @Published private(set) var isScanning = false
    @Published private(set) var hasScanned = false

    private let saveManager = SaveStateManager()

    var totalSize: Int64 { items.reduce(0) { $0 + $1.sizeBytes } }

    func count(for category: OrphanCategory) -> Int {
        items.reduce(0) { $0 + ($1.category == category ? 1 : 0) }
    }

    func items(for category: OrphanCategory) -> [StorageOrphanItem] {
        items.filter { $0.category == category }
    }

    func removeItems(withIDs ids: Set<String>) {
        guard !ids.isEmpty else { return }
        items.removeAll { ids.contains($0.id) }
    }

    func scan(library: ROMLibrary, coreManager: CoreManager) async {
        guard !isScanning else { return }
        isScanning = true
        let snapshot = makeSnapshot(library: library, coreManager: coreManager)
        let found = await Task.detached(priority: .utility) {
            Self.performScan(snapshot)
        }.value
        items = found
        hasScanned = true
        isScanning = false
    }

    // MARK: - Snapshot (main actor)

    private func makeSnapshot(library: ROMLibrary, coreManager: CoreManager) -> StorageScanSnapshot {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let truchiRoot = appSupport.appendingPathComponent("TruchiEmu", isDirectory: true)

        let roms = library.roms.map { makeROMInfo($0) }

        let refs = library.roms.map { $0.stableRomRef }
        let orphanGroups = SaveStateReconciler.shared.unlinked(roms: refs)
        let stateGroups = orphanGroups.map { group -> StorageScanSnapshot.StateGroup in
            let dir = saveManager.systemDirectory(systemID: group.systemID)
            return StorageScanSnapshot.StateGroup(
                systemID: group.systemID,
                prefix: group.prefix,
                displayName: group.displayName,
                files: group.files.map { dir.appendingPathComponent($0) }
            )
        }

        let installedPaths = coreManager.installedCores.flatMap { core in
            core.installedVersions.map { $0.dylibPath.path }
        }

        return StorageScanSnapshot(
            roms: roms,
            stateGroups: stateGroups,
            libraryFolders: library.primaryFolders.map { $0.url },
            bezelRoot: BezelStorageManager.shared.bezelRootDirectory,
            installedCorePaths: installedPaths,
            runningGamePaths: Array(RunningGamesTracker.shared.runningGames.keys),
            skipCores: coreManager.isDownloadingCore,
            statesDirectory: SaveDirectoryManager.shared.statesDirectory,
            savefilesDirectory: SaveDirectoryManager.shared.savefilesDirectory,
            holoMasksDirectory: HoloSaliencyService.storageDirectory,
            cheatsRoots: [CheatAutoLoader.systemCheatsDirectory, CheatAutoLoader.downloadedCheatsDirectory],
            coresDirectory: truchiRoot.appendingPathComponent("Cores", isDirectory: true),
            extractedCacheDirectory: truchiRoot.appendingPathComponent("ExtractedROMs", isDirectory: true)
        )
    }

    private func makeROMInfo(_ rom: ROM) -> StorageScanSnapshot.ROMInfo {
        let pathStem = rom.path.deletingPathExtension().lastPathComponent
        var rawStems: [String] = [
            rom.effectiveFilenameStem,
            pathStem,
            rom.displayName
        ]
        if let inner = rom.innerROMPath, !inner.isEmpty {
            rawStems.append(URL(fileURLWithPath: inner).deletingPathExtension().lastPathComponent)
        }
        if let title = rom.metadata?.title { rawStems.append(title) }
        if let custom = rom.customName { rawStems.append(custom) }

        var stems = Set<String>()
        for raw in rawStems {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            stems.insert(trimmed.lowercased())
            stems.insert(saveManager.safeGameStateName(trimmed).lowercased())
            stems.insert(LibretroThumbnailResolver.libretroFilesystemSafeName(trimmed).lowercased())
            // Region/language tags often differ between the ROM name and the
            // art/cheat name ("Game (USA)" vs "Game").
            let stripped = GameNameFormatter.stripTags(trimmed)
            if !stripped.isEmpty {
                stems.insert(stripped.lowercased())
                stems.insert(saveManager.safeGameStateName(stripped).lowercased())
            }
        }

        var artPaths = [rom.boxArtLocalPath, rom.titleScreenLocalPath]
        artPaths.append(contentsOf: rom.screenshotPaths)
        let ownedArt = artPaths
            .map { $0.standardizedFileURL.path }
            .filter { !$0.isEmpty && $0 != "/" }

        var saveTokens = stems
        saveTokens.insert(rom.stableFileToken.lowercased())
        saveTokens.insert(rom.stableStemToken.lowercased())

        let bezelStorage = BezelStorageManager.shared
        var bezelNames = Set<String>()
        for raw in rawStems where !raw.isEmpty {
            bezelNames.insert(raw.lowercased())
            bezelNames.insert(bezelStorage.sanitizeFilename(raw).lowercased())
            bezelNames.insert(bezelStorage.sanitizeFilename(GameNameFormatter.stripTags(raw)).lowercased())
        }
        let selectedBezel = rom.settings.bezelFileName
        if !selectedBezel.isEmpty, selectedBezel != "none" {
            let stem = URL(fileURLWithPath: selectedBezel).deletingPathExtension().lastPathComponent
            bezelNames.insert(selectedBezel.lowercased())
            bezelNames.insert(stem.lowercased())
            bezelNames.insert(bezelStorage.sanitizeFilename(stem).lowercased())
        }

        return StorageScanSnapshot.ROMInfo(
            id: rom.id.uuidString,
            systemID: rom.systemID ?? "default",
            displayName: rom.displayName,
            path: rom.path,
            boxArtDir: rom.path.deletingLastPathComponent().appendingPathComponent("boxart", isDirectory: true),
            stems: Array(stems),
            ownedArtPaths: ownedArt,
            bezelNames: Array(bezelNames),
            saveTokens: Array(saveTokens)
        )
    }

    // MARK: - Filesystem scan (background)

    nonisolated private static func performScan(_ snapshot: StorageScanSnapshot) -> [StorageOrphanItem] {
        var found: [StorageOrphanItem] = []
        found += scanSaveStates(snapshot)
        found += scanSaveFiles(snapshot)
        let art = scanArt(snapshot)
        found += art.items
        found += art.thumbnails
        found += scanHoloMasks(snapshot)
        found += scanBezels(snapshot)
        found += scanCheats(snapshot)
        found += scanExtractedCache(snapshot)
        found += scanCores(snapshot)

        return found.sorted {
            if $0.category != $1.category {
                return OrphanCategory.allCases.firstIndex(of: $0.category)! < OrphanCategory.allCases.firstIndex(of: $1.category)!
            }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    // MARK: Save states

    nonisolated private static func scanSaveStates(_ snapshot: StorageScanSnapshot) -> [StorageOrphanItem] {
        snapshot.stateGroups.compactMap { group -> StorageOrphanItem? in
            guard !group.files.isEmpty else { return nil }
            let size = group.files.reduce(Int64(0)) { $0 + TrashBinService.fileSize($1) }
            return StorageOrphanItem(
                id: "saveStates|\(group.systemID)|\(group.prefix)",
                category: .saveStates,
                title: group.displayName,
                subtitle: group.systemID,
                reasonKey: "storage.reason.noParent",
                urls: group.files,
                sizeBytes: size,
                fileCount: group.files.count
            )
        }
    }

    // MARK: SRAM / battery saves

    nonisolated private static func scanSaveFiles(_ snapshot: StorageScanSnapshot) -> [StorageOrphanItem] {
        let extensions: Set<String> = [
            "srm", "sav", "dsv", "rtc", "eep", "fla", "mpk", "nv", "sra",
            "mcd", "bcr", "bkr", "ps2", "psx", "gme", "vmp", "vms", "ram", "smp"
        ]
        var owned = Set<String>()
        for rom in snapshot.roms {
            for token in rom.saveTokens {
                let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                owned.insert(trimmed)
                owned.insert(trimmed.replacingOccurrences(of: "_", with: " "))
            }
        }

        return contents(of: snapshot.savefilesDirectory).compactMap { file in
            guard !isDirectory(file), extensions.contains(file.pathExtension.lowercased()) else { return nil }
            let stem = file.deletingPathExtension().lastPathComponent.lowercased()
            guard !owned.contains(stem) else { return nil }
            return StorageOrphanItem(
                id: "saveFiles|\(file.path)",
                category: .saveFiles,
                title: file.deletingPathExtension().lastPathComponent,
                subtitle: "",
                reasonKey: "storage.reason.noParent",
                urls: [file],
                sizeBytes: TrashBinService.fileSize(file),
                fileCount: 1
            )
        }
    }

    // MARK: Box art, title screens, screenshots, thumbnails

    nonisolated private static func scanArt(_ snapshot: StorageScanSnapshot) -> (items: [StorageOrphanItem], thumbnails: [StorageOrphanItem]) {
        let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "bmp", "tif", "tiff"]
        let thumbSuffixes = ["_tiny", "_small", "_medium", "_large"]

        var boxartDirs = Set<URL>()
        for rom in snapshot.roms {
            boxartDirs.insert(rom.boxArtDir.standardizedFileURL)
        }
        for folder in snapshot.libraryFolders {
            discoverBoxartDirectories(in: folder, into: &boxartDirs)
        }

        var prefixesByDir: [String: [String]] = [:]
        for rom in snapshot.roms {
            let key = rom.boxArtDir.standardizedFileURL.path
            prefixesByDir[key, default: []].append(contentsOf: rom.stems)
        }
        let ownedExactPaths = Set(snapshot.roms.flatMap { $0.ownedArtPaths })

        var items: [StorageOrphanItem] = []
        var thumbnails: [StorageOrphanItem] = []

        for dir in boxartDirs.sorted(by: { $0.path < $1.path }) {
            let files = contents(of: dir).filter { !isDirectory($0) }
            guard !files.isEmpty else { continue }
            let prefixes = prefixesByDir[dir.standardizedFileURL.path] ?? []
            let folderName = dir.deletingLastPathComponent().lastPathComponent

            var artBases = Set<String>()
            for file in files {
                artBases.insert(file.deletingPathExtension().lastPathComponent.lowercased())
            }

            for file in files where imageExtensions.contains(file.pathExtension.lowercased()) {
                let path = file.standardizedFileURL.path
                if ownedExactPaths.contains(path) { continue }

                let stem = file.deletingPathExtension().lastPathComponent
                let lowerStem = stem.lowercased()
                if prefixes.contains(where: { lowerStem.hasPrefix($0) }) { continue }

                let (category, title) = classifyArtFile(stem: stem)
                items.append(StorageOrphanItem(
                    id: "\(category.rawValue)|\(path)",
                    category: category,
                    title: title,
                    subtitle: folderName,
                    reasonKey: "storage.reason.noParent",
                    urls: [file],
                    sizeBytes: TrashBinService.fileSize(file),
                    fileCount: 1
                ))
            }

            let thumbsDir = dir.appendingPathComponent("te_thumbs", isDirectory: true)
            for thumb in contents(of: thumbsDir) where !isDirectory(thumb) && thumb.pathExtension.lowercased() == "jpg" {
                let stem = thumb.deletingPathExtension().lastPathComponent
                var base = stem
                for suffix in thumbSuffixes where base.hasSuffix(suffix) {
                    base = String(base.dropLast(suffix.count))
                    break
                }
                guard !artBases.contains(base.lowercased()) else { continue }
                thumbnails.append(StorageOrphanItem(
                    id: "thumbnails|\(thumb.standardizedFileURL.path)",
                    category: .thumbnails,
                    title: base,
                    subtitle: folderName,
                    reasonKey: "storage.reason.missingBoxArtSource",
                    urls: [thumb],
                    sizeBytes: TrashBinService.fileSize(thumb),
                    fileCount: 1
                ))
            }
        }

        return (items, thumbnails)
    }

    nonisolated private static func classifyArtFile(stem: String) -> (OrphanCategory, String) {
        if stem.range(of: #"_snap_\d+$"#, options: .regularExpression) != nil {
            let title = stem.replacingOccurrences(of: #"_snap_\d+$"#, with: "", options: .regularExpression)
            return (.screenshots, title)
        }
        if stem.hasSuffix("_title") {
            return (.titleScreens, String(stem.dropLast("_title".count)))
        }
        if stem.hasSuffix("_boxart") {
            return (.boxArt, String(stem.dropLast("_boxart".count)))
        }
        return (.boxArt, stem)
    }

    nonisolated private static func discoverBoxartDirectories(in root: URL, into dirs: inout Set<URL>) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return }

        for case let url as URL in enumerator {
            guard isDirectory(url) else { continue }
            let name = url.lastPathComponent.lowercased()
            if name == "boxart" {
                dirs.insert(url.standardizedFileURL)
                enumerator.skipDescendants()
            } else if name == "te_thumbs" || name == "bezels" || name == ".git" {
                enumerator.skipDescendants()
            }
        }
    }

    // MARK: Holo masks

    nonisolated private static func scanHoloMasks(_ snapshot: StorageScanSnapshot) -> [StorageOrphanItem] {
        let roles: Set<String> = ["hero", "title", "chrome", "background"]
        let romIDs = Set(snapshot.roms.map { $0.id })
        var groups: [String: [URL]] = [:]

        for file in contents(of: snapshot.holoMasksDirectory) where !isDirectory(file) {
            let name = file.lastPathComponent
            let romID: String
            if name.hasSuffix(".failed") {
                romID = String(name.dropLast(".failed".count))
            } else {
                let base = file.deletingPathExtension().lastPathComponent
                if base.hasSuffix(".preview") {
                    romID = String(base.dropLast(".preview".count))
                } else if let range = base.range(of: "_", options: .backwards),
                          roles.contains(String(base[range.upperBound...])) {
                    romID = String(base[..<range.lowerBound])
                } else {
                    romID = base
                }
            }
            groups[romID, default: []].append(file)
        }

        return groups.compactMap { (romID, files) -> StorageOrphanItem? in
            guard !romIDs.contains(romID) else { return nil }
            let size = files.reduce(Int64(0)) { $0 + TrashBinService.fileSize($1) }
            return StorageOrphanItem(
                id: "holoMasks|\(romID)",
                category: .holoMasks,
                title: String(romID.prefix(8)),
                subtitle: romID,
                reasonKey: "storage.reason.noParent",
                urls: files.sorted { $0.lastPathComponent < $1.lastPathComponent },
                sizeBytes: size,
                fileCount: files.count
            )
        }
    }

    // MARK: Bezels

    nonisolated private static func scanBezels(_ snapshot: StorageScanSnapshot) -> [StorageOrphanItem] {
        guard let root = snapshot.bezelRoot else { return [] }
        let romsBySystem = Dictionary(grouping: snapshot.roms) { $0.systemID }

        var items: [StorageOrphanItem] = []
        for systemDir in contents(of: root) where isDirectory(systemDir) {
            let systemID = systemDir.lastPathComponent
            var owned = Set<String>()
            for rom in romsBySystem[systemID] ?? [] {
                for name in rom.bezelNames { owned.insert(name.lowercased()) }
            }

            for file in contents(of: systemDir) where !isDirectory(file) && file.pathExtension.lowercased() == "png" {
                let stem = file.deletingPathExtension().lastPathComponent
                guard !owned.contains(stem.lowercased()) else { continue }
                items.append(StorageOrphanItem(
                    id: "bezels|\(file.standardizedFileURL.path)",
                    category: .bezels,
                    title: stem,
                    subtitle: systemID,
                    reasonKey: "storage.reason.noParent",
                    urls: [file],
                    sizeBytes: TrashBinService.fileSize(file),
                    fileCount: 1
                ))
            }
        }
        return items
    }

    // MARK: Cheats

    nonisolated private static func scanCheats(_ snapshot: StorageScanSnapshot) -> [StorageOrphanItem] {
        let romsBySystem = Dictionary(grouping: snapshot.roms) { $0.systemID }
        var items: [StorageOrphanItem] = []

        for root in snapshot.cheatsRoots {
            for systemDir in contents(of: root) where isDirectory(systemDir) {
                let systemID = systemDir.lastPathComponent
                var owned = Set<String>()
                for rom in romsBySystem[systemID] ?? [] {
                    for name in rom.stems { owned.insert(name.lowercased()) }
                }

                for file in contents(of: systemDir) where !isDirectory(file) && file.pathExtension.lowercased() == "cht" {
                    let stem = file.deletingPathExtension().lastPathComponent
                    guard !owned.contains(stem.lowercased()) else { continue }
                    items.append(StorageOrphanItem(
                        id: "cheats|\(file.standardizedFileURL.path)",
                        category: .cheats,
                        title: stem,
                        subtitle: systemID,
                        reasonKey: "storage.reason.noParent",
                        urls: [file],
                        sizeBytes: TrashBinService.fileSize(file),
                        fileCount: 1
                    ))
                }
            }
        }
        return items
    }

    // MARK: Extracted ROM cache

    nonisolated private static func scanExtractedCache(_ snapshot: StorageScanSnapshot) -> [StorageOrphanItem] {
        let decoder = JSONDecoder()
        var items: [StorageOrphanItem] = []

        for dir in contents(of: snapshot.extractedCacheDirectory) where isDirectory(dir) {
            let dirName = dir.lastPathComponent
            let metaURL = dir.appendingPathComponent(".metadata.json")
            let metadata = (try? Data(contentsOf: metaURL)).flatMap {
                try? decoder.decode(CacheMetadata.self, from: $0)
            }
            let source = metadata?.sourcePath ?? ""
            // A running game's archive may be mid-extraction; leave it alone.
            if !source.isEmpty, snapshot.runningGamePaths.contains(source) { continue }

            let sourceMissing = source.isEmpty || !FileManager.default.fileExists(atPath: source)
            guard sourceMissing else { continue }

            let title = source.isEmpty
                ? dirName
                : URL(fileURLWithPath: source).lastPathComponent
            items.append(StorageOrphanItem(
                id: "extractedCache|\(dir.standardizedFileURL.path)",
                category: .extractedCache,
                title: title,
                subtitle: source,
                reasonKey: "storage.reason.noSource",
                urls: [dir],
                sizeBytes: TrashBinService.directorySize(dir),
                fileCount: 1
            ))
        }
        return items
    }

    // MARK: Cores

    nonisolated private static func scanCores(_ snapshot: StorageScanSnapshot) -> [StorageOrphanItem] {
        guard !snapshot.skipCores else { return [] }
        let installed = Set(snapshot.installedCorePaths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        var items: [StorageOrphanItem] = []

        for entry in contents(of: snapshot.coresDirectory) {
            if isDirectory(entry) {
                guard !containsDylib(entry) else { continue }
                items.append(StorageOrphanItem(
                    id: "cores|\(entry.standardizedFileURL.path)",
                    category: .cores,
                    title: entry.lastPathComponent,
                    subtitle: "",
                    reasonKey: "storage.reason.brokenCore",
                    urls: [entry],
                    sizeBytes: TrashBinService.directorySize(entry),
                    fileCount: 1
                ))
            } else {
                guard !installed.contains(entry.standardizedFileURL.path) else { continue }
                items.append(StorageOrphanItem(
                    id: "cores|\(entry.standardizedFileURL.path)",
                    category: .cores,
                    title: entry.lastPathComponent,
                    subtitle: "",
                    reasonKey: "storage.reason.strayCoreFile",
                    urls: [entry],
                    sizeBytes: TrashBinService.fileSize(entry),
                    fileCount: 1
                ))
            }
        }
        return items
    }

    nonisolated private static func containsDylib(_ directory: URL) -> Bool {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return false }
        for case let url as URL in enumerator where url.pathExtension.lowercased() == "dylib" {
            if fm.fileExists(atPath: url.path) { return true }
        }
        return false
    }

    // MARK: Helpers

    nonisolated private static func contents(of directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
    }

    nonisolated private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
    }
}
