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
        guard isConfigured else {
            MetadataLog.info(id, "ScreenScraper has no account. The source is off.")
            return nil
        }
        guard let info = await fetchGameInfo(for: rom) else {
            MetadataLog.info(id, "No game found for '\(rom.displayName)'.")
            return nil
        }
        let patch = Self.patch(from: info)
        MetadataLog.info(id, "Game '\(rom.displayName)': \(Self.describe(patch))")
        return patch
    }

    // MARK: - Request

    /// Reads the game from the service.
    ///
    /// The method first tries the CRC of the file. It then tries the name of
    /// the game.
    func fetchGameInfo(for rom: ROM) async -> ScreenScraperGameInfo? {
        let systemID = ScreenScraperAPI.systemID(for: rom.systemID ?? "")
        guard systemID > 0 else {
            MetadataLog.info(id, "No ScreenScraper system number for '\(rom.systemID ?? "")'.")
            return nil
        }

        if let crc = rom.crc32, !crc.isEmpty {
            MetadataLog.debug(id, "Try the CRC \(crc) on system \(systemID).")
            if let info = await request(systemID: systemID, query: [("crc", crc)]) {
                return info
            }
        }

        let name = rom.metadata?.title ?? rom.displayName
        guard !name.isEmpty else {
            MetadataLog.info(id, "The game has no name. The source sends no request.")
            return nil
        }
        MetadataLog.debug(id, "Try the name '\(name)' on system \(systemID).")
        return await request(systemID: systemID, query: [("romnom", name)])
    }

    /// Sends one request to the service and reads the game.
    private func request(systemID: Int, query: [(String, String)]) async -> ScreenScraperGameInfo? {
        guard case .ok = await MetadataRateLimiter.shared.acquire(id) else {
            MetadataLog.info(id, "The source sends no request. The allowance is gone, the source is blocked, or the run is stopped.")
            return nil
        }

        var items = [URLQueryItem(name: "systemeid", value: String(systemID))]
        if let account = MetadataCredentials.screenScraperAccount {
            items.append(contentsOf: ScreenScraperAPI.userItems(
                username: account.username,
                password: account.password
            ))
        } else {
            MetadataLog.info(id, "The app has no ScreenScraper account. The request is anonymous.")
        }
        for (name, value) in query {
            items.append(URLQueryItem(name: name, value: value))
        }

        guard let url = ScreenScraperAPI.url(endpoint: "jeuInfos.php", query: items) else {
            await MetadataRateLimiter.shared.noteFailure(id)
            MetadataLog.info(id, "The app could not build the request URL.")
            return nil
        }

        MetadataLog.info(id, "GET \(MetadataLog.url(url))")
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let body = MetadataLog.body(data)
            MetadataLog.debug(id, "Answer \(status): \(body)")

            // The service sends 429 when too many threads run at the same time.
            // It sends 430 and 431 when the daily allowance is gone.
            if status == 429 || status == 430 || status == 431 {
                await MetadataRateLimiter.shared.noteFailure(id, status: status)
                MetadataLog.info(id, "Answer \(status): \(body). The run stops for today.")
                return nil
            }
            guard (200..<300).contains(status) else {
                await MetadataRateLimiter.shared.noteFailure(id, status: status)
                MetadataLog.info(id, "The server rejected the request with \(status): \(body)")
                return nil
            }
            await MetadataRateLimiter.shared.noteSuccess(id)

            if let error = ScreenScraperAPI.errorText(in: data) {
                MetadataLog.info(id, "ScreenScraper sent an error answer instead of JSON: \(error)")
                return nil
            }

            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let answer = json["response"] as? [String: Any],
                  let jeu = answer["jeu"] as? [String: Any]
            else {
                MetadataLog.info(id, "The answer has no game. Body: \(body)")
                return nil
            }
            return ScreenScraperGameInfo(json: jeu)
        } catch {
            await MetadataRateLimiter.shared.noteFailure(id)
            MetadataLog.info(id, "The request failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// The values of a patch as a short text for the log.
    static func describe(_ patch: MetadataPatch) -> String {
        var parts: [String] = []
        if let genre = patch.genre { parts.append("genre=\(genre)") }
        if let series = patch.series { parts.append("series=\(series)") }
        if let developer = patch.developer { parts.append("developer=\(developer)") }
        if let publisher = patch.publisher { parts.append("publisher=\(publisher)") }
        if let year = patch.year { parts.append("year=\(year)") }
        if let players = patch.players { parts.append("players=\(players)") }
        if let rating = patch.rating { parts.append("rating=\(rating)") }
        return parts.isEmpty ? "no values" : parts.joined(separator: ", ")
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
