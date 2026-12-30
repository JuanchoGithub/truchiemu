import Foundation
import AppKit

struct LaunchBoxGame: Codable, Hashable {
    let databaseID: Int
    let name: String
    let platform: String
    let releaseDate: String?
    let releaseYear: String?
    let overview: String?
    let developer: String?
    let publisher: String?
    let genres: String?
    let communityRating: Double?
    let esrb: String?
    let maxPlayers: Int?
    let cooperative: Bool?
    let videoURL: String?
    let wikipediaURL: String?
    let alternateNames: [String]
    let images: [LaunchBoxImageRef]
}

struct LaunchBoxImageRef: Codable, Hashable {
    let fileName: String
    let type: String
    let region: String?
    let crc32: String?
}

private struct GamePartial {
    var databaseID: Int = 0
    var name: String = ""
    var platform: String = ""
    var releaseDate: String?
    var releaseYear: String?
    var overview: String?
    var developer: String?
    var publisher: String?
    var genres: String?
    var communityRating: Double?
    var esrb: String?
    var maxPlayers: Int?
    var cooperative: Bool?
    var videoURL: String?
    var wikipediaURL: String?
}

private struct TempImageRef: Hashable {
    let databaseID: Int
    let fileName: String
    let type: String
    let region: String?
    let crc32: String?
}

private struct TempAlternateName: Hashable {
    let databaseID: Int
    let alternateName: String
}

@MainActor
final class LaunchBoxMetadataService: ObservableObject {
    static let shared = LaunchBoxMetadataService()

    enum Phase: Equatable {
        case idle
        case downloading
        case extracting
        case parsing
        case indexing
        case ready
    }

    @Published private(set) var currentPhase: Phase = .idle
    @Published private(set) var downloadProgress: Double = 0
    @Published private(set) var downloadStatus: String = ""
    @Published private(set) var totalItems: Int = 0
    @Published private(set) var completedItems: Int = 0

    private let keyLastUpdate = "launchbox_metadata_last_update"
    private let keySystemOverride = "launchbox_system_platform_map"

    private let zipURL = URL(
        string: "https://gamesdb.launchbox-app.com/Metadata.zip"
    )!

    private init() {}

    private var storageDir: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("TruchiEmu/LaunchBox", isDirectory: true)
    }

    private var platformsDir: URL {
        Self.platformsDirectoryURL
    }

    /// The folder with the platform lists. The path does not change, so the
    /// main thread and the background threads can use it.
    nonisolated static var platformsDirectoryURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport
            .appendingPathComponent("TruchiEmu/LaunchBox", isDirectory: true)
            .appendingPathComponent("Platforms", isDirectory: true)
    }

    /// Reads a platform list off the main thread. The JSON file can hold many
    /// megabytes, so the main thread must not decode it.
    nonisolated static func loadPlatformGames(platformName: String) -> [LaunchBoxGame] {
        let fileName = "\(platformName.sanitizedForFilename).json"
        let url = platformsDirectoryURL.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url),
              let games = try? JSONDecoder().decode([LaunchBoxGame].self, from: data)
        else { return [] }
        return games
    }

    private var zipLocalURL: URL {
        storageDir.appendingPathComponent("Metadata.zip")
    }

    private var crossRefFile: URL {
        platformsDir.appendingPathComponent("_crossref.json")
    }

    var lastUpdateDate: Date? {
        let interval = AppSettings.getDouble(keyLastUpdate, defaultValue: 0)
        guard interval > 0 else { return nil }
        return Date(timeIntervalSince1970: interval)
    }

    private var isStale: Bool {
        guard let last = lastUpdateDate else { return true }
        return Date().timeIntervalSince(last) > 86400
    }

    private var zipExists: Bool {
        FileManager.default.fileExists(atPath: zipLocalURL.path)
    }

    // MARK: - Platform Name Resolution

    private var platformNameCache: [String: String] = [:]
    private var crossRefCache: [String: String]?

    func platformName(forSystemID systemID: String) -> String? {
        if let cached = platformNameCache[systemID] { return cached }
        // The cross-reference file holds the name of the platform of every
        // system. The file comes with the full database. Without the file,
        // the name comes from the system table. Both names are the same.
        let result = loadCrossRef()?[systemID]
            ?? LaunchBoxPlatformMapper.launchBoxPlatformName(for: systemID)
        platformNameCache[systemID] = result
        return result
    }

    /// The system that uses a LaunchBox platform.
    ///
    /// Some platforms are shared by many systems, for example "Arcade". The
    /// method returns the system whose name is the name of the platform. The
    /// method returns the MAME system for the platform "Arcade".
    func systemID(forPlatform platformName: String) -> String? {
        let ids = systemIDs(forPlatform: platformName)
        guard !ids.isEmpty else { return nil }

        let key = LaunchBoxSnapshotMatcher.normalize(platformName)
        if let exact = ids.first(where: { id in
            guard let system = SystemDatabase.system(forID: id) else { return false }
            return LaunchBoxSnapshotMatcher.normalize(system.name) == key
        }) {
            return exact
        }
        if key == "arcade", ids.contains("mame") { return "mame" }
        if let display = ids.first(where: { SystemDatabase.system(forID: $0)?.displayInUI == true }) {
            return display
        }
        return ids.first
    }

    /// The systems that use a LaunchBox platform.
    func systemIDs(forPlatform platformName: String) -> [String] {
        guard let crossRef = loadCrossRef() else { return [] }
        return crossRef
            .filter { $0.value == platformName }
            .keys
            .sorted()
    }

    private func loadCrossRef() -> [String: String]? {
        if let crossRefCache { return crossRefCache }
        guard FileManager.default.fileExists(atPath: crossRefFile.path),
              let data = try? Data(contentsOf: crossRefFile),
              let map = try? JSONDecoder().decode([String: String].self, from: data)
        else { return nil }
        crossRefCache = map
        return map
    }

    // MARK: - Staleness Check

    func needsUpdate() -> Bool {
        // Only re-parse/index when the on-disk data is missing. A stale
        // timestamp (> 24 h) must NOT trigger a full re-extract of Metadata.xml
        // (106 MB -> 501 MB) and re-parse of 183,999 games on every library
        // refresh — that was the ~30 s LaunchBox phase. forceSync() bypasses
        // this check for explicit full rebuilds.
        !zipExists || !hasPlatformFiles
    }

    private var hasPlatformFiles: Bool {
        let files = try? FileManager.default.contentsOfDirectory(at: platformsDir, includingPropertiesForKeys: nil)
        return files?.contains(where: { $0.pathExtension == "json" }) ?? false
    }

    /// True when the full database is already on the disk.
    ///
    /// The app downloads the full database only when the user asks for it. The
    /// app reads the data that is already on the disk.
    var hasLocalDatabase: Bool {
        zipExists || hasPlatformFiles
    }

    // MARK: - Download

    func downloadIfNeeded(force: Bool = false, progress: @escaping (Double) -> Void = { _ in }) async -> Bool {
        if !force, !isStale, zipExists { return true }

        try? FileManager.default.createDirectory(at: platformsDir, withIntermediateDirectories: true)
        return await downloadZip(progress: progress)
    }

    private func downloadZip(progress: @escaping (Double) -> Void) async -> Bool {
        currentPhase = .downloading
        downloadProgress = 0

        do {
            let delegate = DownloadProgressDelegate()
            delegate.progressHandler = { p in
                progress(p)
                Task { @MainActor in self.downloadProgress = p }
            }

            let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
            let request = URLRequest(url: zipURL)

            let (location, response) = try await session.download(for: request)

            guard let httpResponse = response as? HTTPURLResponse,
                  (200...299).contains(httpResponse.statusCode)
            else {
                currentPhase = .idle
                return false
            }

            try? FileManager.default.removeItem(at: zipLocalURL)
            try FileManager.default.moveItem(at: location, to: zipLocalURL)
            session.invalidateAndCancel()

            return true
        } catch {
            currentPhase = .idle
            return false
        }
    }

    // MARK: - Parse & Index

    func parseAndIndexIfNeeded(force: Bool = false, status: @escaping (String) -> Void = { _ in }) async -> Bool {
        if !force, !needsUpdate() { return true }

        status("Extracting Metadata.xml (501 MB)...")

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("launchbox_\(UUID().uuidString)")

        defer { try? FileManager.default.removeItem(at: tempDir) }

        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

            let extractProcess = Process()
            extractProcess.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            extractProcess.arguments = ["-o", zipLocalURL.path, "-d", tempDir.path]
            try extractProcess.run()
            extractProcess.waitUntilExit()

            guard extractProcess.terminationStatus == 0 else {
                currentPhase = .idle
                return false
            }
        } catch {
            currentPhase = .idle
            return false
        }

        let xmlURL = tempDir.appendingPathComponent("Metadata.xml")
        guard FileManager.default.fileExists(atPath: xmlURL.path) else {
            currentPhase = .idle
            return false
        }

        currentPhase = .parsing
        status("Parsing 183,999 games, 68,263 alternate names, 1.3M images...")

        let parser = LaunchBoxXMLParser(url: xmlURL)

        await Task.detached(priority: .utility) {
            parser.parse()
        }.value

        if parser.parseError != nil {
            currentPhase = .idle
            return false
        }

        currentPhase = .indexing
        status("Grouping games by platform...")

        let gamesByPlatform = groupByPlatform(games: parser.games, images: parser.images, alternateNames: parser.alternateNames)
        let crossRef = buildCrossRef(gamesByPlatform: gamesByPlatform)

        let totalPlatforms = gamesByPlatform.count
        var completed = 0

        for (platformName, platformGames) in gamesByPlatform {
            let safeName = platformName.sanitizedForFilename
            let url = platformsDir.appendingPathComponent("\(safeName).json")
            if let data = try? JSONEncoder().encode(platformGames) {
                try? data.write(to: url, options: .atomic)
            }
            completed += 1
            status("Indexed \(platformName) (\(completed)/\(totalPlatforms) platforms, \(platformGames.count) games)")
        }

        if let crossData = try? JSONEncoder().encode(crossRef) {
            try? crossData.write(to: crossRefFile, options: .atomic)
        }

        platformNameCache = crossRef
        AppSettings.setDouble(keyLastUpdate, value: Date().timeIntervalSince1970)
        LaunchBoxGamesDBService.shared.recordSyncDate()

        currentPhase = .ready
        let totalGames = gamesByPlatform.values.reduce(0) { $0 + $1.count }
        status("LaunchBox database ready — \(totalGames) games across \(totalPlatforms) platforms")
        return true
    }

    // MARK: - Full Pipeline (simple call)

    func downloadAndParseIfNeeded(force: Bool = false) async -> Bool {
        guard await downloadIfNeeded(force: force) else { return false }
        return await parseAndIndexIfNeeded(force: force)
    }

    private func groupByPlatform(
        games: [Int: GamePartial],
        images: [Int: [LaunchBoxImageRef]],
        alternateNames: [Int: [String]]
    ) -> [String: [LaunchBoxGame]] {
        var groups: [String: [Int: LaunchBoxGame]] = [:]

        for (dbID, partial) in games {
            let game = LaunchBoxGame(
                databaseID: dbID,
                name: partial.name,
                platform: partial.platform,
                releaseDate: partial.releaseDate,
                releaseYear: partial.releaseYear,
                overview: partial.overview,
                developer: partial.developer,
                publisher: partial.publisher,
                genres: partial.genres,
                communityRating: partial.communityRating,
                esrb: partial.esrb,
                maxPlayers: partial.maxPlayers,
                cooperative: partial.cooperative,
                videoURL: partial.videoURL,
                wikipediaURL: partial.wikipediaURL,
                alternateNames: alternateNames[dbID] ?? [],
                images: images[dbID] ?? []
            )
            groups[partial.platform, default: [:]][dbID] = game
        }

        var result: [String: [LaunchBoxGame]] = [:]
        for (platform, platformGames) in groups {
            result[platform] = platformGames.values.sorted { $0.name < $1.name }
        }
        return result
    }

    private static let platformOverrides: [String: String] = [
        "psp": "Sony PSP",
        "mame": "Arcade",
        "fba": "Arcade",
        "hbmame": "Arcade",
        "dice": "Arcade",
        "daphne": "Arcade",
        "laserdisc": "Arcade",
        "atari_st": "Atari ST",
        "atari_jaguar": "Atari Jaguar",
        "commodore_64": "Commodore 64",
        "neogeo": "SNK Neo Geo AES",
        "pce": "NEC TurboGrafx-16",
        "pcecd": "NEC TurboGrafx-CD",
        "apple_ii": "Apple II",
        "commodore_amiga": "Commodore Amiga",
        "wonderswan": "WonderSwan",
        "xbox": "Microsoft Xbox",
        "odyssey2": "Magnavox Odyssey 2",
        "pc_88": "NEC PC-8801",
    ]

    private func buildCrossRef(gamesByPlatform: [String: [LaunchBoxGame]]) -> [String: String] {
        let allSystems = SystemDatabase.systems
        let platformNames = Array(gamesByPlatform.keys)
        var map: [String: String] = [:]

        for system in allSystems {
            if let override = Self.platformOverrides[system.id] {
                if platformNames.contains(override) {
                    map[system.id] = override
                    continue
                }
            }
            let best = bestPlatformName(for: system, available: platformNames)
            if let best {
                map[system.id] = best
            }
        }

        return map
    }

    private func bestPlatformName(for system: SystemInfo, available: [String]) -> String? {
        let sysName = system.name.lowercased().trimmingCharacters(in: .whitespaces)
        let mfr = system.manufacturer.lowercased().trimmingCharacters(in: .whitespaces)

        var candidates = [sysName]

        if !sysName.contains(mfr) {
            candidates.append("\(mfr) \(sysName)")
        }

        if sysName.hasPrefix(mfr) {
            let stripped = sysName
                .replacingOccurrences(of: mfr, with: "")
                .trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters))
            if !stripped.isEmpty {
                candidates.append(stripped)
            }
        }

        if sysName.contains("/") {
            let separators = [" / ", "/"]
            for sep in separators {
                if sysName.contains(sep) {
                    for part in sysName.components(separatedBy: sep) {
                        let trimmed = part.trimmingCharacters(in: .whitespaces)
                        if !trimmed.isEmpty, !candidates.contains(trimmed) {
                            candidates.append(trimmed)
                        }
                        if trimmed.hasPrefix(mfr) {
                            let stripped = trimmed
                                .replacingOccurrences(of: mfr, with: "")
                                .trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters))
                            if !stripped.isEmpty, !candidates.contains(stripped) {
                                candidates.append(stripped)
                            }
                        }
                    }
                }
            }
        }

        for candidate in candidates {
            if let exact = available.first(where: { $0.lowercased() == candidate }) {
                return exact
            }
        }

        for candidate in candidates {
            let matches = available.filter { $0.lowercased().contains(candidate) }
            if !matches.isEmpty {
                return matches.min(by: { $0.count < $1.count })
            }
        }

        if let guessed = LaunchBoxPlatformMapper.launchBoxPlatformName(for: system.id) {
            let lower = guessed.lowercased()
            if let match = available.first(where: { $0.lowercased().contains(lower) }) {
                return match
            }
        }

        return nil
    }

    // MARK: - Query API

    private var gameCache: [String: [LaunchBoxGame]] = [:]
    private var cacheAccessCount: [String: Int] = [:]
    private let cacheMaxEntries = 50

    func games(forPlatform platformName: String) -> [LaunchBoxGame] {
        if let cached = gameCache[platformName] { return cached }

        let fileName = "\(platformName.sanitizedForFilename).json"
        let url = platformsDir.appendingPathComponent(fileName)

        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let games = try? JSONDecoder().decode([LaunchBoxGame].self, from: data)
        else { return [] }

        if gameCache.count >= cacheMaxEntries,
           let oldest = cacheAccessCount.min(by: { $0.value < $1.value })?.key {
            gameCache.removeValue(forKey: oldest)
            cacheAccessCount.removeValue(forKey: oldest)
        }

        gameCache[platformName] = games
        cacheAccessCount[platformName] = 0
        return games
    }

    func bestMatch(for gameName: String, systemID: String) -> LaunchBoxGame? {
        guard let platformName = platformName(forSystemID: systemID) else { return nil }
        return bestMatch(for: gameName, platformName: platformName, systemID: systemID)
    }

    func bestMatch(for gameName: String, platformName: String, systemID: String? = nil) -> LaunchBoxGame? {
        var games = games(forPlatform: platformName)
        // Virtual Console titles live inside the Wii/GameCube LaunchBox platforms
        // and share tokens with retail discs (e.g. "Super Mario Bros."). Exclude
        // them for retail Wii/GameCube so a disc never mismatches to a VC game.
        if systemID == "wii" || systemID == "gamecube" {
            games = games.filter { !LaunchBoxMetadataService.isVirtualConsole($0.name) }
        }
        let rawQuery = gameName.lowercased().trimmingCharacters(in: .whitespaces)

        guard !rawQuery.isEmpty else { return nil }

        let query = normalizeForMatching(rawQuery)
        guard !query.isEmpty else { return nil }

        let queryTokens = query.searchTokens
        if queryTokens.isEmpty { return nil }

        // The name "Mega Man 1" names the first game of the series. The rule
        // of the name matcher can use the game with the earliest date. The
        // rule must then run before this exact check.
        let namesFirstGame = LaunchBoxNameMatcher.numbers(in: rawQuery) == [1]
        if !namesFirstGame,
           let exact = games.first(where: { normalizeForMatching($0.name.lowercased()) == query }) {
            return exact
        }

        // Pre-filter to games sharing at least one token with the query. Without
        // this, every miss scans the entire platform (thousands of games × fuzzy
        // scoring) — that was the bulk of the ~128s LaunchBox phase. The token
        // index makes candidate selection O(queryTokens) instead of O(allGames).
        let tokenIdx = tokenIndex(for: platformName)
        var candidateSet: [LaunchBoxGame] = []
        var seen = Set<Int>()
        for token in queryTokens {
            for game in tokenIdx[token] ?? [] {
                if seen.insert(game.databaseID).inserted { candidateSet.append(game) }
            }
            // The rule allows a word of the query to be the start of a word of
            // the game. The index then must also give the games of these
            // words.
            guard token.count >= 4 else { continue }
            for game in tokenIdx[String(token.prefix(4))] ?? [] {
                if seen.insert(game.databaseID).inserted { candidateSet.append(game) }
            }
        }
        if candidateSet.isEmpty { return nil }

        // The rule is strict. The list of the platform holds the name of the
        // game and the alternate names. The alternate names of LaunchBox can
        // name another game. The rule uses the alternate names only when no
        // name of the list matches.
        return matchLaunchBoxGame(query: gameName, in: candidateSet)
    }

    /// The game of the list that matches the name.
    private func matchLaunchBoxGame(query: String, in games: [LaunchBoxGame]) -> LaunchBoxGame? {
        var candidates: [LaunchBoxNameMatcher.Candidate] = []
        var owners: [LaunchBoxGame] = []
        for game in games {
            let numbers = LaunchBoxNameMatcher.numbers(in: game.name)
            candidates.append(.init(name: game.name,
                                    isAlternate: false,
                                    gameNumbers: numbers,
                                    releaseDate: game.releaseDate,
                                    releaseYear: game.releaseYear))
            owners.append(game)
            for alternate in game.alternateNames {
                candidates.append(.init(name: alternate,
                                        isAlternate: true,
                                        gameNumbers: numbers,
                                        releaseDate: game.releaseDate,
                                        releaseYear: game.releaseYear))
                owners.append(game)
            }
        }
        guard let index = LaunchBoxNameMatcher.matchIndex(query: query, in: candidates) else {
            return nil
        }
        return owners[index]
    }

    private func normalizeForMatching(_ s: String) -> String {
        stripTags(from: s.folding(options: .diacriticInsensitive, locale: nil)).lowercased().trimmingCharacters(in: .whitespaces)
    }

    /// Strips region/disc tags (e.g. "[SNVE69]", "(USA)", "[!]") and file
    /// extensions so a tagged filename like "Need for Speed - The Run [SNVE69]"
    /// matches the clean LaunchBox name "Need for Speed: The Run".
    private func cleanGameTitle(_ title: String) -> String {
        var cleaned = title
        if let lastDot = cleaned.lastIndex(of: ".") {
            cleaned = String(cleaned[..<lastDot])
        }
        if let regex = try? NSRegularExpression(pattern: "\\s*[\\[\\(].*?[\\]\\)]", options: .caseInsensitive) {
            cleaned = regex.stringByReplacingMatches(in: cleaned, options: [], range: NSRange(location: 0, length: cleaned.utf16.count), withTemplate: "")
        }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Detects Virtual Console titles, which appear inside the Wii/GameCube
    /// LaunchBox platforms but are emulated ports, not retail discs. Matching a
    /// retail disc to one of these produces absurd results (e.g. "New Super Mario
    /// Bros." → "Super Mario Bros. (Virtual Console)").
    private static func isVirtualConsole(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.contains("(virtual console)") || lower.contains("(vc)") || lower.contains("virtual console")
    }

    private func stripTags(from name: String) -> String {
        var result = name

        let patterns = [
            "\\(.*?\\)",
            "\\[.*?\\]",
        ]

        for pattern in patterns {
            while let range = result.range(of: pattern, options: .regularExpression) {
                result.removeSubrange(range)
            }
        }

        return result.trimmingCharacters(in: .whitespaces)
    }

    func boxArtRef(for game: LaunchBoxGame) -> LaunchBoxImageRef? {
        let boxFronts = game.images.filter { $0.type == "Box - Front" }
        guard !boxFronts.isEmpty else { return nil }

        let regionPref = SystemPreferences.shared.systemLanguage.noIntroRegionPreference

        for preferred in regionPref {
            let stripped = preferred
                .trimmingCharacters(in: CharacterSet(charactersIn: "()"))
                .lowercased()
            if let match = boxFronts.first(where: {
                $0.region?.lowercased().contains(stripped) ?? false
            }) {
                return match
            }
        }

        return boxFronts.first
    }

    static func cdnURL(for imageRef: LaunchBoxImageRef) -> URL {
        URL(string: "https://images.launchbox-app.com/\(imageRef.fileName)")!
    }

    /// The box art URL of a game in a LaunchBox platform.
    ///
    /// The method looks for the game in the platform list. The list of the
    /// system of the game gives the box art.
    func boxArtURL(for gameName: String, platformName: String, systemID: String? = nil) -> URL? {
        guard let match = bestMatch(for: gameName, platformName: platformName, systemID: systemID),
              let imageRef = boxArtRef(for: match)
        else { return nil }
        return Self.cdnURL(for: imageRef)
    }

    private var nameIndexCache: [String: [String: LaunchBoxGame]] = [:]
    private var tokenIndexCache: [String: [String: [LaunchBoxGame]]] = [:]

    private func nameIndex(for platformName: String) -> [String: LaunchBoxGame] {
        if let cached = nameIndexCache[platformName] { return cached }
        let games = games(forPlatform: platformName)
        var index: [String: LaunchBoxGame] = [:]
        index.reserveCapacity(games.count * 2)
        for game in games {
            let key = normalizeForMatching(game.name)
            if !key.isEmpty { index[key] = game }
            // An alternate name with another number than the name of the game
            // names another game. The index then does not use that name.
            let numbers = LaunchBoxNameMatcher.numbers(in: game.name)
            for alt in game.alternateNames {
                guard LaunchBoxNameMatcher.numbers(in: alt) == numbers else { continue }
                let altKey = normalizeForMatching(alt)
                if !altKey.isEmpty { index[altKey] = game }
            }
        }
        nameIndexCache[platformName] = index
        return index
    }

    // Maps each search token to the games containing it. Built once per platform.
    // This collapses bestMatch's O(allGames) fuzzy scan into a tiny candidate set:
    // only games that share at least one token with the query are ever scored.
    private func tokenIndex(for platformName: String) -> [String: [LaunchBoxGame]] {
        if let cached = tokenIndexCache[platformName] { return cached }
        let games = games(forPlatform: platformName)
        var index: [String: [LaunchBoxGame]] = [:]
        for game in games {
            let nameTokens = Set(normalizeForMatching(game.name.lowercased()).searchTokens)
            var altTokens: Set<String> = []
            for alt in game.alternateNames {
                altTokens.formUnion(normalizeForMatching(alt.lowercased()).searchTokens)
            }
            for token in nameTokens.union(altTokens) where !token.isEmpty {
                index[token, default: []].append(game)
                // The rule allows a word of the query to be the start of a word
                // of the game. The index then must also give the games of the
                // start of the word.
                if token.count > 4 {
                    index[String(token.prefix(4)), default: []].append(game)
                }
            }
            // The rule can use the initials of the first words of the name.
            // The index then must also give the games of these initials.
            let nameWords = normalizeForMatching(game.name.lowercased()).searchTokens
            for initials in initialsOfFirstWords(nameWords) {
                index[initials, default: []].append(game)
            }
            for alt in game.alternateNames {
                let altWords = normalizeForMatching(alt.lowercased()).searchTokens
                for initials in initialsOfFirstWords(altWords) {
                    index[initials, default: []].append(game)
                }
            }
        }
        tokenIndexCache[platformName] = index
        return index
    }

    /// The initials of the first words of a name.
    ///
    /// The method gives the initials of the first three words, the first four
    /// words, and so on. The method stops at six words. Every word must have
    /// three letters. The rule can then find "Teenage Mutant Ninja Turtles"
    /// for the word "TMNT".
    private func initialsOfFirstWords(_ words: [String]) -> [String] {
        guard words.count >= 3 else { return [] }
        var result: [String] = []
        var initials = ""
        for word in words.prefix(6) {
            guard word.count >= 3, let first = word.first, first.isLetter else { break }
            initials.append(first)
            if initials.count >= 3 { result.append(initials.lowercased()) }
        }
        return result
    }

    /// The metadata of a game and the box art.
    ///
    /// The method looks in the LaunchBox list of the system of the ROM. The
    /// method looks in the list of `platformOverride` when the value is not
    /// nil. A game of another system uses the list of that system.
    func fetchAndApplyMetadata(
        for rom: ROM,
        library: ROMLibrary,
        downloadBoxArt: Bool = true,
        persistImmediately: Bool = true,
        platformOverride: String? = nil
    ) async -> Bool {
        let gameName = cleanGameTitle(rom.metadata?.title ?? rom.displayName)
        let platform: String
        if let platformOverride {
            platform = platformOverride
        } else {
            guard let systemID = rom.systemID,
                  let name = platformName(forSystemID: systemID)
            else { return false }
            platform = name
        }

        let index = nameIndex(for: platform)
        let normalizedQuery = normalizeForMatching(gameName)
        #if LOG_DEBUG
        let start = Date()
        #endif
        let exactHit = index[normalizedQuery]
        let match = exactHit ?? bestMatch(for: gameName, platformName: platform, systemID: rom.systemID)
        #if LOG_DEBUG
        let elapsed = Date().timeIntervalSince(start)
        if elapsed > 0.05 {
            LoggerService.info(category: "LaunchBoxMD", "SLOW lookup '\(gameName)' (\(String(format: "%.3f", elapsed))s) exactHit=\(exactHit != nil)")
        }
        #endif
        guard let match else { return false }

        var updated = rom

        // The merge service keeps the value of the source with the high
        // priority. It also stores the name of the source beside each value.
        var patch = MetadataPatch()
        patch.description = match.overview
        patch.developer = match.developer
        patch.publisher = match.publisher
        patch.genre = match.genres
        patch.releaseDate = match.releaseDate
        patch.year = match.releaseYear
        patch.esrb = match.esrb
        patch.cooperative = match.cooperative
        patch.players = match.maxPlayers
        patch.rating = match.communityRating
        if patch.year == nil, let releaseDate = match.releaseDate {
            patch.year = String(releaseDate.prefix(4))
        }
        updated = MetadataMergeService.apply(
            patch,
            from: MetadataSourceID.launchbox,
            to: updated,
            overwrite: false
        )

        var downloadedBoxArt = false
        if downloadBoxArt, !updated.hasBoxArt, let imageRef = boxArtRef(for: match) {
            let cdn = Self.cdnURL(for: imageRef)
            let localURL = updated.boxArtLocalPath
            let folder = localURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            if let (tmpURL, _) = try? await URLSession.shared.download(from: cdn) {
                if NSImage(contentsOf: tmpURL) != nil {
                    try? FileManager.default.removeItem(at: localURL)
                    try? FileManager.default.moveItem(at: tmpURL, to: localURL)
                    BoxArtThumbnailService.deleteThumbnails(for: localURL)
                    await ImageCache.shared.removeImage(for: localURL)
                    await ImageCache.shared.removeThumbnail(for: localURL)
                    BoxArtThumbnailService.scheduleGeneration(forOriginal: localURL)
                    updated.hasBoxArt = true
                    downloadedBoxArt = true
                } else {
                    try? FileManager.default.removeItem(at: tmpURL)
                }
            }
        }

        library.updateROM(updated, persist: persistImmediately, silent: !persistImmediately)
        LoggerService.info(category: "LaunchBoxMD", "Enriched '\(rom.name)' — found \(match.name) (DBID: \(match.databaseID))" + (downloadedBoxArt ? " + box art" : ""))
        return true
    }
}

// MARK: - XMLParser Delegate

private class LaunchBoxXMLParser: NSObject, XMLParserDelegate {
    let url: URL
    var games: [Int: GamePartial] = [:]
    var images: [Int: [LaunchBoxImageRef]] = [:]
    var alternateNames: [Int: [String]] = [:]
    var parseError: Error?

    private enum Container {
        case none
        case game
        case alternateName
        case gameImage
    }

    private var container: Container = .none
    private var currentGame: GamePartial?
    private var currentAltDBID: Int = 0
    private var currentAltName: String = ""
    private var currentImageDBID: Int = 0
    private var currentImageFileName: String = ""
    private var currentImageType: String = ""
    private var currentImageRegion: String?
    private var currentImageCRC: String?
    private var currentElement: String = ""
    private var currentValue: String = ""

    init(url: URL) {
        self.url = url
    }

    func parse() {
        let data = try? Data(contentsOf: url)
        guard let data else {
            parseError = NSError(domain: "LaunchBoxXML", code: -1, userInfo: [NSLocalizedDescriptionKey: "Cannot read Metadata.xml"])
            return
        }
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        currentElement = elementName
        currentValue = ""

        switch elementName {
        case "Game":
            container = .game
            currentGame = GamePartial()
        case "GameAlternateName":
            container = .alternateName
            currentAltDBID = 0
            currentAltName = ""
        case "GameImage":
            container = .gameImage
            currentImageDBID = 0
            currentImageFileName = ""
            currentImageType = ""
            currentImageRegion = nil
            currentImageCRC = nil
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentValue += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let value = currentValue.trimmingCharacters(in: .whitespacesAndNewlines)

        switch container {
        case .game:
            guard var game = currentGame else { return }
            switch elementName {
            case "DatabaseID": game.databaseID = Int(value) ?? 0
            case "Name": game.name = value
            case "Platform": game.platform = value
            case "ReleaseDate": game.releaseDate = value
            case "ReleaseYear": game.releaseYear = value
            case "Overview": game.overview = value
            case "Developer": game.developer = value
            case "Publisher": game.publisher = value
            case "Genres": game.genres = value
            case "CommunityRating": game.communityRating = Double(value)
            case "ESRB": game.esrb = value
            case "MaxPlayers": game.maxPlayers = Int(value)
            case "Cooperative": game.cooperative = value.lowercased() == "true"
            case "VideoURL": game.videoURL = value
            case "WikipediaURL": game.wikipediaURL = value
            case "Game":
                if game.databaseID > 0, !game.name.isEmpty {
                    games[game.databaseID] = game
                }
                currentGame = nil
                container = .none
            default: break
            }
            currentGame = game

        case .alternateName:
            switch elementName {
            case "DatabaseID": currentAltDBID = Int(value) ?? 0
            case "AlternateName": currentAltName = value
            case "GameAlternateName":
                if currentAltDBID > 0, !currentAltName.isEmpty {
                    alternateNames[currentAltDBID, default: []].append(currentAltName)
                }
                container = .none
            default: break
            }

        case .gameImage:
            switch elementName {
            case "DatabaseID": currentImageDBID = Int(value) ?? 0
            case "FileName": currentImageFileName = value
            case "Type": currentImageType = value
            case "Region": currentImageRegion = value
            case "CRC32": currentImageCRC = value
            case "GameImage":
                if currentImageDBID > 0, !currentImageFileName.isEmpty, !currentImageType.isEmpty {
                    let ref = LaunchBoxImageRef(
                        fileName: currentImageFileName,
                        type: currentImageType,
                        region: currentImageRegion,
                        crc32: currentImageCRC
                    )
                    images[currentImageDBID, default: []].append(ref)
                }
                container = .none
            default: break
            }

        case .none:
            break
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        self.parseError = parseError
    }
}

// MARK: - URLSession Download Delegate

private class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate {
    var progressHandler: ((Double) -> Void)?

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let progress = Double(totalBytesWritten) / Double(max(totalBytesExpectedToWrite, 1))
        progressHandler?(progress)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        progressHandler?(1.0)
    }
}

// MARK: - Filename Sanitization

private extension String {
    var sanitizedForFilename: String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_."))
        return components(separatedBy: allowed.inverted).joined()
    }
}
