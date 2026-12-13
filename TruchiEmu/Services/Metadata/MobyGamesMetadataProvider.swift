import Foundation

/// Reads the metadata of a game from MobyGames.
///
/// The service needs an API key. The provider sends one request per game and
/// waits for the rate limiter before every request.
@MainActor
final class MobyGamesMetadataProvider: MetadataProvider {
    static let shared = MobyGamesMetadataProvider()

    let id = MetadataSourceID.mobyGames

    var isConfigured: Bool {
        MetadataCredentials.hasMobyGamesCredentials
    }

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

        var components = URLComponents(string: "https://api.mobygames.com/v1/games")!
        var items = [
            URLQueryItem(name: "api_key", value: MetadataCredentials.mobyGamesKey),
            URLQueryItem(name: "title", value: name)
        ]
        if let platform = Self.platformSlug(for: rom.systemID) {
            items.append(URLQueryItem(name: "platform", value: platform))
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
            if status == 429 || status == 401 || status == 403 {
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
                  let games = json["games"] as? [[String: Any]],
                  let game = games.first
            else {
                MetadataLog.info(id, "The answer has no game for '\(name)'. Body: \(body)")
                return nil
            }
            return Self.patch(from: game)
        } catch {
            await MetadataRateLimiter.shared.noteFailure(id)
            MetadataLog.info(id, "The request failed: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Mapping

    /// Builds a patch from the game of the service.
    static func patch(from game: [String: Any]) -> MetadataPatch {
        var patch = MetadataPatch()

        if let genres = game["genres"] as? [[String: Any]] {
            let names = genres.compactMap { $0["genre_name"] as? String }.filter { !$0.isEmpty }
            if !names.isEmpty {
                patch.genre = names.joined(separator: "; ")
                if names.count > 1 {
                    patch.subgenres = names.dropFirst().joined(separator: "; ")
                }
            }
        }
        if let description = game["description"] as? String {
            patch.description = description
        }
        if let releaseDate = game["release_date"] as? String, !releaseDate.isEmpty {
            patch.releaseDate = releaseDate
            patch.year = String(releaseDate.prefix(4))
        }
        if let group = game["game_group_name"] as? String, !group.isEmpty {
            patch.series = group
        }
        if let score = game["moby_score"] as? Double {
            // The service gives the score on a scale of 10.
            patch.rating = score
        }
        if let players = game["players"] as? Int, players > 0 {
            patch.players = players
        }

        return patch
    }

    // MARK: - Platform

    /// The name of the system in the service.
    static func platformSlug(for systemID: String?) -> String? {
        guard let systemID else { return nil }
        let map: [String: String] = [
            "nes": "nes", "snes": "snes", "n64": "n64", "gb": "gb", "gbc": "gbc",
            "gba": "gba", "nds": "nds", "3ds": "3ds", "genesis": "genesis",
            "megadrive": "genesis", "sms": "sms", "gamegear": "gamegear",
            "saturn": "saturn", "dreamcast": "dreamcast", "sega32x": "sega32x",
            "segacd": "segacd", "psx": "psx", "ps2": "ps2", "ps3": "ps3",
            "psp": "psp", "psvita": "psvita", "gc": "gc", "gamecube": "gc",
            "wii": "wii", "wiiu": "wiiu", "switch": "switch", "xbox": "xbox",
            "xbox360": "xbox360", "atari2600": "atari2600", "atari5200": "atari5200",
            "atari7800": "atari7800", "lynx": "lynx", "jaguar": "jaguar",
            "mame": "arcade", "fba": "arcade", "neogeo": "neogeo", "ngp": "ngp",
            "ngpc": "ngpc", "wonderswan": "ws", "wswanc": "wsc", "pce": "pcengine",
            "pcfx": "pcfx", "coleco": "coleco"
        ]
        return map[systemID]
    }
}
