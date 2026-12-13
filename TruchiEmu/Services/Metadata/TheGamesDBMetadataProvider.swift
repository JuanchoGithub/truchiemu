import Foundation

/// Reads the metadata of a game from TheGamesDB.
///
/// The service needs an API key. The provider sends one request per game and
/// waits for the rate limiter before every request. The provider reads the
/// list of platforms once and keeps it in memory.
@MainActor
final class TheGamesDBMetadataProvider: MetadataProvider {
    static let shared = TheGamesDBMetadataProvider()

    let id = MetadataSourceID.theGamesDB

    var isConfigured: Bool {
        MetadataCredentials.hasTheGamesDBCredentials
    }

    private var platformMap: [String: Int] = [:]
    private var platformMapLoaded = false

    private init() {}

    func fetch(for rom: ROM) async -> MetadataPatch? {
        guard isConfigured else {
            MetadataLog.info(id, "The app has no API key. The source is off.")
            return nil
        }
        let name = rom.metadata?.title ?? rom.displayName
        guard !name.isEmpty else {
            MetadataLog.info(id, "The game has no name. The source sends no request.")
            return nil
        }

        await loadPlatformMapIfNeeded()

        var components = URLComponents(string: "https://api.thegamesdb.net/v1/Games/ByGameName")!
        var items = [
            URLQueryItem(name: "apikey", value: MetadataCredentials.theGamesDBKey),
            URLQueryItem(name: "name", value: name),
            URLQueryItem(name: "fields", value: "game_title,players,publishers,genres,overview,rating,coop,developers")
        ]
        if let platform = platformMap[rom.systemID ?? ""] {
            items.append(URLQueryItem(name: "filter[platform]", value: String(platform)))
        }
        components.queryItems = items

        guard let url = components.url else {
            MetadataLog.info(id, "The app could not build the request URL.")
            return nil
        }
        guard case .ok = await MetadataRateLimiter.shared.acquire(id) else {
            MetadataLog.info(id, "The source sends no request. The allowance is gone, the source is blocked, or the run is stopped.")
            return nil
        }

        MetadataLog.info(id, "GET \(MetadataLog.url(url)) for '\(name)'")
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let body = MetadataLog.body(data)
            MetadataLog.debug(id, "Answer \(status): \(body)")
            if status == 429 || status == 403 {
                // A `429` answer can mean that the monthly allowance is gone.
                // A short wait cannot help in that case: the service sends
                // `remaining_monthly_allowance: 0` and the time when the
                // allowance comes back. The app stops the source until then,
                // so it does not send one rejected request for each game.
                if status == 429, let until = Self.allowanceReturnDate(data) {
                    let days = max(1, Int(until.timeIntervalSinceNow / 86_400))
                    await MetadataRateLimiter.shared.block(
                        id,
                        reason: .allowance,
                        until: until,
                        detail: "The monthly allowance is gone. It comes back in \(days) days, on \(until.formatted(date: .abbreviated, time: .shortened)).")
                    MetadataLog.info(id, "Answer 429: the monthly allowance is gone. The app sends no more requests to the source.")
                    return nil
                }
                await MetadataRateLimiter.shared.noteFailure(id, status: status)
                MetadataLog.info(id, "Answer \(status): \(body)")
                return nil
            }
            guard (200..<300).contains(status) else {
                await MetadataRateLimiter.shared.noteFailure(id, status: status)
                MetadataLog.info(id, "The server rejected the request with \(status): \(body)")
                return nil
            }
            await MetadataRateLimiter.shared.noteSuccess(id)

            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let payload = json["data"] as? [String: Any],
                  let games = payload["games"] as? [[String: Any]]
            else {
                MetadataLog.info(id, "The answer has no game for '\(name)'. Body: \(body)")
                return nil
            }
            // The answer can hold a game of another series. The app must not
            // write the data of another game.
            guard let game = Self.game(in: games, withName: name) else {
                MetadataLog.info(id, "The answer has no game with the name '\(name)'. The app writes nothing.")
                return nil
            }
            return Self.patch(from: game)
        } catch {
            await MetadataRateLimiter.shared.noteFailure(id)
            MetadataLog.info(id, "The request failed: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Platform list

    /// Reads the list of platforms once. The list gives the number of each
    /// system.
    private func loadPlatformMapIfNeeded() async {
        guard !platformMapLoaded else { return }
        platformMapLoaded = true

        guard case .ok = await MetadataRateLimiter.shared.acquire(id) else { return }
        var components = URLComponents(string: "https://api.thegamesdb.net/v1/Platforms")!
        components.queryItems = [URLQueryItem(name: "apikey", value: MetadataCredentials.theGamesDBKey)]
        guard let url = components.url else { return }

        MetadataLog.info(id, "Read the platform list.")
        guard let (data, response) = try? await URLSession.shared.data(from: url) else {
            await MetadataRateLimiter.shared.noteFailure(id)
            MetadataLog.info(id, "The platform list request failed.")
            return
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 429, let until = Self.allowanceReturnDate(data) {
            let days = max(1, Int(until.timeIntervalSinceNow / 86_400))
            await MetadataRateLimiter.shared.block(
                id,
                reason: .allowance,
                until: until,
                detail: "The monthly allowance is gone. It comes back in \(days) days, on \(until.formatted(date: .abbreviated, time: .shortened)).")
            MetadataLog.info(id, "Answer 429: the monthly allowance is gone. The app sends no more requests to the source.")
            return
        }
        guard (200..<300).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = json["data"] as? [String: Any],
              let platforms = payload["platforms"] as? [String: Any]
        else {
            await MetadataRateLimiter.shared.noteFailure(id)
            MetadataLog.info(id, "The platform list is not available (\(status)): \(MetadataLog.body(data))")
            return
        }
        await MetadataRateLimiter.shared.noteSuccess(id)
        MetadataLog.info(id, "The platform list holds \(platforms.count) platforms.")

        var names: [String: Int] = [:]
        for (_, item) in platforms {
            guard let item = item as? [String: Any],
                  let identifier = item["id"] as? Int,
                  let name = item["name"] as? String else { continue }
            names[Self.normalize(name)] = identifier
        }

        for (systemID, candidates) in Self.platformNames {
            for candidate in candidates {
                if let identifier = names[Self.normalize(candidate)] {
                    platformMap[systemID] = identifier
                    break
                }
            }
        }
    }

    /// The time when the monthly allowance of the service comes back.
    ///
    /// The service sends the number of seconds in the answer of a `429`. The
    /// value is nil when the answer does not say that the allowance is gone,
    /// so the caller only waits a short time.
    static func allowanceReturnDate(_ data: Data) -> Date? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let remaining = json["remaining_monthly_allowance"] as? Int, remaining > 0 {
            return nil
        }
        let seconds: Double?
        if let value = json["allowance_refresh_timer"] as? Double {
            seconds = value
        } else if let value = json["allowance_refresh_timer"] as? Int {
            seconds = Double(value)
        } else {
            seconds = nil
        }
        guard let seconds, seconds > 60 else { return nil }
        // The longest block that the app records is 45 days.
        return Date().addingTimeInterval(min(seconds, 45 * 86_400))
    }

    /// The names that the service may use for a system.
    static let platformNames: [String: [String]] = [
        "nes": ["Nintendo Entertainment System", "Nintendo Entertainment System (NES)"],
        "snes": ["Super Nintendo Entertainment System", "SNES"],
        "n64": ["Nintendo 64", "N64"],
        "gb": ["Nintendo Game Boy", "Game Boy"],
        "gbc": ["Nintendo Game Boy Color", "Game Boy Color"],
        "gba": ["Nintendo Game Boy Advance", "Game Boy Advance"],
        "nds": ["Nintendo DS", "Nintendo DS (NDS)"],
        "3ds": ["Nintendo 3DS", "Nintendo 3DS (3DS)"],
        "genesis": ["Sega Genesis", "Sega Mega Drive/Genesis", "Genesis"],
        "megadrive": ["Sega Genesis", "Sega Mega Drive/Genesis"],
        "sms": ["Sega Master System", "Master System"],
        "gamegear": ["Sega Game Gear", "Game Gear"],
        "saturn": ["Sega Saturn", "Saturn"],
        "dreamcast": ["Sega Dreamcast", "Dreamcast"],
        "sega32x": ["Sega 32X", "32X"],
        "segacd": ["Sega CD", "Mega-CD"],
        "psx": ["Sony PlayStation", "PlayStation"],
        "ps2": ["Sony PlayStation 2", "PlayStation 2"],
        "ps3": ["Sony PlayStation 3", "PlayStation 3"],
        "psp": ["Sony PlayStation Portable", "PlayStation Portable"],
        "psvita": ["Sony PlayStation Vita", "PlayStation Vita"],
        "gc": ["Nintendo GameCube", "GameCube"],
        "gamecube": ["Nintendo GameCube", "GameCube"],
        "wii": ["Nintendo Wii", "Wii"],
        "wiiu": ["Nintendo Wii U", "Wii U"],
        "switch": ["Nintendo Switch", "Switch"],
        "xbox": ["Microsoft Xbox", "Xbox"],
        "xbox360": ["Microsoft Xbox 360", "Xbox 360"],
        "atari2600": ["Atari 2600", "Atari Video Computer System"],
        "atari5200": ["Atari 5200"],
        "atari7800": ["Atari 7800", "Atari 7800 Pro"],
        "lynx": ["Atari Lynx", "Lynx"],
        "jaguar": ["Atari Jaguar", "Jaguar"],
        "mame": ["Arcade", "Arcade"],
        "fba": ["Arcade", "Arcade"],
        "neogeo": ["SNK Neo Geo", "Neo Geo"],
        "ngp": ["SNK Neo Geo Pocket", "Neo Geo Pocket"],
        "ngpc": ["SNK Neo Geo Pocket Color", "Neo Geo Pocket Color"],
        "wonderswan": ["Bandai WonderSwan", "WonderSwan"],
        "wswanc": ["Bandai WonderSwan Color", "WonderSwan Color"],
        "pce": ["NEC PC Engine", "PC Engine"],
        "pcfx": ["NEC PC-FX", "PC-FX"],
        "coleco": ["ColecoVision", "Coleco Vision"]
    ]

    /// The name of a platform with only letters and numbers.
    static func normalize(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    // MARK: - Mapping

    /// Picks the game of the answer with the same name as the game of the
    /// library.
    ///
    /// The service answers with a list of games. The first game of the list
    /// can be a game of another series. The app must not write the data of
    /// another game.
    static func game(in games: [[String: Any]], withName name: String) -> [String: Any]? {
        let key = matchKey(name)
        guard !key.isEmpty else { return nil }
        for game in games {
            guard let title = game["game_title"] as? String else { continue }
            if matchKey(title) == key { return game }
        }
        return nil
    }

    /// The name of a game without the region tags, without the spaces, and
    /// without the accents.
    ///
    /// "Star Fox (USA)" and "Star Fox" give the same key. The key lets the
    /// app compare the name of the library with the name of the service.
    static func matchKey(_ name: String) -> String {
        let withoutTags = name.replacingOccurrences(
            of: "\\s*[\\(\\[][^\\)\\]]*[\\)\\]]",
            with: "",
            options: .regularExpression
        )
        return withoutTags
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
    }

    /// Builds a patch from the game of the service.
    static func patch(from game: [String: Any]) -> MetadataPatch {
        var patch = MetadataPatch()

        if let genres = game["genres"] as? [[String: Any]] {
            let names = genres.compactMap { $0["name"] as? String }.filter { !$0.isEmpty }
            if !names.isEmpty {
                patch.genre = names.joined(separator: "; ")
                if names.count > 1 {
                    patch.subgenres = names.dropFirst().joined(separator: "; ")
                }
            }
        }
        if let players = game["players"] as? Int, players > 0 {
            patch.players = players
        }
        if let overview = game["overview"] as? String {
            patch.description = overview
        }
        if let coop = game["coop"] as? String {
            patch.cooperative = (coop.lowercased() == "yes")
        } else if let coop = game["coop"] as? Bool {
            patch.cooperative = coop
        }
        if let releaseDate = game["release_date"] as? String, !releaseDate.isEmpty {
            patch.releaseDate = releaseDate
            patch.year = String(releaseDate.prefix(4))
        }
        if let rating = game["rating"] as? String, !rating.isEmpty {
            patch.esrb = rating
        }
        if let developers = game["developers"] as? [[String: Any]] {
            patch.developer = developers.compactMap { $0["name"] as? String }.first
        }
        if let publishers = game["publishers"] as? [[String: Any]] {
            patch.publisher = publishers.compactMap { $0["name"] as? String }.first
        }

        return patch
    }
}
