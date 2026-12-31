import Foundation
import SwiftData

// MARK: - ROM Repository

// Typed repository for ROM and library folder operations using SwiftData.
// Encapsulates all persistence logic for ROMEntry and LibraryFolder models.
@MainActor
final class ROMRepository {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    // MARK: - ROM Operations
    func deleteAllROMS() {
        let descriptor = FetchDescriptor<ROMEntry>()
        do {
            let entries = try context.fetch(descriptor)
            for entry in entries {
                context.delete(entry)
            }
            try context.save()
            LoggerService.info(category: "ROMRepository", "Deleted all ROM entries.")
        } catch {
            LoggerService.error(category: "ROMRepository", "Failed to delete all ROMs: \(error.localizedDescription)")
        }
    }

    // Fetch the first valid (non-BIOS, non-hidden) ROM for a given system.
    func firstROM(forSystemID systemID: String) -> ROM? {
        let descriptor = FetchDescriptor<ROMEntry>(
            predicate: #Predicate { 
                $0.systemID == systemID && !$0.isBios && !$0.isHidden 
            }
        )
        do {
            let entries = try context.fetch(descriptor)
            if let entry = entries.first {
                return rom(from: entry)
            }
        } catch {
            LoggerService.error(category: "ROMRepository", "Failed to fetch first ROM for system \(systemID): \(error.localizedDescription)")
        }
        return nil
    }

    // Fetch all ROMs and map them to ROM structs.
    func allROMs() -> [ROM] {
        let descriptor = FetchDescriptor<ROMEntry>()
        do {
            let entries = try context.fetch(descriptor)
            return entries.compactMap { rom(from: $0) }
        } catch {
            LoggerService.error(category: "ROMRepository", "Failed to fetch ROMs: \(error.localizedDescription)")
            return []
        }
    }

    // Fetch ROMs by IDs and map them to ROM structs.
    func roms(ids: [UUID]) -> [ROM] {
        let idSet = Set(ids)
        let descriptor = FetchDescriptor<ROMEntry>()
        do {
            let entries = try context.fetch(descriptor)
            return entries.filter { idSet.contains($0.id) }.compactMap { rom(from: $0) }
        } catch {
            LoggerService.error(category: "ROMRepository", "Failed to fetch ROMs by IDs: \(error.localizedDescription)")
            return []
        }
    }

    // Bulk upsert ROM entries into the store.
    // Uses a single batch fetch + dictionary lookup to avoid N+1 queries.
    // All inserts/updates happen before a single context.save() to minimize WAL flushes.
    //
    // IMPORTANT: ROM identity is the file PATH, not the throwaway `UUID` generated
    // at scan time. Each scan produces fresh UUIDs, so keying the upsert on `id`
    // would turn a re-scan into duplicate inserts of stale entries. Instead we key
    // on path: when a scanned ROM's path already exists we reuse that entry's `id`,
    // so the upsert matches (update) rather than inserting a duplicate.
    func saveROMs(_ roms: [ROM]) {
        guard !roms.isEmpty else { return }

        // 1. Single batch fetch of ALL existing ROM entries (one SQLite query)
        let allDescriptor = FetchDescriptor<ROMEntry>()
        let existingEntries: [ROMEntry]
        do {
            existingEntries = try context.fetch(allDescriptor)
        } catch {
            LoggerService.error(category: "ROMRepository", "Failed to fetch existing ROMs for batch save: \(error.localizedDescription)")
            return
        }

        // 2. Build path → ROMEntry lookup map for O(1) access.
        // ROMs extracted from archives share the archive path but differ by
        // innerROMPath, so include innerROMPath in the key to keep them distinct.
        var existingByPath: [String: ROMEntry] = [:]
        var existingByStableKey: [String: ROMEntry] = [:]
        for entry in existingEntries {
            let key = entry.path + (entry.innerROMPath ?? "")
            existingByPath[key] = entry
            // Secondary map: same game at a new path (moved/renamed file)
            // keeps its database row and per-game fields via the stable key.
            if let stable = entry.stableKey, !stable.isEmpty {
                existingByStableKey[stable] = entry
            }
        }

        // 3. Upsert all ROMs using the in-memory map (no additional queries).
        // When the path matches an existing entry, reuse its id so SwiftData
        // performs an UPDATE instead of creating a duplicate INSERT.
        // When only the stable key matches, the file moved: reuse the row so
        // favorites, playtime and core choice survive the move.
        for var rom in roms {
            let key = rom.path.path + (rom.innerROMPath ?? "")
            if let existing = existingByPath[key] {
                rom.id = existing.id
                // Backfill rows created before stableKey existed.
                if rom.stableKey == nil { rom.stableKey = existing.stableKey }
                updateROMEntry(existing, from: rom)
            } else if let existing = existingByStableKey[rom.stableIdentityKey] {
                rom.id = existing.id
                updateROMEntry(existing, from: rom)
            } else {
                let entry = romEntry(from: rom)
                context.insert(entry)
            }
        }

        // 4. Single save — triggers one WAL commit instead of N
        do {
            try context.save()
            LoggerService.info(category: "ROMRepository", "Saved \(roms.count) ROMs.")
        } catch {
            LoggerService.error(category: "ROMRepository", "Failed to save ROMs: \(error.localizedDescription)")
        }
    }

    // Save a single ROM entry by ID. Use for targeted updates (favorites, play sessions, etc.).
    func saveROM(_ rom: ROM) {
        let descriptor = FetchDescriptor<ROMEntry>(
            predicate: #Predicate { $0.id == rom.id }
        )
        do {
            let results = try context.fetch(descriptor)
            if let existing = results.first {
                updateROMEntry(existing, from: rom)
            } else {
                let entry = romEntry(from: rom)
                context.insert(entry)
            }
            try context.save()
            LoggerService.info(category: "ROMRepository", "Saved ROM '\(rom.name)'.")
        } catch {
            LoggerService.error(category: "ROMRepository", "Failed to save ROM '\(rom.name)': \(error.localizedDescription)")
        }
    }

    // Delete ROMs by their unique identifiers.
    // This is the most efficient way to delete specific entries when IDs are already known.
    func deleteROMs(ids: [UUID]) {
        guard !ids.isEmpty else { return }
        
        let idSet = Set(ids)
        do {
            // 1. Fetch all entries to delete
            // Note: SwiftData #Predicate doesn't support Set.contains with 1000+ items well due to SQLite limits.
            // We fetch all and filter in memory, which is O(N) where N is total ROMs, but avoids the O(N*M) complexity.
            let descriptor = FetchDescriptor<ROMEntry>()
            let allEntries = try context.fetch(descriptor)
            let entriesToDelete = allEntries.filter { idSet.contains($0.id) }
            
            let count = entriesToDelete.count
            for entry in entriesToDelete {
                context.delete(entry)
            }
            
            if count > 0 {
                try context.save()
                LoggerService.info(category: "ROMRepository", "Deleted \(count) ROM entries by ID.")
            }
        } catch {
            LoggerService.error(category: "ROMRepository", "Failed to delete ROMs by ID: \(error.localizedDescription)")
        }
    }

    // Delete ROMs whose path starts with any of the given path prefixes.
    // Uses range-based fetching for common folder deletions to avoid fetching the entire database.
    func deleteROMsByPath(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        
        do {
            var entriesToDelete: [ROMEntry] = []
            
            // If we have just a few paths (e.g. folder removals), use efficient range queries.
            if paths.count < 10 {
                for path in paths {
                    // range query: path >= folder && path < folder + "\u{FFFF}"
                    let nextPath = path + "\u{FFFF}"
                    let descriptor = FetchDescriptor<ROMEntry>(
                        predicate: #Predicate<ROMEntry> { $0.path >= path && $0.path < nextPath }
                    )
                    entriesToDelete.append(contentsOf: try context.fetch(descriptor))
                }
            } else {
                // Many paths: fall back to O(N) fetch + O(1) Set lookup
                let pathSet = Set(paths)
                let allDescriptor = FetchDescriptor<ROMEntry>()
                let allEntries = try context.fetch(allDescriptor)
                entriesToDelete = allEntries.filter { entry in
                    pathSet.contains(entry.path) || paths.contains { entry.path.hasPrefix($0) }
                }
            }
            
            let count = entriesToDelete.count
            for entry in entriesToDelete {
                context.delete(entry)
            }
            
            if count > 0 {
                try context.save()
                LoggerService.info(category: "ROMRepository", "Deleted \(count) ROM entries by path.")
            }
        } catch {
            LoggerService.error(category: "ROMRepository", "Failed to delete ROMs by path: \(error.localizedDescription)")
        }
    }

    // MARK: - Library Folder Operations

    // Load all library folders.
    func loadLibraryFolders() -> [(urlPath: String, bookmarkData: Data, parentPath: String?, isPrimary: Bool)] {
        let descriptor = FetchDescriptor<LibraryFolder>()
        do {
            let folders = try context.fetch(descriptor)
            return folders.map { ($0.urlPath, $0.bookmarkData, $0.parentPath, $0.isPrimary) }
        } catch {
            LoggerService.error(category: "ROMRepository", "Failed to load library folders: \(error.localizedDescription)")
            return []
        }
    }

    // Bulk upsert library folders.
    func saveLibraryFolders(_ folders: [(String, Data, String?, Bool)]) {
        for (urlPath, bookmarkData, parentPath, isPrimary) in folders {
            let descriptor = FetchDescriptor<LibraryFolder>(
                predicate: #Predicate { $0.urlPath == urlPath }
            )
            if let existing = try? context.fetch(descriptor).first {
                existing.bookmarkData = bookmarkData
                existing.parentPath = parentPath
                existing.isPrimary = isPrimary
            } else {
                let folder = LibraryFolder(
                    urlPath: urlPath,
                    bookmarkData: bookmarkData,
                    parentPath: parentPath,
                    isPrimary: isPrimary
                )
                context.insert(folder)
            }
        }

        do {
            try context.save()
            LoggerService.info(category: "ROMRepository", "Saved \(folders.count) library folders.")
        } catch {
            LoggerService.error(category: "ROMRepository", "Failed to save library folders: \(error.localizedDescription)")
        }
    }

    // Remove a library folder, optionally deleting subfolders too.
    func removeLibraryFolder(urlPath: String, removeSubfolders: Bool) {
        do {
            let descriptor = FetchDescriptor<LibraryFolder>()
            let folders = try context.fetch(descriptor)

            for folder in folders {
                if folder.urlPath == urlPath {
                    context.delete(folder)
                } else if removeSubfolders && folder.parentPath == urlPath {
                    context.delete(folder)
                }
            }

            try context.save()
            LoggerService.info(category: "ROMRepository", "Removed library folder: \(urlPath)")
        } catch {
            LoggerService.error(category: "ROMRepository", "Failed to remove library folder: \(error.localizedDescription)")
        }
    }

    // Check if a folder is marked as primary.
    func isFolderPrimary(urlPath: String) -> Bool {
        let descriptor = FetchDescriptor<LibraryFolder>(
            predicate: #Predicate { $0.urlPath == urlPath && $0.isPrimary }
        )
        return (try? context.fetch(descriptor).count) ?? 0 > 0
    }

    // Mark a folder as primary, and update sibling subfolders.
    func markFolderAsPrimary(urlPath: String, parentPath: String?) {
        do {
            // If this is a top-level folder, clear other top-level primary flags
            if parentPath == nil {
                let topFolders = FetchDescriptor<LibraryFolder>(
                    predicate: #Predicate<LibraryFolder> { $0.parentPath == nil }
                )
                let folders = try context.fetch(topFolders)
                for folder in folders {
                    folder.isPrimary = (folder.urlPath == urlPath)
                }
            }

            try context.save()
        } catch {
            LoggerService.error(category: "ROMRepository", "Failed to mark folder as primary: \(error.localizedDescription)")
        }
    }

    // Load primary folders (isPrimary=true or parentPath=nil).
    func loadPrimaryFolders() -> [(String, Data, String?, Bool)] {
        do {
            let descriptor = FetchDescriptor<LibraryFolder>(
                predicate: #Predicate<LibraryFolder> { $0.isPrimary || $0.parentPath == nil }
            )
            let folders = try context.fetch(descriptor)
            return folders.map { ($0.urlPath, $0.bookmarkData, $0.parentPath, $0.isPrimary) }
        } catch {
            LoggerService.error(category: "ROMRepository", "Failed to load primary folders: \(error.localizedDescription)")
            return []
        }
    }

    func allPrimaryFolderPaths() -> Set<String> {
        let paths = loadPrimaryFolders().map { $0.0 }
        return Set(paths)
    }

    // Load subfolders of a given parent path.
    func loadSubfolders(parentPath: String) -> [(String, Data, String?, Bool)] {
        let descriptor = FetchDescriptor<LibraryFolder>(
            predicate: #Predicate { $0.parentPath == parentPath }
        )
        do {
            let folders = try context.fetch(descriptor)
            return folders.map { ($0.urlPath, $0.bookmarkData, $0.parentPath, $0.isPrimary) }
        } catch {
            LoggerService.error(category: "ROMRepository", "Failed to load subfolders: \(error.localizedDescription)")
            return []
        }
    }

    // MARK: - Mapping Helpers

    // Create a ROM struct from a ROMEntry @Model.
    private func rom(from entry: ROMEntry) -> ROM? {
        Self.map(entry: entry)
    }

    /// Non-isolated mapper so launch can fetch and decode rows on a
    /// background context without blocking the main thread.
    nonisolated static func map(entry: ROMEntry) -> ROM? {
        let metadata: ROMMetadata? = entry.metadataJSON.flatMap {
            let decoder = JSONDecoder()
            return try? decoder.decode(ROMMetadata.self, from: Data($0.utf8))
        }

        let screenshotPaths: [URL] = entry.screenshotPathsJSON.flatMap {
            let decoder = JSONDecoder()
            return try? decoder.decode([String].self, from: Data($0.utf8))
        }?.map { URL(fileURLWithPath: $0) } ?? []

        let settings: ROMSettings? = entry.settingsJSON.flatMap {
            let decoder = JSONDecoder()
            return try? decoder.decode(ROMSettings.self, from: Data($0.utf8))
        }

        var rom = ROM(
            id: entry.id,
            name: entry.name,
            path: URL(fileURLWithPath: entry.path),
            systemID: entry.systemID,
            originalSystemID: entry.originalSystemID,
            isFavorite: entry.isFavorite,
            lastPlayed: entry.lastPlayed,
            dateAdded: entry.dateAdded,
            totalPlaytimeSeconds: entry.totalPlaytimeSeconds,
            timesPlayed: entry.timesPlayed,
            selectedCoreID: entry.selectedCoreID,
            customName: entry.customName,
            useCustomCore: entry.useCustomCore,
            metadata: metadata,
            isBios: entry.isBios,
            isHidden: entry.isHidden,
            category: entry.category,
            crc32: entry.crc32,
            thumbnailLookupSystemID: entry.thumbnailLookupSystemID,
            screenshotPaths: screenshotPaths,
            settings: settings ?? ROMSettings(),
            raGameId: entry.raGameId,
            raMatchStatus: entry.raMatchStatus,
            enrichmentAttempted: entry.enrichmentAttempted,
            enrichmentFailed: entry.enrichmentFailed
        )
        rom.mameRomType = entry.mameRomType
        rom.innerROMPath = entry.innerROMPath
        rom.md5 = entry.md5
        rom.stableKey = entry.stableKey
        rom.boxArtRequestedRegion = entry.boxArtRequestedRegion
        rom.boxArtRegionTag = entry.boxArtRegionTag
        rom.boxArtFetchedAt = entry.boxArtFetchedAt
        rom.hasTitleScreen = entry.hasTitleScreen ?? false
        rom.switchTitleID = entry.switchTitleID
        rom.switchBaseTitleID = entry.switchBaseTitleID
        rom.switchContentType = entry.switchContentType
        rom.switchVersion = entry.switchVersion
        rom.switchEnabled = entry.switchEnabled ?? true
        rom.isNewSeen = entry.isNewSeen ?? false
        return rom
    }

    private static let sharedEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }()

    // Create a ROMEntry @Model from a ROM struct.
    private func romEntry(from rom: ROM) -> ROMEntry {
        let metadataJSON: String? = rom.metadata.flatMap {
            return String(data: try! Self.sharedEncoder.encode($0), encoding: .utf8)
        }

        let screenshotPathsJSON: String? = {
            let paths = rom.screenshotPaths.map { $0.path }
            return String(data: try! Self.sharedEncoder.encode(paths), encoding: .utf8)
        }()

        let settingsJSON: String? = {
            return String(data: try! Self.sharedEncoder.encode(rom.settings), encoding: .utf8)
        }()

        return ROMEntry(
            id: rom.id,
            name: rom.name,
            path: rom.path,
            systemID: rom.systemID,
            originalSystemID: rom.originalSystemID,
            isFavorite: rom.isFavorite,
            lastPlayed: rom.lastPlayed,
            totalPlaytimeSeconds: rom.totalPlaytimeSeconds,
            timesPlayed: rom.timesPlayed,
            selectedCoreID: rom.selectedCoreID,
            customName: rom.customName,
            useCustomCore: rom.useCustomCore,
            metadataJSON: metadataJSON,
            isBios: rom.isBios,
            isHidden: rom.isHidden,
            dateAdded: rom.dateAdded,
            category: rom.category,
            crc32: rom.crc32,
            md5: rom.md5,
            stableKey: rom.stableIdentityKey,
            mameRomType: rom.mameRomType,
            thumbnailLookupSystemID: rom.thumbnailLookupSystemID,
            screenshotPathsJSON: screenshotPathsJSON,
            settingsJSON: settingsJSON,
            isIdentified: false,
            enrichmentAttempted: rom.enrichmentAttempted,
            enrichmentFailed: rom.enrichmentFailed,
            innerROMPath: rom.innerROMPath,
            boxArtRequestedRegion: rom.boxArtRequestedRegion,
            boxArtRegionTag: rom.boxArtRegionTag,
            boxArtFetchedAt: rom.boxArtFetchedAt,
            hasTitleScreen: rom.hasTitleScreen,
            switchTitleID: rom.switchTitleID,
            switchBaseTitleID: rom.switchBaseTitleID,
            switchContentType: rom.switchContentType,
            switchVersion: rom.switchVersion,
            switchEnabled: rom.switchEnabled,
            isNewSeen: rom.isNewSeen
        )
    }

    // Update an existing ROMEntry with data from a ROM struct.
    private func updateROMEntry(_ entry: ROMEntry, from rom: ROM) {
        if entry.name != rom.name { entry.name = rom.name }
        if entry.path != rom.path.path { entry.path = rom.path.path }
        if entry.systemID != rom.systemID { entry.systemID = rom.systemID }
        if entry.originalSystemID == nil { entry.originalSystemID = rom.originalSystemID }
        if entry.isFavorite != rom.isFavorite { entry.isFavorite = rom.isFavorite }
        if entry.lastPlayed != rom.lastPlayed { entry.lastPlayed = rom.lastPlayed }
        if entry.dateAdded != rom.dateAdded { entry.dateAdded = rom.dateAdded }
        if entry.totalPlaytimeSeconds != rom.totalPlaytimeSeconds { entry.totalPlaytimeSeconds = rom.totalPlaytimeSeconds }
        if entry.timesPlayed != rom.timesPlayed { entry.timesPlayed = rom.timesPlayed }
        if entry.selectedCoreID != rom.selectedCoreID { entry.selectedCoreID = rom.selectedCoreID }
        if entry.customName != rom.customName { entry.customName = rom.customName }
        if entry.useCustomCore != rom.useCustomCore { entry.useCustomCore = rom.useCustomCore }
        if entry.isBios != rom.isBios { entry.isBios = rom.isBios }
        if entry.isHidden != rom.isHidden { entry.isHidden = rom.isHidden }
        if entry.mameRomType != rom.mameRomType { entry.mameRomType = rom.mameRomType }
        if entry.category != rom.category { entry.category = rom.category }
        if entry.crc32 != rom.crc32 { entry.crc32 = rom.crc32 }
        if entry.md5 != rom.md5 { entry.md5 = rom.md5 }
        // Promote the stored key from stem fallback to hash once known.
        // Never clear an existing key back to nil.
        let stable = rom.stableIdentityKey
        if entry.stableKey != stable { entry.stableKey = stable }
        if entry.thumbnailLookupSystemID != rom.thumbnailLookupSystemID { entry.thumbnailLookupSystemID = rom.thumbnailLookupSystemID }
        if entry.raGameId != rom.raGameId { entry.raGameId = rom.raGameId }
        if entry.raMatchStatus != rom.raMatchStatus { entry.raMatchStatus = rom.raMatchStatus }
        if entry.enrichmentAttempted != rom.enrichmentAttempted { entry.enrichmentAttempted = rom.enrichmentAttempted }
        if entry.enrichmentFailed != rom.enrichmentFailed { entry.enrichmentFailed = rom.enrichmentFailed }
        if entry.innerROMPath != rom.innerROMPath { entry.innerROMPath = rom.innerROMPath }
        if entry.boxArtRequestedRegion != rom.boxArtRequestedRegion { entry.boxArtRequestedRegion = rom.boxArtRequestedRegion }
        if entry.boxArtRegionTag != rom.boxArtRegionTag { entry.boxArtRegionTag = rom.boxArtRegionTag }
        if entry.boxArtFetchedAt != rom.boxArtFetchedAt { entry.boxArtFetchedAt = rom.boxArtFetchedAt }
        if entry.hasTitleScreen != rom.hasTitleScreen { entry.hasTitleScreen = rom.hasTitleScreen }
        if entry.isNewSeen != rom.isNewSeen { entry.isNewSeen = rom.isNewSeen }
        if entry.switchTitleID != rom.switchTitleID { entry.switchTitleID = rom.switchTitleID }
        if entry.switchBaseTitleID != rom.switchBaseTitleID { entry.switchBaseTitleID = rom.switchBaseTitleID }
        if entry.switchContentType != rom.switchContentType { entry.switchContentType = rom.switchContentType }
        if entry.switchVersion != rom.switchVersion { entry.switchVersion = rom.switchVersion }
        if (entry.switchEnabled ?? true) != rom.switchEnabled { entry.switchEnabled = rom.switchEnabled }

        // Update JSON fields only if they changed
        let newMetadataJSON: String? = rom.metadata.flatMap {
            return String(data: try! Self.sharedEncoder.encode($0), encoding: .utf8)
        }
        if entry.metadataJSON != newMetadataJSON { entry.metadataJSON = newMetadataJSON }

        let newScreenshotPathsJSON: String? = {
            let paths = rom.screenshotPaths.map { $0.path }
            return String(data: try! Self.sharedEncoder.encode(paths), encoding: .utf8)
        }()
        if entry.screenshotPathsJSON != newScreenshotPathsJSON { entry.screenshotPathsJSON = newScreenshotPathsJSON }

        let newSettingsJSON: String? = {
            return String(data: try! Self.sharedEncoder.encode(rom.settings), encoding: .utf8)
        }()
        if entry.settingsJSON != newSettingsJSON { entry.settingsJSON = newSettingsJSON }
    }
}