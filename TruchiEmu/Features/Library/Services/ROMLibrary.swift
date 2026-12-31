import Foundation
import Combine
import SwiftData
import SwiftUI

// MARK: - CancellationToken

final class ScanCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var _isCancelled = false
    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }; return _isCancelled
    }
    func cancel() { lock.lock(); _isCancelled = true; lock.unlock() }
    func reset() { lock.lock(); _isCancelled = false; lock.unlock() }
}

// MARK: - File Signature

private struct FileSignature: Codable, Hashable {
    let size: Int64
    let modTime: TimeInterval
}

// MARK: - Library Folder Model

struct ROMLibraryFolder: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let parentPath: String?
    let isPrimary: Bool

    var displayName: String { url.lastPathComponent }
    var depthFromPrimary: Int {
        guard let parentPath = parentPath else { return 0 }
        let remainder = url.path.replacingOccurrences(of: parentPath + "/", with: "")
        return remainder.components(separatedBy: "/").filter { !$0.isEmpty }.count
    }
    var isLevelOneSubfolder: Bool {
        guard let parentPath = parentPath else { return false }
        return url.path.hasPrefix(parentPath + "/") && depthFromPrimary == 1
    }
    static func == (lhs: ROMLibraryFolder, rhs: ROMLibraryFolder) -> Bool { lhs.url.path == rhs.url.path }
}

// MARK: - Rebuild Options

enum RebuildOption: String, CaseIterable, Identifiable {
    case refresh, idRebuild, boxartRebuild, everything
    var id: String { rawValue }
    var title: String {
        switch self {
        case .refresh: LocalizationManager.shared.localized("library.rebuild.refresh.title")
        case .idRebuild: LocalizationManager.shared.localized("library.rebuild.idRebuild.title")
        case .boxartRebuild: LocalizationManager.shared.localized("library.rebuild.boxartRebuild.title")
        case .everything: LocalizationManager.shared.localized("library.rebuild.everything.title")
        }
    }
    var description: String {
        switch self {
        case .refresh: LocalizationManager.shared.localized("library.rebuild.refresh.description")
        case .idRebuild: LocalizationManager.shared.localized("library.rebuild.idRebuild.description")
        case .boxartRebuild: LocalizationManager.shared.localized("library.rebuild.boxartRebuild.description")
        case .everything: LocalizationManager.shared.localized("library.rebuild.everything.description")
        }
    }
    var icon: String {
        switch self {
        case .refresh: "arrow.clockwise"; case .idRebuild: "barcode.viewfinder"
        case .boxartRebuild: "photo"; case .everything: "gearshape.2"
        }
    }
}

// MARK: - ROM Library

@MainActor
class ROMLibrary: ObservableObject {

    var lastAddedROMs: [ROM] = []

    // MARK: - Path Validation

    private var appInternalPath: String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!.appendingPathComponent("TruchiEmu").path
    }
    private func isInternalPath(_ url: URL) -> Bool { url.path.hasPrefix(appInternalPath) }

    private static let excludedLibraryPaths = [
        "/Library/Caches", "/Library/Preferences",
        "/Library/Logs", "/Library/Saved Application State", "/Library/Containers",
        "/Library/Group Containers", "/Library/Autosave Information", "/Library/Calendars",
        "/Library/Mail", "/Library/Messages", "/Library/Notes", "/Library/Passes",
        "/Library/Photos", "/Library/Safari", "/Library/Sounds", "/Library/Spelling",
        "/Library/VoiceMemos",
    ]
    private func isExcludedLibraryPath(_ url: URL) -> Bool {
        Self.excludedLibraryPaths.contains { url.path.contains($0) }
    }

    // MARK: - Published Properties

    // Full library. Reads must use rom(withID:) — linear scans of this
    // array (2100+ heavy ROM structs with ARC copy storms) hung the game
    // detail window for seconds. The index rebuilds on every mutation.
    @Published var roms: [ROM] = [] {
        didSet {
            romIndexByID = Dictionary(uniqueKeysWithValues: roms.enumerated().map { ($0.element.id, $0.offset) })
            scheduleDisplayCacheWrite()
        }
    }

    // O(1) row lookup by ID. Bounds-checked against concurrent mutation.
    private var romIndexByID: [UUID: Int] = [:]

    // O(1) replacement for roms.first(where: { $0.id == ... }).
    func rom(withID id: UUID) -> ROM? {
        guard let idx = romIndexByID[id], roms.indices.contains(idx) else { return nil }
        return roms[idx]
    }

    // Repairs Switch rows missing classification (nil content type or title).
    // Happens when an older build opened a newer store and its migration
    // dropped the switch columns, or rows predate classification. Runs the
    // same identifier as the scan pipeline, off the main thread, and saves
    // only healed rows. Skips while a scan runs (automation heals there).
    func healSwitchClassificationIfNeeded() async {
        guard !isScanning else { return }
        let stale = roms.filter {
            $0.systemID == "switch" && ($0.switchContentType == nil || $0.switchTitleID == nil)
        }
        guard !stale.isEmpty else { return }
        await SuyuCoreContentService.shared.warmUp()
        let healed = await Task.detached(priority: .utility) {
            stale.map { rom -> ROM in
                var copy = rom
                SwitchContentIdentifier.apply(to: &copy)
                return copy
            }
        }.value
        var healedIDs: [UUID] = []
        for classified in healed {
            guard let idx = romIndexByID[classified.id],
                  roms.indices.contains(idx) else { continue }
            roms[idx].switchTitleID = classified.switchTitleID
            roms[idx].switchBaseTitleID = classified.switchBaseTitleID
            roms[idx].switchContentType = classified.switchContentType
            roms[idx].switchVersion = classified.switchVersion
            roms[idx].category = classified.category
            healedIDs.append(classified.id)
        }
        guard !healedIDs.isEmpty else { return }
        saveROMsToDatabase(only: healedIDs)
        updateCounts()
        LoggerService.info(category: "ROMLibrary", "Healed Switch classification for \(healedIDs.count) ROMs at launch")
    }
    @Published var isScanning: Bool = false
    @Published var scanProgress: Double = 0
    private let scanCancellationToken = ScanCancellationToken()
    @Published var hasCompletedOnboarding: Bool
    @Published var primaryFolders: [ROMLibraryFolder] = []
    @Published var subfolderMap: [String: [ROMLibraryFolder]] = [:]
    @Published var libraryFolders: [URL] = []
    @Published var romCounts: [String: Int] = [:]
    @Published var folderROMCounts: [String: Int] = [:]
    @Published var lastChangeDate = Date()
    @Published var bezelUpdateToken: Int = 0
    var romFolderURL: URL? { libraryFolders.first }

    private var activeFolderScopes: [URL] = []

    private func startFolderScope(for url: URL) {
        guard !activeFolderScopes.contains(where: { $0.path == url.path }) else { return }
        if url.startAccessingSecurityScopedResource() {
            activeFolderScopes.append(url)
        }
    }

    private func stopFolderScope(for url: URL) {
        guard let idx = activeFolderScopes.firstIndex(where: { $0.path == url.path }) else { return }
        activeFolderScopes[idx].stopAccessingSecurityScopedResource()
        activeFolderScopes.remove(at: idx)
    }

    func stopAllFolderScopes() {
        for url in activeFolderScopes.reversed() {
            url.stopAccessingSecurityScopedResource()
        }
        activeFolderScopes.removeAll()
    }

    // MARK: - SwiftData Persistence

    let repository: ROMRepository
    private let defaults = UserDefaults.standard
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let legacyRomsKey = "saved_roms"
    private let legacyFoldersKey = "library_folders_bookmarks_v2"
    private let legacyIndexKey = "rom_file_index_v1"
    private var fileIndex: [String: FileSignature] = [:]

    // MARK: - Init

    init() {
        self.repository = ROMRepository(context: SwiftDataContainer.shared.mainContext)
        self.hasCompletedOnboarding = AppSettings.getBool("has_completed_onboarding", defaultValue: false)
    }

    private var isInitializing = false
    private var cacheWriteTask: Task<Void, Never>?

    func initializeIfNeeded() {
        guard roms.isEmpty, !isInitializing else { return }
        isInitializing = true
        // Spawn the cache decode synchronously so it runs on a background
        // thread from the earliest possible moment (App.init), overlapping
        // SwiftUI scene assembly and the first render pass. The container is
        // captured here (MainActor) so validation never hops back to main.
        let container = SwiftDataContainer.shared.container
        let cacheTask = Task.detached(priority: .userInitiated) {
            await Self.readDisplayCacheOffMain()
        }
        Task { await self.initializeLibraryAsync(cacheTask: cacheTask, container: container) }
    }

    func restoreLibraryAccess() {
        let savedFolders = repository.loadPrimaryFolders()
        if savedFolders.isEmpty {
            stopAllFolderScopes()
            libraryFolders = []
            primaryFolders = []
            subfolderMap = [:]
            return
        }
        
        // Release any previously-held scopes before starting fresh ones (covers
        // re-invocation during library rebuilds; OS also releases scopes on
        // process exit, so this is defensive cleanup, not load-bearing).
        stopAllFolderScopes()
        
        libraryFolders = savedFolders.compactMap {
            var stale = false
            return try? URL(resolvingBookmarkData: $0.1, options: .withSecurityScope, bookmarkDataIsStale: &stale)
        }

        for url in libraryFolders {
            startFolderScope(for: url)
        }

        primaryFolders = savedFolders.map { ROMLibraryFolder(url: URL(fileURLWithPath: $0.0), parentPath: $0.2, isPrimary: $0.3) }
        for primary in primaryFolders {
            guard let scoped = libraryFolders.first(where: { $0.path == primary.url.path }) else { continue }
            subfolderMap[primary.url.path] = repository.loadSubfolders(parentPath: primary.url.path).map { row in
                let relative = String(row.0.dropFirst(primary.url.path.count).dropFirst())
                let url = relative.isEmpty ? scoped : scoped.appendingPathComponent(relative)
                return ROMLibraryFolder(url: url, parentPath: row.2, isPrimary: row.3)
            }
        }
    }

    func saveROMsToDatabase(only ids: [UUID]? = nil, updateXML: Bool = true) {
        let romsToSave: [ROM]
        if let ids = ids {
            let idSet = Set(ids)
            romsToSave = roms.filter { idSet.contains($0.id) }
        } else {
            romsToSave = roms
        }
        repository.saveROMs(romsToSave)

        // External backup of per-game fields (throttled). Restores
        // favorites, playtime and core choice after a database loss.
        LibraryBackupService.backupGames(romsToSave)

        // Update games.xml for modified ROMs. Group by containing folder so each
        // folder's XML is rewritten ONCE with all its ROMs, instead of once per
        // ROM — the old per-ROM loop re-read + re-serialized the whole file for
        // every entry, making a few-hundred-row save take several seconds.
        if updateXML {
            let byFolder = Dictionary(grouping: romsToSave) { $0.path.deletingLastPathComponent() }
            for (folder, romsInFolder) in byFolder {
                updateGamesXML(for: romsInFolder, in: folder)
            }
        }
    }

    func refreshROMs(ids: [UUID]) {
        let refreshedROMs = repository.roms(ids: ids)
        for refreshed in refreshedROMs {
            if let idx = roms.firstIndex(where: { $0.id == refreshed.id }) {
                // Repository re-constructs ROM structs from SwiftData, which
                // leaves derived fields (displayName, boxArtLocalPath, etc.)
                // at their empty defaults. Recompute them before swapping
                // back into the in-memory library so callers that read
                // `rom.displayName`, `rom.boxArtLocalPath`, etc. (e.g. game
                // launch window, library grid tiles) don't briefly see an
                // empty name and a non-existent boxart path.
                var visible = refreshed
                visible.refreshDerivedFields()
                roms[idx] = visible
            }
        }
    }

    /// Refreshes the RetroAchievements data of the ROMs in the memory.
    ///
    /// The "Vincular biblioteca" operation writes this data to the database.
    /// The game view reads the data from the memory. Without this function
    /// the game view shows the old data after the operation.
    ///
    /// The function changes the array only once. The library window redraws
    /// on every change of the array.
    func refreshRAMatchData(ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let idSet = Set(ids)
        let refreshed = repository.roms(ids: Array(idSet))
        guard !refreshed.isEmpty else { return }

        var updated = roms
        var hasChanges = false
        var changedCount = 0
        for candidate in refreshed {
            guard let idx = romIndexByID[candidate.id], updated.indices.contains(idx) else { continue }
            if updated[idx].raGameId != candidate.raGameId ||
               updated[idx].raMatchStatus != candidate.raMatchStatus ||
               updated[idx].md5 != candidate.md5 {
                updated[idx].raGameId = candidate.raGameId
                updated[idx].raMatchStatus = candidate.raMatchStatus
                updated[idx].md5 = candidate.md5
                hasChanges = true
                changedCount += 1
            }
        }
        if hasChanges {
            roms = updated
            LoggerService.info(category: "RetroAchievements", "Updated the RetroAchievements data of \(changedCount) games in the library.")
        }
    }

    // This method is called after any folder removal to ensure we don't keep orphaned ROM entries
    private func purgeROMsOutsideLibraryFolders() {
        let validPaths = primaryFolders.map { $0.url.path } + subfolderMap.values.flatMap { $0.map { $0.url.path } }
        guard !validPaths.isEmpty else {
            if !roms.isEmpty { roms.removeAll(); repository.deleteROMsByPath(roms.map{$0.path.path}); fileIndex.removeAll() }
            return
        }

        let orphans = roms.filter { rom in
            let romPath = rom.path.path
            return !validPaths.contains { romPath == $0 || romPath.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
        }
        guard !orphans.isEmpty else { return }

        let purgeSet = Set(orphans.map { $0.id })
        roms.removeAll { purgeSet.contains($0.id) }
        repository.deleteROMs(ids: Array(purgeSet))
    }

    // MARK: - Legacy Migration & Purges
    
    private func migrateLegacyUserDefaultsToSwiftData() {
        let needsRomMigration = defaults.data(forKey: legacyRomsKey) != nil
        let needsFolderMigration = defaults.array(forKey: legacyFoldersKey) as? [Data] != nil || defaults.data(forKey: "rom_folder_bookmark") != nil
        if needsRomMigration { migrateLegacyROMs() }
        if needsFolderMigration { migrateLegacyLibraryFolders() }
        if defaults.data(forKey: legacyIndexKey) != nil { defaults.removeObject(forKey: legacyIndexKey) }
    }

    private func migrateLegacyROMs() {
        guard let data = defaults.data(forKey: legacyRomsKey) else { return }
        if let legacyRoms = try? decoder.decode([ROM].self, from: data) { repository.saveROMs(legacyRoms) }
        defaults.removeObject(forKey: legacyRomsKey)
    }

    private func migrateLegacyLibraryFolders() {
        if let bookmarks = defaults.array(forKey: legacyFoldersKey) as? [Data] {
            var urlPathPairs: [(String, Data)] = []
            for data in bookmarks {
                var stale = false
                if let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, bookmarkDataIsStale: &stale) {
                    urlPathPairs.append((url.path, data))
                }
            }
            repository.saveLibraryFolders(urlPathPairs.map { ($0.0, $0.1, nil, true) })
            defaults.removeObject(forKey: legacyFoldersKey)
        }
    }


    func updateCounts() {
        // Switch updates/DLC group under their base game. One batch pass.
        let switchGroups = SwitchContentIdentifier.addOnGroups(in: roms)
        func isCounted(_ rom: ROM) -> Bool {
            if rom.isHidden { return false }
            return !(rom.isSwitchAddOn && switchGroups[rom.id] != nil)
        }
        var counts: [String: Int] = [:]
        counts["all"] = roms.filter { isCounted($0) }.count
        counts["favorites"] = roms.filter { $0.isFavorite && isCounted($0) }.count
        counts["recent"] = roms.filter { $0.lastPlayed != nil && isCounted($0) }.count
        counts["hidden"] = roms.filter { $0.isHidden }.count
        counts["mameNonGames"] = roms.filter { $0.systemID == "mame" && $0.mameRomType != nil && $0.mameRomType != "game" }.count

        let grouped = Dictionary(grouping: roms) { $0.systemID ?? "unknown" }
        for (sysID, list) in grouped {
            var visible = list.filter { isCounted($0) }
            if sysID == "mame" { visible = visible.filter { $0.mameRomType == "game" || $0.mameRomType == nil } }
            counts[sysID] = visible.count
        }
        self.romCounts = counts
        self.updateFolderROMCounts()
        self.lastChangeDate = Date()
    }

    func updateFolderROMCounts() {
        // O(roms × max_path_depth) — a ROM's containing primary/sub folder is the
        // longest registered folder path that is a prefix of rom.path.path.
        // We walk up the ROM's path components checking membership in a set,
        // instead of the old O(roms × folders) nested-loop scan.
        let allFolderPaths = primaryFolders.map(\.url.path) + subfolderMap.values.flatMap { $0.map(\.url.path) }
        // De-duplicate folder paths in case the same path is registered twice.
        let folderSet = Set(allFolderPaths)

        var counts: [String: Int] = folderSet.reduce(into: [String: Int]()) { $0[$1] = 0 }

        let switchGroups = SwitchContentIdentifier.addOnGroups(in: roms)
        func isFolderCounted(_ rom: ROM) -> Bool {
            if rom.isHidden { return false }
            return !(rom.isSwitchAddOn && switchGroups[rom.id] != nil)
        }
        for rom in roms where isFolderCounted(rom) {
            let romPath = rom.path.path
            // Try exact match first (ROM path equals folder path itself)
            if folderSet.contains(romPath) {
                counts[romPath, default: 0] += 1
                continue
            }
            // Walk up romPath's parent chain and check the set — O(depth).
            // The first ancestor that matches is the deepest registered folder
            // containing this ROM, which is what we want to increment.
            var parent = (romPath as NSString).deletingLastPathComponent
            while !parent.isEmpty {
                if folderSet.contains(parent) {
                    counts[parent, default: 0] += 1
                    break
                }
                let next = (parent as NSString).deletingLastPathComponent
                if next == parent { break }
                parent = next
            }
            // If no ancestor matched, the ROM lives outside any registered folder
            // (unlikely, since scanning only adds from registered folders); skip.
        }
        folderROMCounts = counts
    }

    // MARK: - Onboarding & Library Folders

    func addLibraryFolder(url: URL) { addPrimaryFolder(url: url) }

    /// All folder paths currently registered (primary + subfolders), excluding
    /// the given removed paths. Used to decide whether a ROM is still reachable
    /// through another folder after one is deleted (e.g. a user added a root
    /// folder and a subfolder from it as two separate primary folders).
    private func remainingFolderPaths(excluding removedPaths: [String]) -> Set<String> {
        let all = primaryFolders.map { $0.url.path }
            + subfolderMap.values.flatMap { $0.map { $0.url.path } }
        return Set(all.filter { path in !removedPaths.contains { path == $0 || path.hasPrefix($0 + "/") } })
    }

    /// ROMs that live under any of `pathsToRemove` but are NOT also reachable
    /// from any other remaining folder. These are the only ROMs safe to delete
    /// when a folder is removed.
    private func orphanedROMs(for pathsToRemove: [String]) -> [ROM] {
        let remaining = remainingFolderPaths(excluding: pathsToRemove)
        return roms.filter { rom in
            let isUnderRemoved = pathsToRemove.contains { rom.path.path == $0 || rom.path.path.hasPrefix($0 + "/") }
            guard isUnderRemoved else { return false }
            let isUnderRemaining = remaining.contains { rom.path.path == $0 || rom.path.path.hasPrefix($0 + "/") }
            return !isUnderRemaining
        }
    }

    /// Stop any running game and close any open info window for the given ROMs
    /// before they are removed from the library, so the user can't keep
    /// interacting with a game that no longer exists.
    ///
    /// The teardown is deferred to the next runloop pass so it never runs
    /// synchronously inside the delete-confirmation action (which would tear
    /// down windows while the presenting view is still dismissing its dialog,
    /// a state that can wedge the system open/save panel XPC service).
    private func closeWindowsForRemovedROMs(_ removedROMs: [ROM]) {
        let removedIDs = Set(removedROMs.map { $0.id })
        guard !removedIDs.isEmpty else { return }
        DispatchQueue.main.async {
            GameLauncher.shared.closeGameWindows(for: removedIDs)
            NotificationCenter.default.post(name: .libraryROMsRemoved, object: removedIDs)
        }
    }

    // MARK: - Core Scanning Method (Optimized)

    func scanROMs(in folder: URL, runAutomationAfter: Bool = true) async {
        // Ensure MAME database is loaded before scanning.
        // ROMScanner.bulkIdentifyMAME also calls ensureLoaded() (idempotent if already loaded)
        // — kept here so the first log line refers to a fully-initialized state.
        await MAMEUnifiedService.shared.ensureLoaded()
        
        if RunningGamesTracker.shared.isGameRunning {
            #if LOG_DEBUG
            LoggerService.debug(category: "ROMLibrary", "Deferring ROM scan for \(folder.path) — game is running")
            #endif
            return
        } else {
            LoggerService.info(category: "ROMLibrary", "Starting ROM scan for folder: \(folder.path)")
        }

        let scanStart = Date()
        isScanning = true
        scanProgress = 0
        scanCancellationToken.reset()
        lastAddedROMs = []
        
        // 1. Scan the folder
        let scanner = ROMScanner()
        let scannedROMs = await scanner.scan(folder: folder, cancellationToken: scanCancellationToken) { [weak self] progress in
            // The closure is called from the ProgressTracker actor (off the main thread),
            // throttled to 50 ms (maximum ~20 calls/sec). The previous code spawned a
            // `Task { @MainActor in ... }` per callback; with the 60 s scan target that's
            // only ~1200 tasks, acceptable. We retain that pattern since accessing
            // `self.scanProgress` (a @Published property of this @MainActor class) requires
            // a MainActor hop. MainActor.assumeIsolated is NOT safe here because we are
            // NOT on the main thread.
            Task { @MainActor in
                self?.scanProgress = progress
            }
        }

        // 2. Identify new items (Fast O(1) duplicate prevention)
        // Ground-truth source for "already imported" is the SwiftData store, not the
        // in-memory `roms` array. If `self.roms` is empty (e.g. freshly launched app
        // that hasn't loaded the library yet), fall back to the persisted store so a
        // re-scan of an already-imported folder does NOT re-identify every ROM.
        let existingROMPaths: Set<String>
        if !roms.isEmpty {
            existingROMPaths = Set(roms.map { $0.path.path })
        } else {
            existingROMPaths = Set(repository.allROMs().map { $0.path.path })
        }
        let processedROMs = processNewROMs(scannedROMs, existingROMPaths: existingROMPaths)
            
        if !processedROMs.isEmpty {
            // 4. Update UI state incrementally
            self.roms.append(contentsOf: processedROMs)
            self.lastAddedROMs = processedROMs
            self.roms.sort { $0.displayName < $1.displayName }
            self.updateCounts()

            // 5. Persist only the new items (one batch save — single context.save())
            repository.saveROMs(processedROMs)
            // Persist metadata entries in batch — single objectWillChange.send(),
            // not one per_ROM. The previous per-ROM loop fired ~1601 invalidations
            // in tight succession on the MainActor, freezing the UI briefly.
            LibraryMetadataStore.shared.persistBatch(processedROMs)
            LibraryMetadataStore.shared.flushToSwiftData()

            LoggerService.info(category: "ROMLibrary", "Scan extracted \(processedROMs.count) new ROMs in \(String(format: "%.2f", Date().timeIntervalSince(scanStart)))s")
        }

        // 6. Post-scan tasks (only for new systems)
        let detectedSystems = Set(scannedROMs.compactMap { $0.systemID })
        Task { await scanner.downloadDatsForDiscoveredSystems(detectedSystems) }

        self.scanProgress = 1.0
        isScanning = false
        cleanupScummVMCaches()

        // 7. Automation
        // Run identification + enrichment (Phase 1, 1.5, 1.75, 2) inline — these
        // are part of the user-facing "scan + save + metadata enrichment" budget
        // and are CPU/IO-bound, expected to complete within the 60 s target.
        //
        // Box art download (Phase 3) and LaunchBox sync (MetadataSyncCoordinator)
        // are network-bound and were previously `await`ed here, blocking scanROMs
        // from returning for tens of minutes. They now run in a detached background
        // Task so the UI remains responsive; box art arrives incrementally as
        // downloads complete.
        if runAutomationAfter {
            guard !RunningGamesTracker.shared.isGameRunning else { return }
            // Await identification + enrichment so the user-visible scan completes
            // with metadata-rich ROMs in the library.
            await LibraryAutomationCoordinator.shared.runAfterLibraryUpdate(library: self, targetROMs: self.lastAddedROMs)
            LoggerService.info(category: "ROMLibrary", "=== SCAN-TO-ENRICHED COMPLETE in \(String(format: "%.2f", Date().timeIntervalSince(scanStart)))s ===")
            // LaunchBox sync (Phase 3b) is owned by LibraryAutomationCoordinator's
            // background Task — called right above. Do NOT launch it here too:
            // two concurrent runAfterLibraryUpdate calls both saw needsUpdate()==true
            // and re-parsed/indexed the full LaunchBox database (~30 s each).
        }

        // 8. Pre-generate on-disk thumbnails for the whole library so that
        // scrolling never hits the full-original decode path (Photos.app-style
        // eager thumbnail generation at import time). Off the main path.
        Task { @MainActor in
            BoxArtThumbnailService.shared.warmThumbnails(for: self.roms)
        }

        // 9. Relink orphan save states left by a database loss and re-add.
        // Throttled to once per day, skipped while a game runs.
        SaveStateReconciler.shared.autoRelinkIfNeeded(roms: self.roms.map { $0.stableRomRef })
    }

    private func processNewROMs(_ scannedROMs: [ROM], existingROMPaths: Set<String>) -> [ROM] {
        let newROMs = scannedROMs.filter { !existingROMPaths.contains($0.path.path) }
        // Per-game backup (favorites, playtime, core choice) from before a
        // database loss. Loaded once per scan; applied to new ROMs only.
        let backupGames = LibraryBackupService.readPayload()?.games ?? [:]
        var processedROMs: [ROM] = []
        for var rom in newROMs {
            if rom.systemID == "mame" {
                self.applyMAMEIdentificationInline(to: &rom, url: rom.path)
            }
            if !rom.isBios && !rom.isHidden {
                var merged = LibraryMetadataStore.shared.mergedROM(rom)
                LibraryBackupService.apply(to: &merged, from: backupGames)
                if let custom = merged.customName {
                    merged.displayName = GameNameFormatter.stripTags(custom)
                }
                processedROMs.append(merged)
            }
        }
        return processedROMs
    }

    // Apply MAME identification inline during scanning.
    private func applyMAMEIdentificationInline(to rom: inout ROM, url: URL) {
        let shortName = url.deletingPathExtension().lastPathComponent.lowercased()
        let mameService = MAMEUnifiedService.shared

        // 1. Ask the Master Lookup Table what this file is
        guard let entry = mameService.lookup(shortName: shortName) else {
            // Not found in MAME database at all
            rom.mameRomType = nil
            rom.isHidden = true
            rom.isBios = true
            rom.category = "bios"
            return
        }

        // 2. Check playability (respecting the core ID if they selected one)
        let isPlayable = rom.selectedCoreID != nil
            ? mameService.isRunnable(shortName: shortName, in: rom.selectedCoreID!)
            : mameService.isRunnable(shortName: shortName)

        // 3. Apply the results directly to the ROM
        if isPlayable {
            // It's a Playable Game! 🎉
            rom.mameRomType = "game"
            rom.name = entry.description
            rom.isHidden = false
            rom.isBios = false
            rom.category = "game"
            
            if rom.metadata == nil { rom.metadata = ROMMetadata() }
            rom.metadata?.title = entry.description
            
        } else {
            // It's a BIOS or an Unplayable machine (Hide it) 🛑
            if MAMEUnifiedService.shared.isBIOS(shortName: shortName) {
                rom.mameRomType = "bios"
                rom.isBios = true
            } else {
                rom.mameRomType = "unplayable"
                rom.isBios = false
            }
            rom.name = entry.description
            rom.isHidden = true
            // Standardize hidden files into the "bios" category like your original code did
            rom.category = "bios"
        }
    }

    private func cleanupScummVMCaches() {
        let activeScummVMPaths = Set(roms.filter { $0.systemID == "scummvm" }.map { $0.path.path })
        ScummVMCacheManager.cleanupOrphanedCaches(activeScummvmPaths: activeScummVMPaths)
    }

    func deleteAllFoldersAndROMs() {
        for idx in primaryFolders.indices.reversed() where idx < primaryFolders.count {
            removePrimaryFolder(at: idx)
        }
        if !roms.isEmpty {
            closeWindowsForRemovedROMs(roms)
            roms = []
        }
        fileIndex.removeAll()
        saveROMsToDatabase()
    }

    func fullRescan() async {
        // This clears every entry before it re-scans, and `scanROMs` skips
        // folders while a game runs. A rescan started during gameplay would
        // therefore delete the whole library and put nothing back. Refuse.
        guard !RunningGamesTracker.shared.isGameRunning else {
            LoggerService.warning(category: "ROMLibrary", "Full rescan refused: a game is running")
            return
        }

        isScanning = true
        scanProgress = 0
        
        // 1. Clear UI state
        roms = []
        fileIndex = [:]

        // 2. CLEAR THE DATABASE
        repository.deleteAllROMS()
        LibraryMetadataStore.shared.deleteAllMetadata()

        for (i, folder) in libraryFolders.enumerated() {
            if !isScanning { break }
            let last = i == libraryFolders.count - 1
            await scanROMs(in: folder, runAutomationAfter: last)
        }
        updateCounts()
        isScanning = false
    }

    func stopScan() { scanCancellationToken.cancel(); isScanning = false }

    /// Updates only the box-art state from the latest in-memory ROM record.
    /// This avoids writing a stale copy captured before an async operation.
    func updateBoxArt(hasBoxArt: Bool, for romID: UUID, persist: Bool = true) {
        guard let currentROM = rom(withID: romID) else { return }
        var updatedROM = currentROM
        updatedROM.hasBoxArt = hasBoxArt
        updateROM(updatedROM, persist: persist)
    }

    /// Updates a game in the library.
    ///
    /// The core selection belongs to the user. Other writers (metadata, box
    /// art, playtime) work from an old copy of the game. They must not remove
    /// the core selection. Use `setCore` to change the core of a game.
    func updateROM(_ rom: ROM, persist: Bool = true, silent: Bool = false) {
        if let idx = roms.firstIndex(where: { $0.id == rom.id }) {
            var updatedROM = rom
            updatedROM.refreshDerivedFields()
            // Keep the core selection of the current entry.
            updatedROM.useCustomCore = roms[idx].useCustomCore
            updatedROM.selectedCoreID = roms[idx].selectedCoreID
            commitROM(updatedROM, persist: persist, silent: silent)
        }
    }

    /// Sets the core of a game and saves the change.
    ///
    /// - Parameters:
    ///   - coreID: The core to use. The value is nil when the game follows the
    ///     default core of the system.
    ///   - rom: The game to change.
    ///   - useCustomCore: true when the game uses its own core. false when the
    ///     game follows the default core of the system.
    /// - Returns: The updated game. The value is nil when the game is not in
    ///   the library.
    @discardableResult
    func setCore(coreID: String?, for rom: ROM, useCustomCore: Bool) -> ROM? {
        // The game can come from a window that holds an old copy of the game.
        // The path still points to the game in the library.
        guard let idx = roms.firstIndex(where: { $0.id == rom.id })
                ?? roms.firstIndex(where: { $0.path.path == rom.path.path }) else { return nil }
        var updated = roms[idx]
        // Use the ID of the library entry. The copy in the window can have an
        // old ID after the file moved.
        updated.id = roms[idx].id
        updated.useCustomCore = useCustomCore
        updated.selectedCoreID = useCustomCore ? coreID : nil
        commitROM(updated)
        return updated
    }

    /// Writes a game into the library and saves it.
    private func commitROM(_ updatedROM: ROM, persist: Bool = true, silent: Bool = false) {
        guard let idx = roms.firstIndex(where: { $0.id == updatedROM.id }) else { return }

        let oldBezel = roms[idx].settings.bezelFileName

        // Only send updates if not silent
        if !silent {
            lastChangeDate = Date()
            objectWillChange.send()
        }
        roms[idx] = updatedROM
        if oldBezel != updatedROM.settings.bezelFileName { bezelUpdateToken += 1 }
        LibraryMetadataStore.shared.persist(rom: updatedROM)

        // Only update counts if not silent
        if !silent { updateCounts() }
        if persist {
            LibraryMetadataStore.shared.flushDirtyToSwiftData()
            updateGamesXML(for: [updatedROM], in: updatedROM.path.deletingLastPathComponent())
            saveROMsToDatabase(only: [updatedROM.id])
        }
    }

@discardableResult
    func identifyROM(_ rom: ROM, preferNameMatch: Bool = true, persist: Bool = true) async -> ROMIdentifyResult {
        // Clear enrichment flags on re-identify — treat as fresh attempt in new system context
        var updatedROM = rom
        if updatedROM.enrichmentAttempted {
            updatedROM.enrichmentAttempted = false
            updatedROM.enrichmentFailed = false
        }

        let result = await ROMIdentifierService.shared.identify(rom: updatedROM, preferNameMatch: preferNameMatch)
        let enriched = applyIdentificationResult(result, to: updatedROM, persist: false)

        if let finalROM = enriched {
            // Apply MAME genre from Progetto-SNAPS (only if genre is still nil - LaunchBox priority)
            if MAMEGenreService.shared.isMAME(finalROM.systemID) && finalROM.metadata?.genre == nil {
                // Ensure metadata is downloaded
                if !ProgettoSnapsService.shared.isMetadataAvailable {
                    await ProgettoSnapsService.shared.downloadMetadata()
                }

                let shortName = finalROM.shortNameForMAME.lowercased()

                if let genre = ProgettoSnapsService.shared.getGenre(for: shortName) {
                    LoggerService.info(category: "Identify", "Applied MAME genre '\(genre)' to \(shortName)")
                    var withGenre = finalROM
                    if withGenre.metadata == nil { withGenre.metadata = ROMMetadata() }
                    withGenre.metadata?.genre = genre
                    if persist {
                        updateROM(withGenre, persist: persist, silent: true)
                    } else {
                        if let idx = roms.firstIndex(where: { $0.id == withGenre.id }) {
                            roms[idx] = withGenre
                        }
                    }
                    if persist {
                        await enrichMetadata(for: withGenre, updateLibrary: true)
                    } else {
                        if let idx = roms.firstIndex(where: { $0.id == withGenre.id }) {
                            roms[idx] = withGenre
                        }
                    }
                    return result
                }
            }

            if persist {
                await enrichMetadata(for: finalROM, updateLibrary: true)
            } else {
                if let idx = roms.firstIndex(where: { $0.id == finalROM.id }) {
                    roms[idx] = finalROM
                }
            }
        }
        return result
    }
    
    private func enrichMetadata(for rom: ROM, updateLibrary: Bool = false) async {
        guard let systemID = rom.systemID else { return }
        if rom.enrichmentAttempted { return }
        
        await LibretroMetadataLibrary.shared.ensureLoaded(for: systemID)
        var enriched = await LibretroMetadataLibrary.shared.enrich(rom: rom)
        
        enriched.enrichmentAttempted = true
        
        if enriched.metadata?.players != rom.metadata?.players ||
           enriched.metadata?.genre != rom.metadata?.genre {
            enriched.enrichmentFailed = false
        } else {
            enriched.enrichmentFailed = true
        }
        
        if updateLibrary {
            if let idx = roms.firstIndex(where: { $0.id == enriched.id }) {
                roms[idx] = enriched
            }
        }
    }

    func applyIdentificationResult(_ result: ROMIdentifyResult, to rom: ROM, persist: Bool = true, silent: Bool = false) -> ROM? {
        switch result {
            case .identified(let info), .identifiedFromName(let info):
                var updated = rom; updated.crc32 = info.crc; updated.thumbnailLookupSystemID = info.thumbnailLookupSystemID
                // The file changed. The stored RetroAchievements hash and the
                // RetroAchievements match belong to the old file.
                if let oldCRC = rom.crc32, oldCRC != info.crc {
                    updated.md5 = nil
                    updated.raGameId = nil
                    updated.raMatchStatus = nil
                }
                if updated.metadata == nil { updated.metadata = ROMMetadata() }
                updated.metadata?.manualMatch = nil
                updated.metadata?.title = info.name; updated.metadata?.year = info.year
                updated.metadata?.publisher = info.publisher; updated.metadata?.developer = info.developer; updated.metadata?.genre = info.genre
                if updated.metadata?.userPlayerOverride == nil {
                    let infoPlayers = info.players
                    let currentPlayers = updated.metadata?.players ?? 1
                    updated.metadata?.players = infoPlayers ?? currentPlayers
                }
                // GB/GBC extension correction: after identification, force system to match extension
                // .gbc files → GBC, everything else in GB family → GB (for shader selection)
                updated = correctGBCExtensionSystem(rom: updated)
                updateROM(updated, persist: persist, silent: silent)
                return updated
                
            case .crcNotInDatabase(let crc):
                var updated = rom; updated.crc32 = crc
                // The file changed. The stored RetroAchievements hash and the
                // RetroAchievements match belong to the old file.
                if let oldCRC = rom.crc32, oldCRC != crc {
                    updated.md5 = nil
                    updated.raGameId = nil
                    updated.raMatchStatus = nil
                }
                if updated.metadata?.title != nil {
                    updated.metadata?.title = nil; updated.metadata?.year = nil
                    updated.metadata?.publisher = nil; updated.metadata?.developer = nil; updated.metadata?.genre = nil
                }
                updated.metadata?.manualMatch = nil
                updated = correctGBCExtensionSystem(rom: updated)
                updateROM(updated, persist: persist, silent: silent)
                return updated
                
            case .identificationCleared:
                var updated = rom
                if updated.metadata?.title != nil {
                    updated.metadata?.title = nil; updated.metadata?.year = nil
                    updated.metadata?.publisher = nil; updated.metadata?.developer = nil; updated.metadata?.genre = nil
                    updated.thumbnailLookupSystemID = nil
                }
                updated.metadata?.manualMatch = nil
                updateROM(updated, persist: persist, silent: silent)
                return updated
            
            case .databaseUnavailable, .noSystem, .romReadFailed: 
                return nil
        }
    }
    
    private func correctGBCExtensionSystem(rom: ROM) -> ROM {
        guard rom.systemID == "gb" || rom.systemID == "gbc" else { return rom }
        let ext = rom.path.pathExtension.lowercased()
        var updated = rom
        
        // .gbc files should use GBC system (for shader selection)
        // Any other GB-family extension should use GB system
        if ext == "gbc" && rom.systemID == "gb" {
            updated.systemID = "gbc"
            #if LOG_DEBUG
            LoggerService.debug(category: "ROMLibrary", "GB/GBC Correction: '\(rom.name)' has .gbc extension → moved to GBC (for shader selection)")
            #endif
        } else if ext != "gbc" && rom.systemID == "gbc" {
            updated.systemID = "gb"
            #if LOG_DEBUG
            LoggerService.debug(category: "ROMLibrary", "GB/GBC Correction: '\(rom.name)' has .\(ext) extension → moved to GB (for shader selection)")
            #endif
        }
        
        return updated
    }

    func clearIdentification(for rom: ROM, persist: Bool = true) {
        var updated = rom
        if updated.metadata?.title != nil {
            updated.metadata?.title = nil; updated.metadata?.year = nil
            updated.metadata?.publisher = nil; updated.metadata?.developer = nil; updated.metadata?.genre = nil
            updated.thumbnailLookupSystemID = nil
            updated.metadata?.manualMatch = nil
            updateROM(updated, persist: persist)
        }
    }

    /// Applies the game that the user selected by hand. The result is locked:
    /// the automatic identification and the post-scan phases skip the ROM
    /// until the user removes the manual match.
    @discardableResult
    func applyManualMatch(_ candidate: GameMatchCandidate, to rom: ROM) -> ROM {
        var updated = rom
        let previousTitle = updated.metadata?.title
        let gameChanged = previousTitle != candidate.name

        if updated.metadata == nil { updated.metadata = ROMMetadata() }
        updated.metadata?.title = candidate.name
        updated.metadata?.manualMatch = true

        if gameChanged {
            // The values of the previous game do not describe the selected game.
            updated.metadata?.year = candidate.year
            updated.metadata?.publisher = candidate.publisher
            updated.metadata?.developer = candidate.developer
            updated.metadata?.genre = candidate.genre
            updated.metadata?.description = candidate.description
            updated.metadata?.esrbRating = candidate.esrbRating
            updated.metadata?.cooperative = candidate.cooperative ?? false
            updated.metadata?.openCriticScore = nil
            updated.metadata?.openCriticTier = nil
            updated.metadata?.openCriticPercentRecommended = nil
            updated.metadata?.openCriticReviewCount = nil
            updated.metadata?.openCriticID = nil
            updated.metadata?.openCriticFetchAttempted = false
            updated.metadata?.hltbGameID = nil
            updated.metadata?.hltbMatchedTitle = nil
            updated.metadata?.hltbMainStoryHours = nil
            updated.metadata?.hltbMainPlusExtrasHours = nil
            updated.metadata?.hltbCompletionistHours = nil
            updated.metadata?.hltbAllStylesHours = nil
            updated.metadata?.hltbLastNotFoundAt = nil
        } else {
            // The same game. Fill the values that are still missing.
            if let year = candidate.year { updated.metadata?.year = year }
            if let publisher = candidate.publisher { updated.metadata?.publisher = publisher }
            if let developer = candidate.developer { updated.metadata?.developer = developer }
            if let genre = candidate.genre { updated.metadata?.genre = genre }
            if updated.metadata?.description == nil { updated.metadata?.description = candidate.description }
            if updated.metadata?.esrbRating == nil { updated.metadata?.esrbRating = candidate.esrbRating }
            if let cooperative = candidate.cooperative { updated.metadata?.cooperative = cooperative }
        }

        if updated.metadata?.userPlayerOverride == nil, let players = candidate.players {
            updated.metadata?.players = players
        }

        updated.thumbnailLookupSystemID = candidate.thumbnailLookupSystemID
        // A manual match is complete. The libretro metadata pass must not
        // replace the player count with data from a different CRC.
        updated.enrichmentAttempted = true
        updated.enrichmentFailed = false

        // The automatic identify button writes the result to customName. Do
        // the same only when the custom name is missing or still holds the
        // previous match, so a user-defined title is kept.
        if updated.customName == nil || updated.customName == previousTitle {
            updated.customName = candidate.name
        }

        updateROM(updated)
        return updated
    }

    /// Removes the manual match lock. The fields stay as they are. The user can
    /// now run the automatic identification again.
    func unlockManualMatch(for rom: ROM) {
        guard rom.metadata?.manualMatch == true else { return }
        var updated = rom
        updated.metadata?.manualMatch = nil
        updateROM(updated)
    }

    private func updateGamesXML(for roms: [ROM], in folder: URL) {
        let xmlPath = folder.appendingPathComponent("games.xml")
        let xml: XMLDocument; let root: XMLElement

        if FileManager.default.fileExists(atPath: xmlPath.path), let doc = try? XMLDocument(contentsOf: xmlPath, options: []) {
            xml = doc; root = doc.rootElement() ?? XMLElement(name: "gameList")
        } else {
            root = XMLElement(name: "gameList")
            xml = XMLDocument(rootElement: root); xml.version = "1.0"; xml.characterEncoding = "UTF-8"
        }

        // Index existing game nodes by their relative path for O(1) lookup.
        var existingNodes: [String: XMLElement] = [:]
        if let children = root.children as? [XMLElement] {
            for child in children where child.name == "game" {
                let relPath = child.elements(forName: "path").first?.stringValue
                if let relPath { existingNodes[relPath] = child }
            }
        }

        for rom in roms {
            let relPath = "./\(rom.path.lastPathComponent)"
            let node: XMLElement
            if let existing = existingNodes[relPath] {
                existing.setChildren(nil)
                node = existing
            } else {
                let newGame = XMLElement(name: "game")
                root.addChild(newGame)
                node = newGame
            }

            node.addChild(XMLElement(name: "path", stringValue: relPath))
            if let title = rom.metadata?.title { node.addChild(XMLElement(name: "name", stringValue: title)) }
            if let year = rom.metadata?.year { node.addChild(XMLElement(name: "year", stringValue: year)) }
            if let publisher = rom.metadata?.publisher { node.addChild(XMLElement(name: "publisher", stringValue: publisher)) }
            if let developer = rom.metadata?.developer { node.addChild(XMLElement(name: "developer", stringValue: developer)) }
            if let genre = rom.metadata?.genre { node.addChild(XMLElement(name: "genre", stringValue: genre)) }
            if let desc = rom.metadata?.description { node.addChild(XMLElement(name: "desc", stringValue: desc)) }
            if let crc = rom.crc32 { node.addChild(XMLElement(name: "crc", stringValue: crc)) }
            if let players = rom.metadata?.players { node.addChild(XMLElement(name: "players", stringValue: String(players))) }
        }

        // Single read + single write of the folder's XML, regardless of ROM count.
        try? xml.xmlData(options: .nodePrettyPrint).write(to: xmlPath)
    }

    // Playtime bookkeeping merges into the CURRENT library entry rather than
    // replacing it with the caller's `rom` snapshot. The snapshot (e.g. the
    // window controller's launch-time `trackedROM`) can be stale and would
    // otherwise revert in-session edits like live shader Apply.
    func markPlayed(_ rom: ROM) {
        guard let idx = roms.firstIndex(where: { $0.id == rom.id }) else { return }
        var updated = roms[idx]
        updated.lastPlayed = Date()
        // Playing a game acknowledges its NEW badge.
        updated.isNewSeen = true
        updateROM(updated)
    }

    /// Clears the NEW badge of one game (context menu action).
    func markNewSeen(_ rom: ROM) {
        guard let idx = roms.firstIndex(where: { $0.id == rom.id }),
              !roms[idx].isNewSeen else { return }
        var updated = roms[idx]
        updated.isNewSeen = true
        updateROM(updated)
    }

    /// Clears the NEW badge of every game in the current new window (Sort
    /// menu action). One batch write instead of one save per game.
    func markAllNewSeen() {
        let cutoff = NewGamesPolicy.cutoff()
        let changedIndices = roms.indices.filter { idx in
            let candidate = roms[idx]
            return !candidate.isNewSeen && candidate.dateAdded >= cutoff
        }
        guard !changedIndices.isEmpty else { return }
        lastChangeDate = Date()
        objectWillChange.send()
        var changedIDs: [UUID] = []
        for idx in changedIndices {
            roms[idx].isNewSeen = true
            changedIDs.append(roms[idx].id)
        }
        let changedSet = Set(changedIDs)
        for updated in roms where changedSet.contains(updated.id) {
            LibraryMetadataStore.shared.persist(rom: updated)
        }
        LibraryMetadataStore.shared.flushDirtyToSwiftData()
        saveROMsToDatabase(only: changedIDs)
    }
    func recordPlaySession(_ rom: ROM, duration: TimeInterval) {
        guard let idx = roms.firstIndex(where: { $0.id == rom.id }) else { return }
        var updated = roms[idx]
        updated.lastPlayed = Date()
        updated.timesPlayed += 1
        updated.totalPlaytimeSeconds += duration
        updateROM(updated)
    }

    // MARK: - SwiftData Persistence

    func saveSingleROM(_ rom: ROM) { repository.saveROM(rom) }



    // 1. Used only when adding a single folder
    func saveSingleLibraryFolderBookmark(_ folder: ROMLibraryFolder) {
        _ = folder.url.startAccessingSecurityScopedResource()
        if let data = try? folder.url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            // Send only this one row to the repository
            repository.saveLibraryFolders([(folder.url.path, data, folder.parentPath, folder.isPrimary)])
        }
    }

    // 2. Used only if you need to perform a full sync (e.g., after removing a folder)
    private func saveAllLibraryFolders() {
        var rows: [(String, Data, String?, Bool)] = []
        
        // Flatten your folders into the rows array
        for folder in primaryFolders {
            if let data = getBookmarkData(for: folder.url) {
                rows.append((folder.url.path, data, nil, true))
            }
        }
        for subfolders in subfolderMap.values {
            for sub in subfolders where sub.isPrimary {
                if let data = getBookmarkData(for: sub.url) {
                    rows.append((sub.url.path, data, sub.parentPath, true))
                }
            }
        }
        repository.saveLibraryFolders(rows)
    }

    // Helper to keep code clean
    private func getBookmarkData(for url: URL) -> Data? {
        _ = url.startAccessingSecurityScopedResource()
        return try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
    }
    
    private func saveSecurityScopedBookmarks() {
        var rows: [(String, Data, String?, Bool)] = []
        for folder in primaryFolders {
            _ = folder.url.startAccessingSecurityScopedResource()
            if let data = try? folder.url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
                rows.append((folder.url.path, data, nil, true))
            }
        }
        for (_, subfolders) in subfolderMap {
            for sub in subfolders where sub.isPrimary {
                _ = sub.url.startAccessingSecurityScopedResource()
                if let data = try? sub.url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
                    rows.append((sub.url.path, data, sub.parentPath, true))
                }
            }
        }
        if !rows.isEmpty { repository.saveLibraryFolders(rows) }
    }

    // MARK: - Folder Add/Remove Logic
    
    private func findParentForPath(_ path: String) -> String? { primaryFolders.first { path.hasPrefix($0.url.path + "/") }?.url.path }
    
    @MainActor func discoverSubfoldersWithROMs(in primaryFolder: ROMLibraryFolder, maxDepth: Int = 2) async -> [ROMLibraryFolder] {
        let primaryPaths = repository.allPrimaryFolderPaths()
        return await ROMScanner().findFoldersWithROMs(baseURL: primaryFolder.url, maxDepth: maxDepth).map {
            ROMLibraryFolder(url: $0, parentPath: primaryFolder.url.path, isPrimary: primaryPaths.contains($0.path))
        }
    }
    @MainActor func discoverSubfoldersWithROMsInFolder(folder: ROMLibraryFolder) async -> [ROMLibraryFolder] {
        let primaryPaths = repository.allPrimaryFolderPaths()
        return await ROMScanner().findFoldersWithROMs(baseURL: folder.url, maxDepth: 1).map {
            ROMLibraryFolder(url: $0, parentPath: folder.url.path, isPrimary: primaryPaths.contains($0.path))
        }
    }

    @MainActor func addPrimaryFolder(url: URL, scanAfter: Bool = true) {
        guard !isInternalPath(url), !url.path.isEmpty, !isExcludedLibraryPath(url) else { return }

        // If the folder is already registered, treat the re-add as a REFRESH:
        // re-scan it so any ROMs (including ones from a previous crashed/empty
        // scan) are picked up. Simply returning early here left a folder with 0
        // ROMs permanently un-scannable because every subsequent add was a no-op.
        if primaryFolders.contains(where: { $0.url.path == url.path }) {
            LoggerService.info(category: "ROMLibrary", "Folder already registered — re-scanning as refresh: \(url.path)")
            if scanAfter {
                isScanning = true
                scanProgress = 0
                Task {
                    await scanROMs(in: url, runAutomationAfter: true)
                }
            }
            return
        }

        let folder = ROMLibraryFolder(url: url, parentPath: nil, isPrimary: true)
        primaryFolders.append(folder)

        if !libraryFolders.contains(url) { libraryFolders.append(url) }
        startFolderScope(for: url)

        // Save only this bookmark
        saveSingleLibraryFolderBookmark(folder)

        // Trigger an incremental scan for ONLY this folder
        if scanAfter {
            isScanning = true
            scanProgress = 0
            Task { 
                await scanROMs(in: url, runAutomationAfter: true) 
            } 
        }
    }

    @MainActor func removePrimaryFolder(url: URL) {
        guard let index = primaryFolders.firstIndex(where: { $0.url.path == url.path }) else { return }
        removePrimaryFolder(at: index)
    }

    @MainActor func removePrimaryFolder(at index: Int) {
        guard index < primaryFolders.count else { return }
        let folder = primaryFolders[index]
        let folderPath = folder.url.path

        let affectedSubfolders = (subfolderMap[folderPath] ?? []).filter { !$0.isPrimary && !repository.isFolderPrimary(urlPath: $0.url.path) }
        var pathsToRemove = [folderPath]; pathsToRemove.append(contentsOf: affectedSubfolders.map { $0.url.path })

        let removedROMs = orphanedROMs(for: pathsToRemove)
        closeWindowsForRemovedROMs(removedROMs)

        primaryFolders.remove(at: index)
        for sub in affectedSubfolders { subfolderMap[folderPath]?.removeAll { $0.url.path == sub.url.path } }
        if subfolderMap[folderPath]?.isEmpty == true { subfolderMap.removeValue(forKey: folderPath) }

        let removedIDs = removedROMs.map { $0.id }
        roms = roms.filter { !removedIDs.contains($0.id) }
        stopFolderScope(for: folder.url)
        libraryFolders.removeAll { $0.path == folderPath || $0.path.hasPrefix(folderPath + "/") }
        repository.removeLibraryFolder(urlPath: folderPath, removeSubfolders: true)

        repository.deleteROMs(ids: removedIDs)
        LibraryMetadataStore.shared.deleteMetadataEntries(Set(removedROMs.map { LibraryMetadataStore.pathKey(for: $0) }))
        saveSecurityScopedBookmarks()
        updateCounts()
    }

    @MainActor func removeSubfolder(from primaryFolderPath: String, subfolderPath: String) {
        if repository.isFolderPrimary(urlPath: subfolderPath) { return }

        let removedROMs = orphanedROMs(for: [subfolderPath])
        closeWindowsForRemovedROMs(removedROMs)

        subfolderMap[primaryFolderPath]?.removeAll { $0.url.path == subfolderPath }
        if subfolderMap[primaryFolderPath]?.isEmpty == true { subfolderMap.removeValue(forKey: primaryFolderPath) }

        let removedIDs = removedROMs.map { $0.id }
        roms = roms.filter { !removedIDs.contains($0.id) }
        repository.removeLibraryFolder(urlPath: subfolderPath, removeSubfolders: true)
        repository.deleteROMs(ids: removedIDs)
        LibraryMetadataStore.shared.deleteMetadataEntries(Set(removedROMs.map { LibraryMetadataStore.pathKey(for: $0) }))
        updateCounts()
    }

    @MainActor func addSubfolder(folder: ROMLibraryFolder) {
        guard !isInternalPath(folder.url), !isExcludedLibraryPath(folder.url), let parentPath = findParentForPath(folder.url.path) else { return }
        if subfolderMap[parentPath] == nil { subfolderMap[parentPath] = [] }
        if !subfolderMap[parentPath]!.contains(where: { $0.url.path == folder.url.path }) {
            subfolderMap[parentPath]!.append(folder)
            saveSecurityScopedBookmarks()
            Task { await scanROMs(in: folder.url) }
        }
    }



    // MARK: - File Index & Rebuild

    func shouldRescanFile(path: String, size: Int64, modTime: TimeInterval) -> Bool {
        guard let sig = fileIndex[path] else { return true }
        return sig.size != size || sig.modTime != modTime
    }
    func recordFileInIndex(path: String, size: Int64, modTime: TimeInterval) { fileIndex[path] = FileSignature(size: size, modTime: modTime) }
    private func loadFileIndexFromStorage() { fileIndex = [:] }

    func rebuildLibrary(modes: Set<RebuildOption>) async {
        // 1. Prepare for the rebuild
        isScanning = true
        scanProgress = 0
        
        // 2. Perform the heavy work. 
        // Since ROMLibrary and ROMRepository are both @MainActor, 
        // we can't simply move them to a background thread without a new ModelContext.
        // However, we can break the work into smaller chunks and yield to the main loop
        // using Task.yield(), which prevents the UI from being completely locked.
        
        if modes.contains(.boxartRebuild) {
            for i in 0..<roms.count {
                roms[i].hasBoxArt = false
                if i % 100 == 0 { await Task.yield() }
            }
        }
        
        if modes.contains(.idRebuild) {
            for i in 0..<roms.count {
                roms[i].crc32 = nil
                roms[i].thumbnailLookupSystemID = nil
                roms[i].metadata?.title = nil
                roms[i].metadata?.year = nil
                roms[i].metadata?.publisher = nil
                roms[i].metadata?.developer = nil
                roms[i].metadata?.genre = nil
                if i % 100 == 0 { await Task.yield() }
            }
        }
        
        if modes.contains(.refresh) || modes.contains(.everything) || modes.contains(.idRebuild) {
            // Save the cleared/modified state
            saveROMsToDatabase()
            
            let folders = primaryFolders.map { $0.url }
            for (index, folder) in folders.enumerated() {
                if !isScanning { break }
                // Update progress based on folder index
                scanProgress = Double(index) / Double(max(folders.count, 1))
                await scanROMs(in: folder, runAutomationAfter: folder == folders.last)
            }
        } else if modes.contains(.boxartRebuild) {
            saveROMsToDatabase()
        }
        
        isScanning = false
        scanProgress = 1.0
    }

    @MainActor func rescanLibrary(at folderURL: URL) async {
        isScanning = true
        await scanROMs(in: folderURL, runAutomationAfter: true)
        isScanning = false
    }

    @MainActor func refreshFolder(at folderURL: URL) async {
        isScanning = true; scanCancellationToken.reset()
        let folderPath = folderURL.path; let prefix = folderPath.hasSuffix("/") ? folderPath : folderPath + "/"
        let existingROMs = roms.filter { $0.path.path == folderPath || $0.path.path.hasPrefix(prefix) }
        let existingPaths = Set(existingROMs.map { $0.path.path })

        let scanner = ROMScanner()
        // Load the on-disk file index so unchanged files can be skipped on re-scan.
        loadFileIndexFromStorage()
        let romFileURLs = await scanner.getROMFiles(in: folderURL) { p in DispatchQueue.main.async { self.scanProgress = p } }
        
        // Determine which files need to be rescanned.
        // A file needs rescanning if it is not in our saved index, or if its size or
        // modification time has changed since it was last indexed.
        let newFileURLs: [URL] = romFileURLs.filter { url in
            let resourceValues = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            guard let rv = resourceValues else { return true }
            let fileSize = Int64(rv.fileSize ?? 0)
            let modTime = rv.contentModificationDate?.timeIntervalSince1970 ?? -1
            
            // Check if this file is already in our index with matching size/modTime.
            if let sig = fileIndex[url.path] {
                // File is in index → only include if size or modTime changed.
                return sig.size != fileSize || sig.modTime != modTime
            }
            // Not in index → must scan to discover it.
            return true
        }
        let scannedPaths = Set(newFileURLs.map { $0.path })

        var newROMsToAdd: [ROM] = []
        if !newFileURLs.isEmpty {
            let scannedROMs = await scanner.scan(urls: newFileURLs) { _ in }
            newROMsToAdd = processNewROMs(scannedROMs, existingROMPaths: existingPaths)
        }

        // Rows for archive members are checked against the members the archive
        // still reports, not just against the outer file. Otherwise a row whose
        // inner file stopped being a ROM (e.g. an extension removed from
        // SystemDatabase.json) outlives its archive's refresh forever. Member
        // listing is limited to archives that actually have member rows, and it
        // never prunes an archive that a whole-archive system owns.
        let archivesWithMemberRows = Set(existingROMs.compactMap { rom -> String? in
            guard rom.innerROMPath != nil else { return nil }
            if let systemID = rom.systemID, ArchiveExtractor.isArchiveAwareSystem(systemID) { return nil }
            return rom.path.path
        })
        var scannedMemberKeys: Set<String> = []
        for url in romFileURLs where archivesWithMemberRows.contains(url.path) {
            for inner in ROMIdentifier.listInnerROMs(url: url) {
                scannedMemberKeys.insert(url.path + "\u{0}" + inner.relativePath)
            }
        }

        let deletedROMs = existingROMs.filter { rom in
            guard let inner = rom.innerROMPath else {
                return !scannedPaths.contains(rom.path.path)
            }
            return !scannedMemberKeys.contains(rom.path.path + "\u{0}" + inner)
        }

        if !newROMsToAdd.isEmpty {
            withAnimation(.easeInOut(duration: 0.3)) { self.roms.append(contentsOf: newROMsToAdd); self.roms.sort { $0.displayName < $1.displayName } }
            repository.saveROMs(newROMsToAdd)

            // Record file signatures so future refreshes skip unchanged files.
            for rom in newROMsToAdd {
                let resourceValues = try? rom.path.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                if let rv = resourceValues {
                    recordFileInIndex(path: rom.path.path, size: Int64(rv.fileSize ?? 0), modTime: rv.contentModificationDate?.timeIntervalSince1970 ?? 0)
                }
            }

            if !RunningGamesTracker.shared.isGameRunning {
                await LibraryAutomationCoordinator.shared.runAfterLibraryUpdate(library: self, targetROMs: newROMsToAdd)
                // MetadataSyncCoordinator.runAfterLibraryUpdate is launched from
                // LibraryAutomationCoordinator Phase 3b (background Task). Calling it
                // here too would run the LaunchBox parse/index twice on the same
                // refresh — the ~30 s regression we are fixing.
            }
        }

        if !deletedROMs.isEmpty {
            let deletedIDs = Set(deletedROMs.map { $0.id })
            roms.removeAll { deletedIDs.contains($0.id) }
            repository.deleteROMs(ids: deletedROMs.map { $0.id })
            LibraryMetadataStore.shared.deleteMetadataEntries(Set(deletedROMs.map { LibraryMetadataStore.pathKey(for: $0) }))
            for path in Set(deletedROMs.map { $0.path.path }) { fileIndex.removeValue(forKey: path) }
        }

        updateCounts()
        lastChangeDate = Date()
        isScanning = false
    }

    @MainActor func refreshAll() async {
        for folder in libraryFolders {
            await refreshFolder(at: folder)
        }
    }

    @MainActor func rebuildFolder(folder: ROMLibraryFolder, option: RebuildOption) async { await rebuildLibrary(modes: [option]) }

    func fillMetadataForExistingROMs() async {
        guard !roms.isEmpty else { return }
        
        let needsEnrichment = roms.filter { rom in
            !rom.isHidden &&
            rom.crc32 != nil &&
            !rom.enrichmentAttempted
        }
        guard !needsEnrichment.isEmpty else { return }
        
        LoggerService.info(category: "ROMLibrary", "Enriching metadata for \(needsEnrichment.count) existing ROMs with CRC but no enrichment attempt")
        
        let groupedBySystem = Dictionary(grouping: needsEnrichment) { $0.systemID ?? "unknown" }
        var enrichedCount = 0
        var enrichedIDs: [UUID] = []
        
        for (systemID, romsForSystem) in groupedBySystem {
            guard SystemDatabase.system(forID: systemID) != nil else { continue }
            
            await LibretroMetadataLibrary.shared.ensureLoaded(for: systemID)
            
            for rom in romsForSystem {
                var enriched = await LibretroMetadataLibrary.shared.enrich(rom: rom)
                enriched.enrichmentAttempted = true
                
                if enriched.metadata?.players != rom.metadata?.players ||
                   enriched.metadata?.genre != rom.metadata?.genre {
                    enriched.enrichmentFailed = false
                } else {
                    enriched.enrichmentFailed = true
                }
                
                if let idx = roms.firstIndex(where: { $0.id == enriched.id }) {
                    roms[idx] = enriched
                }
                enrichedIDs.append(enriched.id)
                enrichedCount += 1
                
                if enrichedCount % 500 == 0 {
                    #if LOG_DEBUG
                    LoggerService.debug(category: "ROMLibrary", "Enrichment progress: \(enrichedCount)/\(needsEnrichment.count)")
                    #endif
                    await Task.yield()
                }
            }
            
            await Task.yield()
        }
        
        if !enrichedIDs.isEmpty {
            saveROMsToDatabase(only: enrichedIDs)
            LoggerService.info(category: "ROMLibrary", "Enrichment complete: \(enrichedCount) ROMs processed")
        }
    }

    /// Async launch load. The SQLite fetch, JSON decode, and string-only
    /// merge all run off the main thread; the main thread only publishes.
    /// The list appears as soon as the background pass finishes instead of
    /// blocking the first frame.
    private func initializeLibraryAsync(cacheTask: Task<[ROM]?, Never>? = nil, container: ModelContainer?) async {
        let cachedTask = cacheTask ?? Task.detached(priority: .userInitiated) {
            await Self.readDisplayCacheOffMain()
        }

        // Fast path validation runs entirely off-main: decode + row count.
        // The main thread pays exactly one hop — the publish — whenever it
        // first frees up, so data lands before or with the first render.
        let decision = await Task.detached(priority: .userInitiated) { () -> (roms: [ROM], count: Int)? in
            guard let cached = await cachedTask.value else { return nil }
            guard let container else { return nil }
            let context = ModelContext(container)
            let count = (try? context.fetchCount(FetchDescriptor<ROMEntry>())) ?? -1
            return (cached, count)
        }.value

        // Fast path: last session's fully-resolved rows, verified by row
        // count, corrected by the background verify pass. Folder restore and
        // purges run AFTER the publish: bookmark resolution must not delay
        // data, and purge needs the restored folder list to be safe.
        if let cached = decision?.roms, let dbCount = decision?.count, dbCount == cached.count {
            LoggerService.info(category: "ROMLibrary", "Display cache hit: \(cached.count) rows")
            roms = cached
            isInitializing = false
            migrateLegacyUserDefaultsToSwiftData()
            restoreLibraryAccess()
            purgeROMsOutsideLibraryFolders()
            loadFileIndexFromStorage()
            updateCounts()
            Task { await self.verifyLibraryAsync() }
            Task { @MainActor in
                StableIdentityMigration.runIfNeeded(library: self)
            }
            Task { await self.healSwitchClassificationIfNeeded() }
            Task {
                await self.fillMetadataForExistingROMs()
            }
            return
        }

        // Full path (cache miss or drift): restore folders BEFORE any purge
        // can run — purge treats an empty folder list as "everything invalid".
        migrateLegacyUserDefaultsToSwiftData()
        restoreLibraryAccess()
        let fetched = await fetchROMsOffMain()
        let records = LibraryMetadataStore.shared.recordsSnapshot()
        let merged = await Task.detached(priority: .userInitiated) { () -> [ROM] in
            fetched.map {
                LibraryMetadataStore.lightweightMerge(
                    rom: $0,
                    record: records[LibraryMetadataStore.pathKey(for: $0)])
            }
        }.value
        roms = merged
        purgeROMsOutsideLibraryFolders()
        loadFileIndexFromStorage()
        updateCounts()
        isInitializing = false

        // Heavy file work (orphan stats, full art resolution, thumbnail
        // warm-up) runs after the first frame to keep launch instant.
        Task { await self.deferredLaunchWork() }

        // One-shot stable-identity migration. Runs once ever, on the first
        // launch after the update. Deferred so launch stays fast.
        Task { @MainActor in
            StableIdentityMigration.runIfNeeded(library: self)
        }

        // Repair Switch rows left without classification (e.g. an older
        // build downgrade-migrated the store and dropped the switch
        // columns). Classifies off-main, applies on Main. No-op when clean.
        Task { await self.healSwitchClassificationIfNeeded() }

        Task {
            // Background fill of metadata for existing ROMs that have CRC but no enrichment attempt
            await self.fillMetadataForExistingROMs()
        }
    }

    /// Fetch and decode all rows on a background context. The main context
    /// is never touched here, so the first frame stays responsive while a
    /// large library loads.
    private func fetchROMsOffMain() async -> [ROM] {
        guard let container = SwiftDataContainer.shared.container else { return [] }
        return await Task.detached(priority: .userInitiated) { () -> [ROM] in
            let context = ModelContext(container)
            let descriptor = FetchDescriptor<ROMEntry>()
            guard let entries = try? context.fetch(descriptor) else { return [] }
            return entries.compactMap { ROMRepository.map(entry: $0) }
        }.value
    }

    /// Background correction for the display-cache fast path. Re-runs the
    /// full fetch and merge, publishes only on drift, then runs the normal
    /// deferred file work.
    private func verifyLibraryAsync() async {
        let fetched = await fetchROMsOffMain()
        let records = LibraryMetadataStore.shared.recordsSnapshot()
        let merged = await Task.detached(priority: .userInitiated) { () -> [ROM] in
            fetched.map {
                LibraryMetadataStore.lightweightMerge(
                    rom: $0,
                    record: records[LibraryMetadataStore.pathKey(for: $0)])
            }
        }.value
        // Metadata IS a real difference: cache rows carry none, so publish
        // merged rows (which re-attach it from LibraryMetadataStore) when it
        // is missing. Art is copied back from the cached rows first: merged
        // rows never carry art, and publishing them as-is flashes every
        // cover to a placeholder until the art pass re-resolves it.
        let metadataMissing = roms.contains { $0.metadata == nil }
            && merged.contains { $0.metadata != nil }
        if metadataMissing || Self.withoutArt(merged) != Self.withoutArt(roms) {
            var withArt = merged
            let artByID = Dictionary(roms.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for i in withArt.indices {
                if let cached = artByID[withArt[i].id] {
                    withArt[i].boxArtLocalPath = cached.boxArtLocalPath
                    withArt[i].hasBoxArt = cached.hasBoxArt
                    withArt[i].needsAutomaticBoxArt = cached.needsAutomaticBoxArt
                    withArt[i].titleScreenLocalPath = cached.titleScreenLocalPath
                    withArt[i].hasTitleScreen = cached.hasTitleScreen
                    withArt[i].screenshotPaths = cached.screenshotPaths
                }
            }
            roms = withArt
            purgeROMsOutsideLibraryFolders()
            loadFileIndexFromStorage()
            updateCounts()
        }
        await deferredLaunchWork()
    }

    /// Rows with file-resolved art fields and metadata cleared. Lets the
    /// verify pass tell real content drift apart from art/metadata the
    /// background passes re-resolve (cache rows carry no metadata).
    private static nonisolated func withoutArt(_ roms: [ROM]) -> [ROM] {
        roms.map {
            var r = $0
            r.metadata = nil
            r.boxArtLocalPath = URL(fileURLWithPath: "")
            r.hasBoxArt = false
            r.needsAutomaticBoxArt = true
            r.titleScreenLocalPath = URL(fileURLWithPath: "")
            r.hasTitleScreen = false
            r.screenshotPaths = []
            return r
        }
    }

    // MARK: - Display Cache (fast launch path)

    /// Last session's fully-resolved rows, verified by row count at launch.
    /// Falls back to the full fetch on any miss so the list is never wrong.
    /// Format: byte-packed via DisplayCacheCodec (no reflection, no boxed
    /// object graph — decodes 2 100 rows in milliseconds off-main).

    private static nonisolated var displayCacheURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("TruchiEmu/LibraryDisplayCache.bin")
    }

    private static nonisolated func readDisplayCacheOffMain() async -> [ROM]? {
        await Task.detached(priority: .userInitiated) { () -> [ROM]? in
            guard let data = try? Data(contentsOf: displayCacheURL, options: .alwaysMapped) else { return nil }
            return DisplayCacheCodec.decode(data)
        }.value
    }

    /// Write-through for the display cache, debounced. Covers every library
    /// mutation because all of them publish through `roms` didSet.
    private func scheduleDisplayCacheWrite() {
        cacheWriteTask?.cancel()
        cacheWriteTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self else { return }
            let snapshot = self.roms
            await Task.detached(priority: .utility) {
                Self.writeDisplayCache(snapshot)
            }.value
        }
    }

    private static nonisolated func writeDisplayCache(_ roms: [ROM]) {
        // Metadata is stripped: descriptions/genres are the bulk of the
        // payload. The grid reads only top-level ROM fields. Metadata
        // re-attaches from LibraryMetadataStore in verifyLibraryAsync.
        // Round-trip self-check: a bad write is deleted rather than left
        // where the next launch would decode it.
        let stripped = roms.map {
            var r = $0
            r.metadata = nil
            return r
        }
        guard var data = DisplayCacheCodec.encode(stripped) else { return }
        #if DEBUG
        if let decoded = DisplayCacheCodec.decode(data), decoded.count == stripped.count,
           decoded.first?.id == stripped.first?.id,
           decoded.last?.id == stripped.last?.id {
            // Round-trip OK.
        } else {
            LoggerService.error(category: "ROMLibrary", "Display cache round-trip check FAILED; deleting cache")
            data = Data()
        }
        #endif
        guard !data.isEmpty else { return }
        try? data.write(to: displayCacheURL, options: .atomic)
    }

    /// Post-first-frame file work for launch. Orphan purges stat every ROM
    /// file and art resolution lists boxart directories, so both run off
    /// the main thread with results applied back in single batches.
    private func deferredLaunchWork() async {
        await purgeOrphanedROMsAsync()
        await resolveArtworkAsync()
        BoxArtThumbnailService.shared.warmThumbnails(for: self.roms)
        LoggerService.info(category: "ROMLibrary", "Launch art resolved: \(roms.filter(\.hasBoxArt).count)/\(roms.count) have art")
    }

    /// Async orphan purge. The stat-per-ROM loop runs off-main; removals and
    /// store updates apply on the main thread in one batch.
    private func purgeOrphanedROMsAsync() async {
        let snapshots = roms.map {
            (id: $0.id, path: $0.path.path, leaf: $0.path.lastPathComponent.lowercased())
        }
        let orphanIDs = await Task.detached(priority: .utility) { () -> [UUID] in
            var ids: [UUID] = []
            let manager = FileManager.default
            for snap in snapshots {
                if snap.leaf.hasPrefix("._") || !manager.fileExists(atPath: snap.path) {
                    ids.append(snap.id)
                }
            }
            return ids
        }.value
        guard !orphanIDs.isEmpty else { return }

        let idSet = Set(orphanIDs)
        let orphans = roms.filter { idSet.contains($0.id) }
        roms.removeAll { idSet.contains($0.id) }
        repository.deleteROMs(ids: orphanIDs)
        LibraryMetadataStore.shared.deleteMetadataEntries(Set(orphans.map { LibraryMetadataStore.pathKey(for: $0) }))
        for path in Set(orphans.map { $0.path.path }) { fileIndex.removeValue(forKey: path) }
        updateCounts()
    }

    /// Full per-ROM art resolution in ONE off-main pass. Direct filename
    /// checks first; ROMs without standard-named art fall through to the
    /// broad directory-scan resolver in the same pass, so every row lands
    /// at its final art state and publishes once. Two separate passes
    /// instead flashed non-standard-named covers to placeholders between
    /// them. BoxArtService is captured on the main actor; its resolver is
    /// nonisolated and lock-guarded, so calling it here is safe.
    private func resolveArtworkAsync() async {
        let boxArt = BoxArtService.shared
        let snapshots = roms
        let resolved = await Task.detached(priority: .utility) { () -> [ROM] in
            let manager = FileManager.default
            return snapshots.map { rom in
                var m = rom
                m.refreshDerivedFields(broadResolve: false)
                if !m.hasBoxArt, let found = boxArt.resolveLocalBoxArt(for: m) {
                    m.boxArtLocalPath = found
                    m.hasBoxArt = true
                    m.needsAutomaticBoxArt = false
                }
                if !m.screenshotPaths.isEmpty {
                    m.screenshotPaths = m.screenshotPaths.filter { manager.fileExists(atPath: $0.path) }
                }
                return m
            }
        }.value
        guard !resolved.isEmpty else { return }
        let byID = Dictionary(uniqueKeysWithValues: resolved.map { ($0.id, $0) })
        // Copy back only file-resolved fields so user edits made while the
        // background pass ran (favorites, playtime) are never clobbered.
        // Single assignment: roms.didSet rebuilds the ID index on every
        // mutation, so per-element writes here spin the main thread.
        var updated = roms
        for i in updated.indices {
            guard let r = byID[updated[i].id] else { continue }
            updated[i].boxArtLocalPath = r.boxArtLocalPath
            updated[i].hasBoxArt = r.hasBoxArt
            updated[i].needsAutomaticBoxArt = r.needsAutomaticBoxArt
            updated[i].titleScreenLocalPath = r.titleScreenLocalPath
            updated[i].hasTitleScreen = r.hasTitleScreen
            updated[i].screenshotPaths = r.screenshotPaths
        }
        // Publish only on change: an identical assignment still fires didSet
        // (index rebuild), the view-model refresh, and a cache rewrite.
        if updated != roms {
            roms = updated
            // Signal content change. The grid view model dedups library updates
            // on count + date; without this it keeps the pre-resolution rows and
            // art never appears.
            lastChangeDate = Date()
        }
    }

}
