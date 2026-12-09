import Foundation

/// Reads the metadata of a game from ScreenScraper.
///
/// The service needs a member account. The provider uses the account of the
/// metadata page. It falls back to the account of the Box Art service. The
/// provider sends one request per game and waits for the rate limiter before
/// every request.
@MainActor
final class ScreenScraperMetadataProvider: MetadataProvider {
    static let shared = ScreenScraperMetadataProvider()

    let id = MetadataSourceID.screenScraper

    var isConfigured: Bool {
        MetadataCredentials.hasScreenScraperCredentials
    }

    private init() {}

    func fetch(for rom: ROM) async -> MetadataPatch? {
        guard isConfigured else { return nil }
        guard let info = await fetchGameInfo(for: rom) else { return nil }
        return Self.patch(from: info)
    }

    // MARK: - Request

    /// Reads the game from the service.
    ///
    /// The method first tries the CRC of the file. It then tries the name of
    /// the game.
    func fetchGameInfo(for rom: ROM) async -> ScreenScraperGameInfo? {
        let systemID = Self.systemID(for: rom.systemID ?? "")
        guard systemID > 0 else { return nil }

        if let crc = rom.crc32, !crc.isEmpty {
            if let info = await request(systemID: systemID, query: [("crc", crc)]) {
                return info
            }
        }

        let name = rom.metadata?.title ?? rom.displayName
        guard !name.isEmpty else { return nil }
        return await request(systemID: systemID, query: [("romnom", name)])
    }

    /// Sends one request to the service and reads the game.
    private func request(systemID: Int, query: [(String, String)]) async -> ScreenScraperGameInfo? {
        guard await MetadataRateLimiter.shared.acquire(id) else { return nil }

        var components = URLComponents(string: "https://api.screenscraper.fr/api2/jeuInfos.php")!
        var items = [
            URLQueryItem(name: "devid", value: "truchiemu"),
            URLQueryItem(name: "devpassword", value: "truchiemu_dev"),
            URLQueryItem(name: "softname", value: "TruchiEmu"),
            URLQueryItem(name: "output", value: "json"),
            URLQueryItem(name: "systemeid", value: String(systemID))
        ]
        if let account = MetadataCredentials.screenScraperAccount {
            items.append(URLQueryItem(name: "ssid", value: account.username))
            items.append(URLQueryItem(name: "sspassword", value: account.password))
        }
        for (name, value) in query {
            items.append(URLQueryItem(name: name, value: value))
        }
        components.queryItems = items

        guard let url = components.url else {
            await MetadataRateLimiter.shared.noteFailure(id)
            return nil
        }

        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0

            // The service sends 429 when too many threads run at the same time.
            // It sends 430 and 431 when the daily allowance is gone.
            if status == 429 || status == 430 || status == 431 {
                await MetadataRateLimiter.shared.noteFailure(id, status: status)
                #if LOG_DEBUG
                LoggerService.debug(category: "MetadataSS", "ScreenScraper answer \(status). The run stops for today.")
                #endif
                return nil
            }
            guard (200..<300).contains(status) else {
                await MetadataRateLimiter.shared.noteFailure(id, status: status)
                return nil
            }
            await MetadataRateLimiter.shared.noteSuccess(id)

            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let response = json["response"] as? [String: Any],
                  let jeu = response["jeu"] as? [String: Any]
            else { return nil }
            return ScreenScraperGameInfo(json: jeu)
        } catch {
            await MetadataRateLimiter.shared.noteFailure(id)
            return nil
        }
    }

    // MARK: - Mapping

    /// Builds a patch from the game of the service.
    static func patch(from info: ScreenScraperGameInfo) -> MetadataPatch {
        var patch = MetadataPatch()

        // The first genre is the main genre. The other genres are the fine
        // words under it.
        let genres = info.genres
        if !genres.isEmpty {
            patch.genre = genres.joined(separator: "; ")
            if genres.count > 1 {
                patch.subgenres = genres.dropFirst().joined(separator: "; ")
            }
        }

        if let family = info.familles.first {
            patch.series = family
        }

        var tags: [String] = []
        tags.append(contentsOf: info.modes)
        tags.append(contentsOf: info.themes)
        if !tags.isEmpty {
            patch.tags = tags.joined(separator: "; ")
        }

        if let players = info.players {
            patch.players = players
        }
        if let note = info.note {
            // The service gives the note on a scale of 20. The app uses 10.
            patch.rating = note / 2.0
        }
        if let date = info.releaseDate {
            patch.releaseDate = date
            patch.year = String(date.prefix(4))
        }
        if let classification = info.classification {
            patch.esrb = classification
        }
        if let synopsis = info.synopsis {
            patch.description = synopsis
        }
        patch.developer = info.developer
        patch.publisher = info.publisher

        return patch
    }

    // MARK: - System ID

    /// The number that the service uses for a system.
    static func systemID(for id: String) -> Int {
        let map: [String: Int] = [
            "nes": 3, "snes": 4, "n64": 14, "gba": 12, "gb": 9, "gbc": 10, "nds": 15,
            "genesis": 1, "sms": 2, "gamegear": 21, "saturn": 22, "dreamcast": 23,
            "psx": 57, "ps2": 58, "psp": 61, "mame": 75, "fba": 75,
            "atari2600": 26, "atari5200": 66, "atari7800": 41, "lynx": 28,
            "ngp": 25, "pce": 31, "pcfx": 72
        ]
        return map[id] ?? 0
    }
}

// MARK: - The game of ScreenScraper

/// The values of a game that the service sent.
struct ScreenScraperGameInfo {
    var genres: [String] = []
    var familles: [String] = []
    var modes: [String] = []
    var themes: [String] = []
    var players: Int?
    var note: Double?
    var releaseDate: String?
    var classification: String?
    var synopsis: String?
    var developer: String?
    var publisher: String?

    init(json: [String: Any]) {
        genres = Self.names(from: json["genres"])
        familles = Self.names(from: json["familles"])
        modes = Self.names(from: json["modes"])
        themes = Self.names(from: json["themes"])

        if let text = Self.text(from: json["joueurs"]) {
            players = Self.playerCount(from: text)
        }
        if let text = Self.text(from: json["note"]), let value = Double(text.replacingOccurrences(of: ",", with: ".")) {
            note = value
        }
        if let dates = json["dates"] as? [[String: Any]] {
            releaseDate = dates.compactMap { $0["date"] as? String }
                .first { $0.count >= 4 }
        }
        if let classifications = json["classifications"] as? [[String: Any]] {
            classification = classifications.compactMap { item -> String? in
                let type = item["type"] as? String
                let text = item["text"] as? String
                guard let text, !text.isEmpty else { return nil }
                return type.map { "\($0): \(text)" } ?? text
            }.first
        }
        if let synopsis = json["synopsis"] as? [[String: Any]] {
            self.synopsis = Self.preferredText(from: synopsis)
        }
        developer = Self.text(from: json["developpeur"])
        publisher = Self.text(from: json["editeur"])
    }

    /// The names of a list of groups. The service sends the names in several
    /// languages. The method takes the English name when it has one.
    static func names(from value: Any?) -> [String] {
        guard let items = value as? [[String: Any]] else { return [] }
        var result: [String] = []
        for item in items {
            let name = (item["noms"] as? [[String: Any]]).flatMap { preferredText(from: $0) }
                ?? (item["nomcourt"] as? String)
                ?? (item["text"] as? String)
            guard let name, !name.isEmpty else { continue }
            if !result.contains(name) { result.append(name) }
        }
        return result
    }

    /// The text of a value. The service sends the value in an object.
    static func text(from value: Any?) -> String? {
        if let object = value as? [String: Any] {
            return (object["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let string = value as? String {
            return string.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    /// The text of a list of localized values.
    static func preferredText(from items: [[String: Any]]) -> String? {
        let english = items.first { ($0["langue"] as? String) == "en" }
        if let text = english?["text"] as? String, !text.isEmpty { return text }
        for item in items {
            if let text = item["text"] as? String, !text.isEmpty { return text }
        }
        return nil
    }

    /// The number of players. The service sends a range, such as "1-4".
    static func playerCount(from text: String) -> Int? {
        let numbers = text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard let last = numbers.last else { return nil }
        return last
    }
}
