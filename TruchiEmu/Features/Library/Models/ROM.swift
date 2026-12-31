import Foundation

struct ROM: Identifiable, Codable, Hashable, Sendable {
    var id: UUID = UUID()
    var name: String
    var path: URL
    var systemID: String?
    var originalSystemID: String?
    var hasBoxArt: Bool = false
    var isFavorite: Bool = false
    var lastPlayed: Date?
    var dateAdded: Date = Date()
    // New-games badge acknowledged: true after the user marks the game as
    // seen (context menu, Mark All as Seen, or launch). Persisted.
    var isNewSeen: Bool = false
    // Total playtime across all sessions (in seconds)
    var totalPlaytimeSeconds: Double = 0
    // Number of times this game has been launched
    var timesPlayed: Int = 0
    var selectedCoreID: String?
    var customName: String?
    var useCustomCore: Bool = false
    var metadata: ROMMetadata?
    
    // MARK: - BIOS & Categorization
    // Whether this ROM is a BIOS file (not a playable game)
    var isBios: Bool = false
    // Whether this ROM should be hidden from the main game list
    var isHidden: Bool = false
    // Category: "game", "bios", "system"
    var category: String = "game"
    // MAME ROM type: "game", "bios", "device", "mechanical" (nil if not a MAME ROM)
    var mameRomType: String?
    // No-Intro / identification CRC32 (hex), persisted in library metadata file.
    var crc32: String?
    var md5: String?
    // Switch content classification (suyu): base game, update, or DLC.
    // Nil for non-Switch systems or unclassified files. Updates and DLC
    // share switchBaseTitleID with their base game for library grouping.
    var switchTitleID: String?
    var switchBaseTitleID: String?
    // Raw value of SwitchContentType ("base", "update", "dlc", "unknown").
    var switchContentType: String?
    var switchVersion: Int?
    // User toggle for Switch updates/DLC in the game detail view.
    var switchEnabled: Bool = true
    // Stable identity across database loss and re-add. The random `id`
    // changes on every re-scan; this key (hash first, filename stem as
    // fallback) does not. Nil for ROMs created before this field existed.
    var stableKey: String? = nil
    // Libretro thumbnail CDN folder (`Nintendo - Game Boy` vs `GBC`) when identification matched a different DB (e.g. GB ROM in merged GB+GBC set).
    var thumbnailLookupSystemID: String?
    // Array of screenshot image paths for the game
    var screenshotPaths: [URL] = []
    var settings: ROMSettings = ROMSettings()
    
    // Derived (Stored)
    var displayName: String = ""
    var fileExtension: String = ""
    var needsAutomaticIdentification: Bool = true
    var needsAutomaticBoxArt: Bool = true
    var boxArtLocalPath: URL = URL(fileURLWithPath: "")
    var infoLocalPath: URL = URL(fileURLWithPath: "")
    var shortNameForMAME: String = ""
    var filenameWithoutExtension: String = ""
    
    // For ROMs inside archives: relative path of the ROM file within the archive (e.g. "game.nes").
    // nil for regular files and archive-aware systems (MAME, ScummVM, etc.) that use the whole archive.
    var innerROMPath: String?

    // Box art region tracking
    // Which region was requested when this boxart was downloaded (e.g., "(Spain)")
    var boxArtRequestedRegion: String?
    // Which region tag was actually resolved in the URL (e.g., "(USA)" if Spain wasn't available)
    var boxArtRegionTag: String?
    // When the boxart was last downloaded/fetched
    var boxArtFetchedAt: Date?

    // Title screen (libretro Named_Titles) — single hero/title image
    var hasTitleScreen: Bool = false
    var titleScreenLocalPath: URL = URL(fileURLWithPath: "")
    // Screenshots (libretro Named_Snaps) — captured gameplay images
    var hasScreenshots: Bool = false

    // RetroAchievements metadata
    var raGameId: Int?
    var raMatchStatus: String?
    var enrichmentAttempted: Bool = false
    var enrichmentFailed: Bool = false

    // Updates all stored derived properties based on current state.
    // - broadResolve: when false, skips the BoxArtService directory-scan
    //   fallback (which must run on the main thread). Direct filename checks
    //   still run. Used by the post-launch background refresh.
    // - resolveFiles: when false, skips all file I/O. Art/title/screenshots
    //   read as absent until a later full pass resolves them. Used by the
    //   launch fast path so the list appears without per-ROM stat calls.
    mutating func refreshDerivedFields(broadResolve: Bool = true, resolveFiles: Bool = true) {
        // 1. filenameWithoutExtension
        let rawName: String
        if let inner = innerROMPath {
            rawName = URL(fileURLWithPath: inner).deletingPathExtension().lastPathComponent
        } else {
            rawName = path.lastPathComponent
                .replacingOccurrences(of: ".zip", with: "")
                .replacingOccurrences(of: ".7z", with: "")
                .replacingOccurrences(of: ".rar", with: "")
                .replacingOccurrences(of: ".rom", with: "")
        }
        self.filenameWithoutExtension = rawName.lowercased()

        // 2. shortNameForMAME
        self.shortNameForMAME = self.filenameWithoutExtension

        // 3. fileExtension
        if let inner = innerROMPath {
            self.fileExtension = URL(fileURLWithPath: inner).pathExtension.lowercased()
        } else {
            self.fileExtension = path.pathExtension.lowercased()
        }

        // 4. displayName
        if let custom = customName {
            self.displayName = GameNameFormatter.stripTags(custom)
        } else {
            let baseName = metadata?.title ?? rawName
            self.displayName = GameNameFormatter.stripTags(baseName)
        }

        // 5. needsAutomaticIdentification
        if customName != nil {
            self.needsAutomaticIdentification = false
        } else {
            let title = metadata?.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.needsAutomaticIdentification = title.isEmpty
        }

        // 6. needsAutomaticBoxArt
        self.needsAutomaticBoxArt = !hasBoxArt

        // 7. boxArtLocalPath
        let boxartDir = path.deletingLastPathComponent().appendingPathComponent("boxart")
        let romNameWithoutExt: String
        if let inner = innerROMPath {
            romNameWithoutExt = URL(fileURLWithPath: inner).deletingPathExtension().lastPathComponent
        } else {
            romNameWithoutExt = path.deletingPathExtension().lastPathComponent
        }
        let baseName = "\(romNameWithoutExt)_boxart"
        let pngPath = boxartDir.appendingPathComponent("\(baseName).png")
        let jpgPath = boxartDir.appendingPathComponent("\(baseName).jpg")
        let jpegPath = boxartDir.appendingPathComponent("\(baseName).jpeg")

        if !resolveFiles {
            // Launch fast path: no stat calls. The background refresh fills
            // these in after the first frame is on screen.
            self.boxArtLocalPath = pngPath
            hasBoxArt = false
            needsAutomaticBoxArt = true
        } else if FileManager.default.fileExists(atPath: pngPath.path) {
            self.boxArtLocalPath = pngPath
        } else if FileManager.default.fileExists(atPath: jpgPath.path) {
            self.boxArtLocalPath = jpgPath
        } else if FileManager.default.fileExists(atPath: jpegPath.path) {
            self.boxArtLocalPath = jpegPath
        } else {
            // The common "{stem}_boxart" file is missing. Fall back to the broad
            // local resolver, which also matches art named after the display
            // name / inner-ROM name / sanitized variants. Only scans the /boxart
            // directory as a fallback, so the typical case stays a cheap stat.
            if broadResolve, let resolved = BoxArtService.resolveLocalBoxArt(for: self) {
                self.boxArtLocalPath = resolved
            } else {
                self.boxArtLocalPath = pngPath
            }
        }

        // hasBoxArt is derived from whether a real art file actually exists at
        // the resolved path. This guarantees the grid card (which trusts
        // hasBoxArt) and the detail view (which re-resolves) never disagree —
        // a ROM whose art is named after its display name instead of its file
        // stem keeps hasBoxArt=true once the broad resolver finds it.
        if resolveFiles, FileManager.default.fileExists(atPath: self.boxArtLocalPath.path) {
            hasBoxArt = true
            needsAutomaticBoxArt = false
        } else if resolveFiles {
            hasBoxArt = false
            needsAutomaticBoxArt = true
        }

        // 7b. titleScreenLocalPath (libretro Named_Titles)
        let titleBaseName = "\(romNameWithoutExt)_title"
        let titlePng = boxartDir.appendingPathComponent("\(titleBaseName).png")
        let titleJpg = boxartDir.appendingPathComponent("\(titleBaseName).jpg")
        let titleJpeg = boxartDir.appendingPathComponent("\(titleBaseName).jpeg")
        if !resolveFiles {
            self.titleScreenLocalPath = URL(fileURLWithPath: "")
            self.hasTitleScreen = false
        } else if FileManager.default.fileExists(atPath: titlePng.path) {
            self.titleScreenLocalPath = titlePng
            self.hasTitleScreen = true
        } else if FileManager.default.fileExists(atPath: titleJpg.path) {
            self.titleScreenLocalPath = titleJpg
            self.hasTitleScreen = true
        } else if FileManager.default.fileExists(atPath: titleJpeg.path) {
            self.titleScreenLocalPath = titleJpeg
            self.hasTitleScreen = true
        } else {
            self.titleScreenLocalPath = URL(fileURLWithPath: "")
            self.hasTitleScreen = false
        }

        // 7c. screenshot paths (libretro Named_Snaps) — scan the boxart dir for {stem}_snap_*.{ext}
        // These are NOT persisted as derived fields (the array is stored on the model directly
        // after a download), so we only resolve them here when the array is empty as a fallback.
        if resolveFiles, self.screenshotPaths.isEmpty {
            self.screenshotPaths = Self.scanScreenshotPaths(boxartDir: boxartDir, stem: romNameWithoutExt)
        }

        // 8. infoLocalPath
        self.infoLocalPath = path.deletingLastPathComponent().appendingPathComponent("\(name)_info.json")
    }

    // Scans the /boxart directory for libretro Named_Snaps files
    // named `{stem}_snap_0.png`, `{stem}_snap_1.png`, etc.
    private static func scanScreenshotPaths(boxartDir: URL, stem: String) -> [URL] {
        let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "bmp"]
        let prefix = "\(stem)_snap_"
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: boxartDir,
            includingPropertiesForKeys: nil,
            options: [.skipsSubdirectoryDescendants]
        ) else { return [] }

        return contents
            .filter { url in
                let name = url.deletingPathExtension().lastPathComponent
                guard name.hasPrefix(prefix) else { return false }
                let versionSuffix = String(name.dropFirst(prefix.count))
                return Int(versionSuffix) != nil && imageExtensions.contains(url.pathExtension.lowercased())
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // Unique key for tracking running games. Includes innerROMPath when present
    // so that multiple ROMs from the same archive are tracked separately.
    var runningKey: String {
        if let inner = innerROMPath {
            return "\(path.path)!\(inner)"
        }
        return path.path
    }

    // MARK: - Stable Identity (survives database loss)

    // Effective filename stem even when refreshDerivedFields() never ran.
    var effectiveFilenameStem: String {
        if !filenameWithoutExtension.isEmpty { return filenameWithoutExtension }
        if let inner = innerROMPath, !inner.isEmpty {
            return URL(fileURLWithPath: inner)
                .deletingPathExtension().lastPathComponent.lowercased()
        }
        return path.deletingPathExtension().lastPathComponent.lowercased()
    }

    // File-safe token for save-state filenames. Hash first, stem fallback.
    var stableFileToken: String {
        StableGameIdentity.fileToken(
            systemID: systemID,
            crc32: crc32,
            md5: md5,
            filenameWithoutExtension: effectiveFilenameStem,
            innerROMPath: innerROMPath
        )
    }

    // Stem-only token. Used as read fallback before the hash job finishes.
    var stableStemToken: String {
        StableGameIdentity.stemToken(
            filenameWithoutExtension: effectiveFilenameStem,
            innerROMPath: innerROMPath
        )
    }

    // Full key for database-external stores (backup file, categories).
    var stableIdentityKey: String {
        stableKey ?? StableGameIdentity.stableKey(
            systemID: systemID,
            crc32: crc32,
            md5: md5,
            filenameWithoutExtension: effectiveFilenameStem,
            innerROMPath: innerROMPath
        )
    }

    // Legacy save-state key ("<displayName>__<uuid8>"). Read fallback only.
    var legacyStateKey: String {
        StableGameIdentity.legacyKey(displayName: displayName, id: id)
    }

    // MARK: - Switch Content Grouping

    // True for Switch update or DLC files. The library grid hides these;
    // the base game's detail view lists them instead.
    var isSwitchAddOn: Bool {
        systemID == "switch" && (switchContentType == "update" || switchContentType == "dlc")
    }

    // Group key for Switch add-ons: base TitleID when known, else the
    // file stem so unclassified files never merge by accident.
    var switchGroupKey: String? {
        guard systemID == "switch" else { return nil }
        if let base = switchBaseTitleID, !base.isEmpty { return base }
        return nil
    }

    // Grid visibility given the full library. Grouped updates/DLC stay
    // out of the grid; orphans (no base found) stay visible so the user
    // can still manage them. Hot paths should precompute
    // SwitchContentIdentifier.addOnGroups once instead of calling this.
    func isGridVisible(in roms: [ROM]) -> Bool {
        if isHidden { return false }
        guard isSwitchAddOn else { return true }
        return groupingBase(in: roms) == nil
    }

    // Finds the base game this Switch add-on belongs to, if present.
    // Correct but O(N); hot paths should use addOnGroups batching.
    func groupingBase(in roms: [ROM]) -> ROM? {
        guard isSwitchAddOn else { return nil }
        let groups = SwitchContentIdentifier.addOnGroups(in: roms)
        guard let match = groups[id] else { return nil }
        return roms.first(where: { $0.id == match })
    }

    // Save-state read candidates. Writes use `primary`. Reads try `primary`
    // first, then `fallbacks` (stem token before the hash job finishes, plus
    // the legacy key from before stable identity).
    var stateKeyCandidates: (primary: String, fallbacks: [String]) {
        let primary = stableFileToken
        var fallbacks: [String] = []
        if stableStemToken != primary { fallbacks.append(stableStemToken) }
        let legacy = legacyStateKey
        if legacy != primary { fallbacks.append(legacy) }
        return (primary, fallbacks)
    }

    // Snapshot for the save-state reconciler (orphan repair after re-add).
    var stableRomRef: StableRomRef {
        StableRomRef(
            systemID: systemID ?? "default",
            displayName: displayName,
            primaryToken: stableFileToken,
            stemToken: stableStemToken,
            legacyToken: legacyStateKey,
            folderName: path.deletingLastPathComponent().lastPathComponent.lowercased(),
            fileStem: effectiveFilenameStem,
            pathComponents: path.pathComponents.map { $0.lowercased() },
            fileExtension: path.pathExtension.lowercased()
        )
    }

    var boxArtIsExactRegion: Bool {
        guard let requested = boxArtRequestedRegion, let resolved = boxArtRegionTag else { return true }
        return requested == resolved
    }
}

struct ROMSettings: Codable, Hashable {
    var crtEnabled: Bool = true
    var scanlinesEnabled: Bool = true
    var scanlineIntensity: Float = 0.35
    var barrelEnabled: Bool = true
    var barrelAmount: Float = 0.12
    var phosphorEnabled: Bool = true
    var scanlineSmooth: Bool = false
    var colorBoost: Float = 1.0
    
    // Legacy bezel style (deprecated - use bezelFileName instead)
    var bezelStyle: String = "none"
    
    // New shader preset system
    var shaderPresetID: String = ""
    
    // Shader uniform overrides (persisted per-ROM)
    var shaderUniformOverrides: [String: Float] = [:]
    
    // Bezel: filename of the selected bezel, empty = auto-detect, "none" = disabled
    var bezelFileName: String = ""

    var cheatsEnabled: Bool? = nil
    var hardcoreMode: Bool? = nil
    var analogMouseEnabled: Bool? = nil
    var dosJoystickPreset: DOSJoystickPreset? = nil

    mutating func resetShaderSettings() {
        crtEnabled = true
        scanlinesEnabled = true
        scanlineIntensity = 0.35
        barrelEnabled = true
        barrelAmount = 0.12
        phosphorEnabled = true
        scanlineSmooth = false
        colorBoost = 1.0
        shaderPresetID = ""
        shaderUniformOverrides = [:]
    }
}

struct ROMMetadata: Codable, Hashable {
    var genre: String?
    var publisher: String?
    var developer: String?
    var description: String?
    var title: String?
    var releaseDate: String?
    var players: Int = 1
    var year: String?
    var crc32: String?

    // User-set player count override — nil means no override (use library data or default).
    // If set, libretro library data will overwrite it (non-nil library data takes precedence).
    var userPlayerOverride: Int?

    // True when the user selected this game by hand. Automatic identification
    // must not replace the choice while the flag is set. Optional so metadata
    // written by older builds still decodes.
    var manualMatch: Bool?

    // ESRB & other ratings
    var esrbRating: String?
    var cooperative: Bool = false

    // Community rating. The value is on a 0...10 scale. The source of the
    // value is in `metadataSources`.
    var rating: Double?

    // Franchise or series name. A source gives this value. It is empty when no
    // source knows the series.
    var series: String?

    // Finer genre words under the main genre. The value uses "; " as the
    // separator. Examples: "Snowboarding", "Extreme Sports".
    var subgenres: String?

    // Game themes, modes, and sports. The value uses "; " as the separator.
    // Examples: "Snowboarding", "Single Player", "2D Platforming".
    var tags: String?

    // The ID of the game in IGDB. The value lets the app match the games
    // that IGDB says are similar.
    var igdbGameID: Int?

    // IDs of related games from the sources that publish them. The key is the
    // ID of the source. The value is the list of game IDs of that source.
    // Example: ["igdb": [1234, 5678], "retroAchievements": [42]].
    var similarGameIDs: [String: [Int]]?

    // The source of each metadata value. The key is the field name. The value
    // is the ID of the source that wrote the value. Example:
    // ["genre": "screenScraper", "year": "retroAchievements"].
    var metadataSources: [String: String]?
    
    // MAME 2003+ video/display metadata
    // Screen orientation: "vertical" or "horizontal"
    var orientation: String?
    // Aspect ratio X component (e.g 3 for 3:4 vertical, 4 for 4:3 horizontal)
    var aspectX: Int?
    // Aspect ratio Y component
    var aspectY: Int?
    // Native screen width in pixels
    var screenWidth: Int?
    // Native screen height in pixels
    var screenHeight: Int?
    // Refresh rate in Hz
    var refreshRate: Double?
    // Screen type: "raster" or "vector"
    var screenType: String?
    // CPU name
    var cpuName: String?
    // CPU clock speed in Hz
    var cpuClock: Double?
    // Audio chip names
    var audioChips: [String]?

    // HowLongToBeat (how long to beat) completion-time estimates, in hours.
    var hltbGameID: Int?
    var hltbMatchedTitle: String?
    var hltbMainStoryHours: Double?
    var hltbMainPlusExtrasHours: Double?
    var hltbCompletionistHours: Double?
    var hltbAllStylesHours: Double?
    // When the most recent HowLongToBeat search returned no results. Used to throttle
    // re-searches for games HLTB doesn't have (15-day freshness).
    var hltbLastNotFoundAt: Date?
    var openCriticScore: Int?
    var openCriticTier: String?
    var openCriticPercentRecommended: Int?
    var openCriticReviewCount: Int?
    var openCriticID: Int?
    // Set true once a fetch has been attempted for this ROM, so we never
    // auto-refetch (and burn API quota) on every detail-view open.
    var openCriticFetchAttempted: Bool = false
}


// MARK: - ROM Category Enum

extension ROM {
    enum Category: String, Codable, Hashable {
        case game = "game"
        case bios = "bios"
        case system = "system"
        case homebrew = "homebrew"
        case demo = "demo"
        case prototype = "prototype"
        case translation = "translation"
        case hack = "hack"
        case unlicensed = "unlicensed"
        case pirate = "pirate"
        case afterMarket = "aftermarket"
        case betaPrototype = "beta"
        case testProgram = "test_program"
        case debugMode = "debug"
        case sample = "sample"
        
        var isPlayable: Bool {
            switch self {
            case .game, .homebrew, .hack, .translation, .unlicensed, .demo, .afterMarket:
                return true
            default:
                return false
            }
        }
    }
}