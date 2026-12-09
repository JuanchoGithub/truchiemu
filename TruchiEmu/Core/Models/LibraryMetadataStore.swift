import Foundation
import SwiftData

// Single-file library metadata (migrated to SwiftData ROMMetadataEntry).
struct ROMLibraryMetadataFile: Codable {
    var version: Int = 1
    // Key: standardized filesystem path to the ROM file.
    var entries: [String: ROMMetadataRecord] = [:]
}

// Persisted fields for one ROM; extends beyond `ROMMetadata` with hashes and asset paths.
struct ROMMetadataRecord: Codable, Hashable, Sendable {
    var crc32: String?
    var title: String?
    var year: String?
    var developer: String?
    var publisher: String?
    var genre: String?
    var players: Int?
    var description: String?
    var rating: Double?
    var cooperative: Bool?
    var esrbRating: String?
    // Release date in ISO format (YYYY-MM-DD) when a source knows the day.
    var releaseDate: String?
    // Franchise or series name.
    var series: String?
    // Finer genre words under the main genre. The separator is "; ".
    var subgenres: String?
    // Game themes, modes, and sports. The separator is "; ".
    var tags: String?
    // The ID of the game in IGDB.
    var igdbGameID: Int?
    // IDs of related games. The key is the source.
    var similarGameIDs: [String: [Int]]?
    // The source of each metadata value.
    var metadataSources: [String: String]?
    // Matches `ROM.thumbnailLookupSystemID` for Libretro CDN.
    var thumbnailLookupSystemID: String?
    // Whether this ROM has box art.
    var hasBoxArt: Bool
    // Reserved: title screen / Libretro Named_Titles.
    var titleScreenPath: String?
    // Array of screenshot image paths for the game
    var screenshotPaths: [String] = []
    // Custom core ID selected by the user for this ROM.
    var customCoreID: String?
    // Manually set display name for the ROM.
    var customName: String?
    // User-set player count override — nil means no override.
    var userPlayerOverride: Int?

    // HowLongToBeat (how long to beat) completion-time estimates, in hours.
    var hltbGameID: Int?
    var hltbMatchedTitle: String?
    var hltbMainStoryHours: Double?
    var hltbMainPlusExtrasHours: Double?
    var hltbCompletionistHours: Double?
    var hltbAllStylesHours: Double?
    // When the most recent HowLongToBeat search returned no results.
    var hltbLastNotFoundAt: Date?

    init() {
        hasBoxArt = false
    }

    init(from rom: ROM) {
        crc32 = rom.crc32
        title = rom.metadata?.title
        year = rom.metadata?.year
        developer = rom.metadata?.developer
        publisher = rom.metadata?.publisher
        genre = rom.metadata?.genre
        players = rom.metadata?.players
        description = rom.metadata?.description
        rating = rom.metadata?.rating
        cooperative = rom.metadata?.cooperative
        esrbRating = rom.metadata?.esrbRating
        releaseDate = rom.metadata?.releaseDate
        series = rom.metadata?.series
        subgenres = rom.metadata?.subgenres
        tags = rom.metadata?.tags
        igdbGameID = rom.metadata?.igdbGameID
        similarGameIDs = rom.metadata?.similarGameIDs
        metadataSources = rom.metadata?.metadataSources
        thumbnailLookupSystemID = rom.thumbnailLookupSystemID
        hasBoxArt = rom.hasBoxArt
        titleScreenPath = nil
        screenshotPaths = rom.screenshotPaths.map { $0.path }
        customName = rom.customName
        userPlayerOverride = rom.metadata?.userPlayerOverride
        hltbGameID = rom.metadata?.hltbGameID
        hltbMatchedTitle = rom.metadata?.hltbMatchedTitle
        hltbMainStoryHours = rom.metadata?.hltbMainStoryHours
        hltbMainPlusExtrasHours = rom.metadata?.hltbMainPlusExtrasHours
        hltbCompletionistHours = rom.metadata?.hltbCompletionistHours
        hltbAllStylesHours = rom.metadata?.hltbAllStylesHours
        hltbLastNotFoundAt = rom.metadata?.hltbLastNotFoundAt
    }

    // verifyFiles: when false, skips per-path existence checks (launch fast
    // path). The background refresh re-verifies after the first frame.
    func applying(to rom: ROM, verifyFiles: Bool = true) -> ROM {
        var r = rom
        r.crc32 = crc32 ?? r.crc32
        var meta = r.metadata ?? ROMMetadata()
        if let title { meta.title = title }
        if let year { meta.year = year }
        if let developer { meta.developer = developer }
        if let publisher { meta.publisher = publisher }
        if let genre { meta.genre = genre }
        if let players { meta.players = players }
        if let description { meta.description = description }
        if let rating { meta.rating = rating }
        if let cooperative { meta.cooperative = cooperative }
        if let esrbRating { meta.esrbRating = esrbRating }
        if let releaseDate { meta.releaseDate = releaseDate }
        if let series { meta.series = series }
        if let subgenres { meta.subgenres = subgenres }
        if let tags { meta.tags = tags }
        if let igdbGameID { meta.igdbGameID = igdbGameID }
        if let similarGameIDs { meta.similarGameIDs = similarGameIDs }
        if let metadataSources { meta.metadataSources = metadataSources }
        if let userPlayerOverride { meta.userPlayerOverride = userPlayerOverride }
        if let hltbGameID { meta.hltbGameID = hltbGameID }
        if let hltbMatchedTitle { meta.hltbMatchedTitle = hltbMatchedTitle }
        if let hltbMainStoryHours { meta.hltbMainStoryHours = hltbMainStoryHours }
        if let hltbMainPlusExtrasHours { meta.hltbMainPlusExtrasHours = hltbMainPlusExtrasHours }
        if let hltbCompletionistHours { meta.hltbCompletionistHours = hltbCompletionistHours }
        if let hltbAllStylesHours { meta.hltbAllStylesHours = hltbAllStylesHours }
        if let hltbLastNotFoundAt { meta.hltbLastNotFoundAt = hltbLastNotFoundAt }
        r.metadata = meta
        if let t = thumbnailLookupSystemID { r.thumbnailLookupSystemID = t }
        r.hasBoxArt = hasBoxArt
        if !screenshotPaths.isEmpty {
            if verifyFiles {
                r.screenshotPaths = screenshotPaths.compactMap {
                    let url = URL(fileURLWithPath: $0)
                    return FileManager.default.fileExists(atPath: url.path) ? url : nil
                }
            } else {
                r.screenshotPaths = screenshotPaths.map { URL(fileURLWithPath: $0) }
            }
        }
        return r
    }
}

// MARK: - SwiftData helpers

extension ROMMetadataEntry {
    static func from(pathKey: String, record: ROMMetadataRecord) -> ROMMetadataEntry {
        let entry = ROMMetadataEntry(
            pathKey: pathKey,
            crc32: record.crc32,
            title: record.title,
            year: record.year,
            developer: record.developer,
            publisher: record.publisher,
            genre: record.genre,
            players: record.players,
            gameDescription: record.description,
            rating: record.rating,
            cooperative: record.cooperative,
            esrbRating: record.esrbRating,
            thumbnailSystemID: record.thumbnailLookupSystemID,
            hasBoxArt: record.hasBoxArt,
            titleScreenPath: record.titleScreenPath,
            customCoreID: record.customCoreID,
            customName: record.customName,
            hltbGameID: record.hltbGameID,
            hltbMatchedTitle: record.hltbMatchedTitle,
            hltbMainStoryHours: record.hltbMainStoryHours,
            hltbMainPlusExtrasHours: record.hltbMainPlusExtrasHours,
            hltbCompletionistHours: record.hltbCompletionistHours,
            hltbAllStylesHours: record.hltbAllStylesHours,
            hltbLastNotFoundAt: record.hltbLastNotFoundAt,
            releaseDate: record.releaseDate,
            series: record.series,
            subgenres: record.subgenres,
            tags: record.tags,
            igdbGameID: record.igdbGameID
        )
        
        if let ids = record.similarGameIDs,
           let data = try? JSONEncoder().encode(ids),
           let str = String(data: data, encoding: .utf8) {
            entry.similarGameIDsJSON = str
        }
        if let sources = record.metadataSources,
           let data = try? JSONEncoder().encode(sources),
           let str = String(data: data, encoding: .utf8) {
            entry.metadataSourcesJSON = str
        }
        
        if !record.screenshotPaths.isEmpty,
           let data = try? JSONEncoder().encode(record.screenshotPaths),
           let str = String(data: data, encoding: .utf8) {
            entry.screenshotPathsJSON = str
        }
        
        return entry
    }

    func toRecord() -> ROMMetadataRecord {
        var record = ROMMetadataRecord()
        record.crc32 = crc32
        record.title = title
        record.year = year
        record.developer = developer
        record.publisher = publisher
        record.genre = genre
        record.players = players
        record.description = gameDescription
        record.rating = rating
        record.cooperative = cooperative
        record.esrbRating = esrbRating
        record.thumbnailLookupSystemID = thumbnailSystemID
        record.hasBoxArt = hasBoxArt
        record.titleScreenPath = titleScreenPath
        record.customCoreID = customCoreID
        record.customName = customName
        record.hltbGameID = hltbGameID
        record.hltbMatchedTitle = hltbMatchedTitle
        record.hltbMainStoryHours = hltbMainStoryHours
        record.hltbMainPlusExtrasHours = hltbMainPlusExtrasHours
        record.hltbCompletionistHours = hltbCompletionistHours
        record.hltbAllStylesHours = hltbAllStylesHours
        record.hltbLastNotFoundAt = hltbLastNotFoundAt
        record.releaseDate = releaseDate
        record.series = series
        record.subgenres = subgenres
        record.tags = tags
        record.igdbGameID = igdbGameID
        if let json = similarGameIDsJSON,
           let data = json.data(using: .utf8),
           let ids = try? JSONDecoder().decode([String: [Int]].self, from: data) {
            record.similarGameIDs = ids
        }
        if let json = metadataSourcesJSON,
           let data = json.data(using: .utf8),
           let sources = try? JSONDecoder().decode([String: String].self, from: data) {
            record.metadataSources = sources
        }
        if let json = screenshotPathsJSON,
           let data = json.data(using: .utf8),
           let paths = try? JSONDecoder().decode([String].self, from: data) {
            record.screenshotPaths = paths
        }
        return record
    }
}

@MainActor
final class LibraryMetadataStore: ObservableObject {
    static let shared = LibraryMetadataStore()

    // MARK: - In-memory cache

    private var entries: [String: ROMMetadataRecord] = [:]
    private let context: ModelContext

    // Track which entries have been modified in memory but not yet flushed to SwiftData.
    private var dirtyKeys: Set<String> = []

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
    private let decoder = JSONDecoder()

    // MARK: - Legacy JSON migration

    private var legacyFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("TruchiEmu/library_metadata.json", isDirectory: false)
    }

    private init() {
        self.context = SwiftDataContainer.shared.mainContext
        migrateLegacyJSONToSwiftData()
        loadChildrenFromSwiftData()
    }

    private func migrateLegacyJSONToSwiftData() {
        guard FileManager.default.fileExists(atPath: legacyFileURL.path) else { return }
        // Check if we already migrated
        let descriptor = FetchDescriptor<ROMMetadataEntry>()
        let existingCount = (try? context.fetchCount(descriptor)) ?? 0
        guard existingCount == 0 else {
            LoggerService.info(category: "MetadataStore", "SwiftData already has metadata entries, skipping JSON migration")
            let migratedURL = legacyFileURL.appendingPathExtension("migrated")
            try? FileManager.default.moveItem(at: legacyFileURL, to: migratedURL)
            return
        }

        LoggerService.info(category: "MetadataStore", "Migrating library_metadata.json to SwiftData")
        do {
            let rawData = try Data(contentsOf: legacyFileURL)
            let file = try decoder.decode(ROMLibraryMetadataFile.self, from: rawData)

            if !file.entries.isEmpty {
                for (key, record) in file.entries {
                    let entry = ROMMetadataEntry.from(pathKey: key, record: record)
                    context.insert(entry)
                }
                try context.save()
                LoggerService.info(category: "MetadataStore", "Migrated \(file.entries.count) metadata entries to SwiftData")
            }

            let migratedURL = legacyFileURL.appendingPathExtension("migrated")
            try FileManager.default.moveItem(at: legacyFileURL, to: migratedURL)
        } catch {
            LoggerService.warning(category: "MetadataStore", "JSON migration failed: \(error.localizedDescription)")
        }
    }

    private func loadChildrenFromSwiftData() {
        let descriptor = FetchDescriptor<ROMMetadataEntry>()
        do {
            let loaded = try context.fetch(descriptor)
            for entry in loaded {
                entries[entry.pathKey] = entry.toRecord()
            }
            LoggerService.info(category: "MetadataStore", "Loaded \(loaded.count) metadata entries from SwiftData")
        } catch {
            LoggerService.error(category: "MetadataStore", "Failed to load metadata: \(error.localizedDescription)")
        }
    }

    static nonisolated func pathKey(for rom: ROM) -> String {
        if let inner = rom.innerROMPath {
            return "\(rom.path.standardizedFileURL.path)!\(inner)"
        }
        return rom.path.standardizedFileURL.path
    }

    // Flush entire cache to SwiftData (used on init after sidecar migration).
    private func flushAllToSwiftData() {
        do {
            let descriptor = FetchDescriptor<ROMMetadataEntry>()
            let existing = try context.fetch(descriptor)
            let existingMap = Dictionary(uniqueKeysWithValues: existing.map { ($0.pathKey, $0) })

            for (key, record) in entries {
                if let model = existingMap[key] {
                    updateEntryFromRecord(model, record)
                } else {
                    let entry = ROMMetadataEntry.from(pathKey: key, record: record)
                    context.insert(entry)
                }
            }
            try context.save()
        } catch {
            LoggerService.error(category: "MetadataStore", "Failed to flush metadata: \(error.localizedDescription)")
        }
    }

    private func updateEntryFromRecord(_ entry: ROMMetadataEntry, _ record: ROMMetadataRecord) {
        entry.crc32 = record.crc32
        entry.title = record.title
        entry.year = record.year
        entry.developer = record.developer
        entry.publisher = record.publisher
        entry.genre = record.genre
        entry.players = record.players
        entry.gameDescription = record.description
        entry.rating = record.rating
        entry.cooperative = record.cooperative
        entry.esrbRating = record.esrbRating
        entry.releaseDate = record.releaseDate
        entry.series = record.series
        entry.subgenres = record.subgenres
        entry.tags = record.tags
        entry.igdbGameID = record.igdbGameID
        if let ids = record.similarGameIDs,
           let data = try? JSONEncoder().encode(ids),
           let str = String(data: data, encoding: .utf8) {
            entry.similarGameIDsJSON = str
        }
        if let sources = record.metadataSources,
           let data = try? JSONEncoder().encode(sources),
           let str = String(data: data, encoding: .utf8) {
            entry.metadataSourcesJSON = str
        }
        entry.thumbnailSystemID = record.thumbnailLookupSystemID
        entry.hasBoxArt = record.hasBoxArt
        entry.titleScreenPath = record.titleScreenPath
        entry.customCoreID = record.customCoreID
        entry.hltbGameID = record.hltbGameID
        entry.hltbMatchedTitle = record.hltbMatchedTitle
        entry.hltbMainStoryHours = record.hltbMainStoryHours
        entry.hltbMainPlusExtrasHours = record.hltbMainPlusExtrasHours
        entry.hltbCompletionistHours = record.hltbCompletionistHours
        entry.hltbAllStylesHours = record.hltbAllStylesHours
        entry.hltbLastNotFoundAt = record.hltbLastNotFoundAt
        if !record.screenshotPaths.isEmpty,
           let data = try? JSONEncoder().encode(record.screenshotPaths),
           let str = String(data: data, encoding: .utf8) {
            entry.screenshotPathsJSON = str
        }
    }

    func mergedROM(_ rom: ROM) -> ROM {
        guard let rec = entries[Self.pathKey(for: rom)] else {
            var refreshed = rom
            refreshed.refreshDerivedFields()
            return refreshed
        }
        var merged = rec.applying(to: rom)
        
        // Ensure that if a custom name exists on the original ROM, it is preserved during merging.
        if let customName = rom.customName {
            merged.customName = customName
        }
        
        merged.refreshDerivedFields()
        return merged
    }

    /// Snapshot of metadata records for off-main launch merge.
    func recordsSnapshot() -> [String: ROMMetadataRecord] {
        entries
    }

    /// Pure per-ROM merge with no file I/O and no actor state. Safe to run
    /// on a background thread over a records snapshot.
    static nonisolated func lightweightMerge(rom: ROM, record: ROMMetadataRecord?) -> ROM {
        var merged: ROM
        if let rec = record {
            merged = rec.applying(to: rom, verifyFiles: false)
            if let customName = rom.customName {
                merged.customName = customName
            }
        } else {
            merged = rom
        }
        merged.refreshDerivedFields(broadResolve: false, resolveFiles: false)
        return merged
    }

    func persist(rom: ROM) {
        let key = Self.pathKey(for: rom)
        var rec = ROMMetadataRecord(from: rom)

        // Preserve fields that aren't in ROM but in the record
        if let existing = entries[key] {
            if rec.titleScreenPath == nil { rec.titleScreenPath = existing.titleScreenPath }
            if rec.screenshotPaths.isEmpty && !existing.screenshotPaths.isEmpty {
                rec.screenshotPaths = existing.screenshotPaths
            }
        }

        entries[key] = rec
        dirtyKeys.insert(key)
        objectWillChange.send()
    }

    /// Batch variant of `persist(rom:)` for use after a library scan where
    /// thousands of ROMs may be persisted in tight succession. Writes all
    /// entries to the in-memory dictionary and marks them dirty in one pass,
    /// then fires a SINGLE `objectWillChange.send()` for the whole batch.
    /// Calling persist(rom:) per-ROM instead fires N times during a scan
    /// (N=1601 → 1601 SwiftUI invalidation storms on the main actor).
    func persistBatch(_ roms: [ROM]) {
        guard !roms.isEmpty else { return }
        for rom in roms {
            let key = Self.pathKey(for: rom)
            var rec = ROMMetadataRecord(from: rom)
            if let existing = entries[key] {
                if rec.titleScreenPath == nil { rec.titleScreenPath = existing.titleScreenPath }
                if rec.screenshotPaths.isEmpty && !existing.screenshotPaths.isEmpty {
                    rec.screenshotPaths = existing.screenshotPaths
                }
            }
            entries[key] = rec
            dirtyKeys.insert(key)
        }
        objectWillChange.send()
    }

    // Flush only dirty entries to SwiftData. More efficient than flushAllToSwiftData()
    // when only a subset of ROMs have been modified.
    func flushDirtyToSwiftData() {
        guard !dirtyKeys.isEmpty else { return }
        let keysToFlush = dirtyKeys
        dirtyKeys.removeAll()

        do {
            let descriptor = FetchDescriptor<ROMMetadataEntry>()
            let existing = try context.fetch(descriptor)
            let existingMap = Dictionary(uniqueKeysWithValues: existing.map { ($0.pathKey, $0) })

            for key in keysToFlush {
                guard let record = entries[key] else { continue }
                if let model = existingMap[key] {
                    updateEntryFromRecord(model, record)
                } else {
                    let entry = ROMMetadataEntry.from(pathKey: key, record: record)
                    context.insert(entry)
                }
            }
            try context.save()
        } catch {
            LoggerService.error(category: "MetadataStore", "Failed to flush dirty metadata: \(error.localizedDescription)")
        }
    }

    // Batch flush all in-memory entries to SwiftData.
    // Call this after a batch operation (e.g., scan, import) instead of per-ROM persist().
    func flushToSwiftData() {
        guard !entries.isEmpty else { return }
        flushAllToSwiftData()
    }

    private func upsertMetadataEntry(key: String, record: ROMMetadataRecord) {
        let descriptor = FetchDescriptor<ROMMetadataEntry>(
            predicate: #Predicate { $0.pathKey == key }
        )
        do {
            let results = try context.fetch(descriptor)
            if let existing = results.first {
                updateEntryFromRecord(existing, record)
            } else {
                let entry = ROMMetadataEntry.from(pathKey: key, record: record)
                context.insert(entry)
            }
            try context.save()
        } catch {
            LoggerService.error(category: "MetadataStore", "Failed to persist metadata: \(error.localizedDescription)")
        }
    }

    private func importLegacySidecarJSON(roms: [ROM]) {
        var any = false
        for rom in roms {
            let key = Self.pathKey(for: rom)
            guard entries[key] == nil else { continue }
            guard let jsonData = try? Data(contentsOf: rom.infoLocalPath),
                  let meta = try? decoder.decode(ROMMetadata.self, from: jsonData) else { continue }
            var r = rom
            r.metadata = meta
            entries[key] = ROMMetadataRecord(from: r)
            upsertMetadataEntry(key: key, record: ROMMetadataRecord(from: r))
            any = true
        }
        if any { objectWillChange.send() }
    }

    // Imports legacy `<name>_info.json` when the central file has no entries yet.
    func migrateLegacySidecarsIfStoreEmpty(roms: [ROM]) {
        guard entries.isEmpty else { return }
        importLegacySidecarJSON(roms: roms)
    }

    // MARK: - Custom Core Management

    func customCore(for rom: ROM) -> String? {
        entries[Self.pathKey(for: rom)]?.customCoreID
    }

    func setCustomCore(_ coreID: String, for rom: ROM) {
        let key = Self.pathKey(for: rom)
        if entries[key] == nil {
            entries[key] = ROMMetadataRecord(from: rom)
        }
        entries[key]?.customCoreID = coreID
        upsertMetadataEntry(key: key, record: entries[key]!)
        objectWillChange.send()
    }

    func clearCustomCore(for rom: ROM) {
        let key = Self.pathKey(for: rom)
        entries[key]?.customCoreID = nil
        if let rec = entries[key] {
            upsertMetadataEntry(key: key, record: rec)
        }
        objectWillChange.send()
    }

    // MARK: - Deletion

    func deleteAllMetadata() {
        entries.removeAll()
        let descriptor = FetchDescriptor<ROMMetadataEntry>()
        do {
            let allItems = try context.fetch(descriptor)
            for item in allItems { context.delete(item) }
            try context.save()
            LoggerService.info(category: "MetadataStore", "Deleted all metadata entries.")
        } catch {
            LoggerService.error(category: "MetadataStore", "Failed to delete all metadata: \(error.localizedDescription)")
        }
    }

    func deleteMetadata(for rom: ROM) {
        deleteMetadataEntry(Self.pathKey(for: rom))
    }

    // Delete a metadata entry by its path key.
    func deleteMetadataEntry(_ key: String) {
        deleteMetadataEntries(Set([key]))
    }

    // Delete multiple metadata entries by their path keys in a single batch.
    // This avoids the massive overhead of multiple context.save() calls.
    func deleteMetadataEntries(_ keys: Set<String>) {
        guard !keys.isEmpty else { return }
        
        for key in keys { entries.removeValue(forKey: key) }
        
        do {
            // Predicate with too many items can fail, so if keys.count is large, 
            // fetch all and filter or chunk. Given metadata count is usually reachable,
            // fetching all relevant items is safest and fastest.
            let descriptor = FetchDescriptor<ROMMetadataEntry>()
            let allItems = try context.fetch(descriptor)
            let itemsToDelete = allItems.filter { keys.contains($0.pathKey) }
            
            for item in itemsToDelete {
                context.delete(item)
            }
            
            if !itemsToDelete.isEmpty {
                try context.save()
                LoggerService.info(category: "MetadataStore", "Deleted \(itemsToDelete.count) metadata entries in bulk.")
            }
        } catch {
            LoggerService.error(category: "MetadataStore", "Failed to delete metadata entries: \(error.localizedDescription)")
        }
    }
}
