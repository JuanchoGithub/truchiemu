import Foundation

/// Reads the metadata of a game from IGDB.
///
/// The service needs a Twitch client ID and a client secret. The provider
/// sends one request per game and waits for the rate limiter before every
/// request.
@MainActor
final class IGDBMetadataProvider: MetadataProvider {
    static let shared = IGDBMetadataProvider()

    let id = MetadataSourceID.igdb

    var isConfigured: Bool {
        MetadataCredentials.hasIGDBCredentials
    }

    private init() {}

    func fetch(for rom: ROM) async -> MetadataPatch? {
        guard isConfigured else {
            MetadataLog.info(id, "The app has no Client ID or Client Secret. The source is off.")
            return nil
        }
        let name = rom.metadata?.title ?? rom.displayName
        guard !name.isEmpty else {
            MetadataLog.info(id, "The game has no name. The source sends no request.")
            return nil
        }
        guard let game = await search(name: name, systemID: rom.systemID) else { return nil }
        return Self.patch(from: game)
    }

    // MARK: - Request

    /// Searches the game by name. The method takes the result of the system
    /// when the service sends one.
    private func search(name: String, systemID: String?) async -> IGDBGame? {
        guard case .ok = await MetadataRateLimiter.shared.acquire(id) else {
            MetadataLog.info(id, "The source sends no request. The allowance is gone, the source is blocked, or the run is stopped.")
            return nil
        }

        var query = """
        search "\(name.replacingOccurrences(of: "\"", with: ""))";
        fields name,genres.name,themes.name,game_modes.name,multiplayer_modes.name,player_perspectives.name,franchise.name,summary,first_release_date,total_rating,rating,similar_games,involved_companies.company.name,involved_companies.developer,involved_companies.publisher,platforms.name;
        limit 5;
        """
        if let platform = Self.platformID(for: systemID) {
            query += "where platforms = \(platform);\n"
        }

        guard let token = try? await IGDBAuth.shared.accessToken() else {
            await MetadataRateLimiter.shared.noteFailure(id)
            MetadataLog.info(id, "The app could not get a Twitch token.")
            return nil
        }

        var request = URLRequest(url: URL(string: "https://api.igdb.com/v4/games")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(MetadataCredentials.igdbClientID, forHTTPHeaderField: "Client-ID")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = query.data(using: .utf8)

        MetadataLog.info(id, "POST https://api.igdb.com/v4/games for '\(name)'")
        MetadataLog.debug(id, "Query: \(query)")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let body = MetadataLog.body(data)
            MetadataLog.debug(id, "Answer \(status): \(body)")
            if status == 429 {
                await MetadataRateLimiter.shared.noteFailure(id, status: 429)
                MetadataLog.info(id, "Answer 429: \(body). The run stops for today.")
                return nil
            }
            guard (200..<300).contains(status) else {
                await MetadataRateLimiter.shared.noteFailure(id, status: status)
                MetadataLog.info(id, "The server rejected the request with \(status): \(body)")
                return nil
            }
            await MetadataRateLimiter.shared.noteSuccess(id)

            guard let games = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                  !games.isEmpty
            else {
                MetadataLog.info(id, "The answer has no game for '\(name)'. Body: \(body)")
                return nil
            }
            return IGDBGame(json: games[0])
        } catch {
            await MetadataRateLimiter.shared.noteFailure(id)
            MetadataLog.info(id, "The request failed: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Mapping

    /// Builds a patch from the game of the service.
    static func patch(from game: IGDBGame) -> MetadataPatch {
        var patch = MetadataPatch()

        if !game.genres.isEmpty {
            patch.genre = game.genres.joined(separator: "; ")
            if game.genres.count > 1 {
                patch.subgenres = game.genres.dropFirst().joined(separator: "; ")
            }
        }

        if let franchise = game.franchise {
            patch.series = franchise
        }

        var tags: [String] = []
        tags.append(contentsOf: game.themes)
        tags.append(contentsOf: game.gameModes)
        tags.append(contentsOf: game.multiplayerModes)
        tags.append(contentsOf: game.playerPerspectives)
        if !tags.isEmpty {
            patch.tags = tags.joined(separator: "; ")
        }

        if let summary = game.summary {
            patch.description = summary
        }
        if let timestamp = game.firstReleaseDate {
            let date = Date(timeIntervalSince1970: timestamp)
            patch.releaseDate = Self.isoDate(date)
            patch.year = String(Self.isoDate(date)?.prefix(4) ?? "")
        }
        if let rating = game.totalRating ?? game.rating {
            // The service gives the rating on a scale of 100. The app uses 10.
            patch.rating = rating / 10.0
        }
        if !game.similarGameIDs.isEmpty {
            patch.similarGameIDs = game.similarGameIDs
        }
        if let developer = game.developer {
            patch.developer = developer
        }
        if let publisher = game.publisher {
            patch.publisher = publisher
        }
        if let gameID = game.gameID {
            patch.igdbGameID = gameID
        }

        return patch
    }

    /// The date in the ISO format.
    static func isoDate(_ date: Date) -> String? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        return formatter.string(from: date)
    }

    // MARK: - Platform ID

    /// The number that the service uses for a system.
    static func platformID(for systemID: String?) -> Int? {
        guard let systemID else { return nil }
        let map: [String: Int] = [
            "nes": 18, "snes": 19, "n64": 4, "gba": 24, "gb": 33, "gbc": 22, "nds": 20,
            "genesis": 29, "sms": 64, "gamegear": 35, "saturn": 32, "dreamcast": 23,
            "psx": 7, "ps2": 8, "psp": 38, "mame": 52, "fba": 52,
            "atari2600": 59, "atari5200": 66, "atari7800": 60, "lynx": 61,
            "jaguar": 62, "pce": 86, "ngp": 119, "ngpc": 120, "wonderswan": 57,
            "wswanc": 123, "gamecube": 21, "wii": 5, "wiiu": 41, "3ds": 37
        ]
        return map[systemID]
    }
}

// MARK: - The game of IGDB

/// The values of a game that the service sent.
struct IGDBGame {
    var gameID: Int?
    var genres: [String] = []
    var themes: [String] = []
    var gameModes: [String] = []
    var multiplayerModes: [String] = []
    var playerPerspectives: [String] = []
    var franchise: String?
    var summary: String?
    var firstReleaseDate: Double?
    var totalRating: Double?
    var rating: Double?
    var similarGameIDs: [Int] = []
    var developer: String?
    var publisher: String?

    init(json: [String: Any]) {
        gameID = (json["id"] as? Double).map { Int($0) }
        genres = Self.names(from: json["genres"])
        themes = Self.names(from: json["themes"])
        gameModes = Self.names(from: json["game_modes"])
        multiplayerModes = Self.names(from: json["multiplayer_modes"])
        playerPerspectives = Self.names(from: json["player_perspectives"])
        if let franchise = json["franchise"] as? [String: Any] {
            self.franchise = franchise["name"] as? String
        }
        summary = json["summary"] as? String
        firstReleaseDate = json["first_release_date"] as? Double
        totalRating = json["total_rating"] as? Double
        rating = json["rating"] as? Double
        if let ids = json["similar_games"] as? [Double] {
            similarGameIDs = ids.map { Int($0) }
        }
        if let companies = json["involved_companies"] as? [[String: Any]] {
            for company in companies {
                let name = (company["company"] as? [String: Any])?["name"] as? String
                guard let name else { continue }
                if (company["developer"] as? Bool) == true {
                    developer = developer ?? name
                }
                if (company["publisher"] as? Bool) == true {
                    publisher = publisher ?? name
                }
            }
        }
    }

    /// The names of a list of groups.
    static func names(from value: Any?) -> [String] {
        guard let items = value as? [[String: Any]] else { return [] }
        var result: [String] = []
        for item in items {
            guard let name = item["name"] as? String, !name.isEmpty else { continue }
            if !result.contains(name) { result.append(name) }
        }
        return result
    }
}
