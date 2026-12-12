import Foundation

/// Finds the games that the user can select in the manual match sheet.
///
/// The search uses two sources. The system DAT comes first because it is the
/// same list that the automatic identification uses. The LaunchBox list comes
/// second and adds games that the DAT does not hold.
///
/// The user can also search in all systems. Such a game keeps the system of
/// the ROM. Only the metadata and the source data come from the other system.
@MainActor
final class ManualGameMatchService {
    static let shared = ManualGameMatchService()

    private var cachedSystemID: String?
    private var cachedCandidates: [GameMatchCandidate] = []

    private init() {}

    /// All games for a system, sorted by name. The result is cached for the
    /// last system only, because a large list is costly to build.
    func candidates(for systemID: String) async -> [GameMatchCandidate] {
        if cachedSystemID == systemID, !cachedCandidates.isEmpty {
            return cachedCandidates
        }

        var results = await datCandidates(for: systemID)
        results.append(contentsOf: await launchBoxCandidates(for: systemID))
        results.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        cachedSystemID = systemID
        cachedCandidates = results
        return results
    }

    /// The games of every system that match a query.
    ///
    /// The search uses the LaunchBox snapshot, which holds the games of all
    /// platforms, and the MAME database for arcade games. The system of the
    /// ROM does not change. The metadata comes from the system where the game
    /// was found.
    func crossSystemCandidates(matching query: String, limit: Int = 250) async -> [GameMatchCandidate] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        async let snapshot = launchBoxSnapshotCandidates(matching: trimmed, limit: limit)
        async let arcade = mameCandidates(matching: trimmed, limit: limit)
        var results = await snapshot
        results.append(contentsOf: await arcade)
        results.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return Array(results.prefix(limit))
    }

    /// Filters the candidates with every token of the query. The query and the
    /// names are diacritic-free and lowercased, so "pokemon" finds "Pokémon".
    nonisolated static func filter(
        _ candidates: [GameMatchCandidate],
        query: String,
        limit: Int = 250
    ) -> [GameMatchCandidate] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Array(candidates.prefix(limit)) }

        let tokens = GameMatchCandidate.searchKey(for: trimmed)
            .split(separator: " ")
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return Array(candidates.prefix(limit)) }

        var results: [GameMatchCandidate] = []
        for candidate in candidates where tokens.allSatisfy({ matches(candidate, token: $0) }) {
            results.append(candidate)
            if results.count >= limit { break }
        }
        return results
    }

    /// True when the token is in the name of the game or in its other names.
    nonisolated static func matches(_ candidate: GameMatchCandidate, token: String) -> Bool {
        candidate.searchKey.contains(token) || candidate.searchAliases.contains(token)
    }

    // MARK: - DAT

    private func datCandidates(for systemID: String) async -> [GameMatchCandidate] {
        let launchBox = LaunchBoxMetadataService.shared
        let platformName = launchBox.platformName(forSystemID: systemID)

        if systemID == "mame" {
            await MAMEUnifiedService.shared.ensureLoaded()
            let snaps = ProgettoSnapsService.shared
            let hasGenres = snaps.isMetadataAvailable
            var seen = Set<String>()
            var results: [GameMatchCandidate] = []
            for entry in MAMEUnifiedService.shared.runnableEntries where !entry.isBIOS {
                let name = entry.description.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, seen.insert(GameMatchCandidate.searchKey(for: name)).inserted else { continue }
                results.append(GameMatchCandidate(
                    source: .dat,
                    sourceSystemID: systemID,
                    launchBoxPlatformName: platformName,
                    id: entry.shortName,
                    name: name,
                    year: entry.year,
                    publisher: entry.manufacturer,
                    developer: entry.manufacturer,
                    genre: hasGenres ? snaps.getGenre(for: entry.shortName) : nil,
                    players: entry.players,
                    searchAliases: entry.shortName
                ))
            }
            return results
        }

        guard let system = SystemDatabase.system(forID: systemID) else { return [] }
        let database = await LibretroDatabaseLibrary.shared.fetchAndLoadDat(for: system)

        var best: [String: GameInfo] = [:]
        for info in database.values {
            let name = info.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let key = GameMatchCandidate.searchKey(for: name)
            if let current = best[key] {
                if metadataScore(info) > metadataScore(current) { best[key] = info }
            } else {
                best[key] = info
            }
        }

        return best.values.map { info in
            GameMatchCandidate(
                source: .dat,
                sourceSystemID: systemID,
                launchBoxPlatformName: platformName,
                id: info.name,
                name: info.name,
                year: info.year,
                publisher: info.publisher,
                developer: info.developer,
                genre: info.genre,
                players: info.players,
                thumbnailLookupSystemID: info.thumbnailLookupSystemID
            )
        }
    }

    private func metadataScore(_ info: GameInfo) -> Int {
        var score = 0
        if info.year?.isEmpty == false { score += 1 }
        if info.publisher?.isEmpty == false { score += 1 }
        if info.developer?.isEmpty == false { score += 1 }
        if info.genre?.isEmpty == false { score += 1 }
        if info.players != nil { score += 1 }
        return score
    }

    // MARK: - LaunchBox

    private func launchBoxCandidates(for systemID: String) async -> [GameMatchCandidate] {
        let service = LaunchBoxMetadataService.shared
        guard let platformName = service.platformName(forSystemID: systemID) else { return [] }

        // The platform file can hold many megabytes. Read it off the main
        // thread so the sheet stays alive while the list loads.
        let games = await Task.detached(priority: .userInitiated) {
            LaunchBoxMetadataService.loadPlatformGames(platformName: platformName)
        }.value

        var seen = Set<String>()
        var results: [GameMatchCandidate] = []
        for game in games {
            let name = game.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, seen.insert(GameMatchCandidate.searchKey(for: name)).inserted else { continue }
            results.append(GameMatchCandidate(
                source: .launchBox,
                sourceSystemID: systemID,
                launchBoxPlatformName: platformName,
                id: String(game.databaseID),
                name: name,
                year: game.releaseYear,
                publisher: game.publisher,
                developer: game.developer,
                genre: game.genres,
                players: game.maxPlayers,
                description: game.overview,
                esrbRating: game.esrb,
                cooperative: game.cooperative,
                boxArtURL: service.boxArtRef(for: game).map { LaunchBoxMetadataService.cdnURL(for: $0) }
            ))
        }
        return results
    }

    // MARK: - All systems

    /// The games of the LaunchBox snapshot that match the query. The snapshot
    /// holds the games of every platform.
    private func launchBoxSnapshotCandidates(matching query: String, limit: Int) async -> [GameMatchCandidate] {
        let entries = await LaunchBoxSnapshotService.shared.games(matching: query, limit: limit)
        let service = LaunchBoxMetadataService.shared

        var seen = Set<String>()
        var results: [GameMatchCandidate] = []
        for entry in entries {
            let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, seen.insert(GameMatchCandidate.searchKey(for: name)).inserted else { continue }
            let systemID = service.systemID(forPlatform: entry.platform)
            results.append(GameMatchCandidate(
                source: .launchBox,
                sourceSystemID: systemID,
                launchBoxPlatformName: entry.platform,
                id: String(entry.databaseID),
                name: name,
                year: entry.releaseYear ?? Self.year(from: entry.releaseDate),
                publisher: entry.publisher,
                developer: entry.developer,
                genre: entry.genres,
                players: entry.maxPlayers,
                esrbRating: entry.esrb,
                cooperative: entry.cooperative,
                thumbnailLookupSystemID: systemID
            ))
        }
        return results
    }

    /// The arcade games of the MAME database that match the query.
    private func mameCandidates(matching query: String, limit: Int) async -> [GameMatchCandidate] {
        let tokens = GameMatchCandidate.searchKey(for: query)
            .split(separator: " ")
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return [] }

        await MAMEUnifiedService.shared.ensureLoaded()
        let entries = MAMEUnifiedService.shared.runnableEntries

        // The list of MAME has many games. The search runs off the main
        // thread so the sheet stays alive.
        let found = await Task.detached(priority: .userInitiated) { () -> [MAMEUnifiedEntry] in
            var found: [MAMEUnifiedEntry] = []
            for entry in entries where !entry.isBIOS {
                let name = entry.description.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                let shortKey = GameMatchCandidate.searchKey(for: entry.shortName)
                let nameKey = GameMatchCandidate.searchKey(for: name)
                guard tokens.allSatisfy({
                    GameMatchCandidate.containsWord(nameKey, startingWith: $0)
                        || GameMatchCandidate.containsWord(shortKey, startingWith: $0)
                }) else { continue }
                found.append(entry)
                if found.count >= limit { break }
            }
            return found
        }.value

        let platformName = LaunchBoxMetadataService.shared.platformName(forSystemID: "mame")
        let snaps = ProgettoSnapsService.shared
        let hasGenres = snaps.isMetadataAvailable

        return found.map { entry in
            GameMatchCandidate(
                source: .dat,
                sourceSystemID: "mame",
                launchBoxPlatformName: platformName,
                id: entry.shortName,
                name: entry.description.trimmingCharacters(in: .whitespacesAndNewlines),
                year: entry.year,
                publisher: entry.manufacturer,
                developer: entry.manufacturer,
                genre: hasGenres ? snaps.getGenre(for: entry.shortName) : nil,
                players: entry.players,
                thumbnailLookupSystemID: "mame",
                searchAliases: entry.shortName
            )
        }
    }

    /// The year of a release date, for example "1990" of "1990-10-30".
    private static func year(from releaseDate: String?) -> String? {
        guard let releaseDate, releaseDate.count >= 4 else { return nil }
        let year = String(releaseDate.prefix(4))
        return year.allSatisfy { $0.isNumber } ? year : nil
    }
}
