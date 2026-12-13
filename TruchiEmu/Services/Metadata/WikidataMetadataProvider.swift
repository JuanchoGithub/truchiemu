import Foundation

/// Reads the metadata of a game from Wikidata.
///
/// The service is free and needs no key. The provider sends one request to
/// find the game, one request to read the game, and one request to read the
/// names of the items that the game names. The provider waits for the rate
/// limiter before every request.
@MainActor
final class WikidataMetadataProvider: MetadataProvider {
    static let shared = WikidataMetadataProvider()

    let id = MetadataSourceID.wikidata

    var isConfigured: Bool { true }

    private init() {}

    func fetch(for rom: ROM) async -> MetadataPatch? {
        let name = rom.metadata?.title ?? rom.displayName
        guard !name.isEmpty else {
            MetadataLog.info(id, "The game has no name. The source sends no request.")
            return nil
        }
        guard let entityID = await search(name: name) else { return nil }
        guard let entity = await readEntity(entityID: entityID) else { return nil }

        // The item must be a video game. The item Q7889 is the video game.
        guard entity.isVideoGame else {
            MetadataLog.info(id, "The item \(entityID) of '\(name)' is not a video game.")
            return nil
        }

        // The names of the items that the game names.
        var referenced = entity.referencedIDs
        referenced.append(contentsOf: entity.genreIDs)
        let labels = await readLabels(for: referenced)

        var patch = MetadataPatch()
        let genres = entity.genreIDs.compactMap { labels[$0] }
        if !genres.isEmpty {
            patch.genre = genres.joined(separator: "; ")
            if genres.count > 1 {
                patch.subgenres = genres.dropFirst().joined(separator: "; ")
            }
        }
        if let series = entity.seriesIDs.first, let name = labels[series] {
            patch.series = name
        }
        if let developer = entity.developerIDs.first, let name = labels[developer] {
            patch.developer = name
        }
        if let publisher = entity.publisherIDs.first, let name = labels[publisher] {
            patch.publisher = name
        }
        if let releaseDate = entity.releaseDate {
            patch.releaseDate = releaseDate
            patch.year = String(releaseDate.prefix(4))
        }

        return patch.isEmpty ? nil : patch
    }

    // MARK: - Requests

    /// Finds the item of the game.
    private func search(name: String) async -> String? {
        guard case .ok = await MetadataRateLimiter.shared.acquire(id) else {
            MetadataLog.info(id, "The source sends no request. The allowance is gone, the source is blocked, or the run is stopped.")
            return nil
        }
        var components = URLComponents(string: "https://www.wikidata.org/w/api.php")!
        components.queryItems = [
            URLQueryItem(name: "action", value: "wbsearchentities"),
            URLQueryItem(name: "search", value: name),
            URLQueryItem(name: "language", value: "en"),
            URLQueryItem(name: "uselang", value: "en"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "limit", value: "5"),
            URLQueryItem(name: "type", value: "item")
        ]
        guard let url = components.url else {
            await MetadataRateLimiter.shared.noteFailure(id)
            MetadataLog.info(id, "The app could not build the request URL.")
            return nil
        }

        MetadataLog.debug(id, "Search the item of '\(name)'.")
        guard let (data, response) = try? await URLSession.shared.data(for: Self.request(url)) else {
            await MetadataRateLimiter.shared.noteFailure(id)
            MetadataLog.info(id, "The search request failed.")
            return nil
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["search"] as? [[String: Any]],
              let first = results.first,
              let identifier = first["id"] as? String
        else {
            await MetadataRateLimiter.shared.noteFailure(id)
            MetadataLog.info(id, "The search returned no item (\(status)): \(MetadataLog.body(data))")
            return nil
        }
        await MetadataRateLimiter.shared.noteSuccess(id)
        return identifier
    }

    /// Reads the item of the game.
    private func readEntity(entityID: String) async -> WikidataEntity? {
        guard case .ok = await MetadataRateLimiter.shared.acquire(id) else { return nil }
        let urlString = "https://www.wikidata.org/wiki/Special:EntityData/\(entityID).json"
        guard let url = URL(string: urlString) else {
            await MetadataRateLimiter.shared.noteFailure(id)
            return nil
        }

        MetadataLog.debug(id, "Read the item \(entityID).")
        guard let (data, response) = try? await URLSession.shared.data(for: Self.request(url)) else {
            await MetadataRateLimiter.shared.noteFailure(id)
            MetadataLog.info(id, "The item request failed for \(entityID).")
            return nil
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entities = json["entities"] as? [String: Any],
              let entity = entities[entityID] as? [String: Any]
        else {
            await MetadataRateLimiter.shared.noteFailure(id)
            MetadataLog.info(id, "The item \(entityID) is not available (\(status)): \(MetadataLog.body(data))")
            return nil
        }
        await MetadataRateLimiter.shared.noteSuccess(id)
        return WikidataEntity(json: entity)
    }

    /// Reads the names of a list of items. The service reads many items in
    /// one request.
    private func readLabels(for ids: [String]) async -> [String: String] {
        let unique = Array(Set(ids)).filter { !$0.isEmpty }
        guard !unique.isEmpty else { return [:] }
        guard case .ok = await MetadataRateLimiter.shared.acquire(id) else { return [:] }

        var components = URLComponents(string: "https://www.wikidata.org/w/api.php")!
        components.queryItems = [
            URLQueryItem(name: "action", value: "wbgetentities"),
            URLQueryItem(name: "ids", value: unique.joined(separator: "|")),
            URLQueryItem(name: "props", value: "labels"),
            URLQueryItem(name: "languages", value: "en"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = components.url else {
            await MetadataRateLimiter.shared.noteFailure(id)
            return [:]
        }

        MetadataLog.debug(id, "Read the names of \(unique.count) items.")
        guard let (data, response) = try? await URLSession.shared.data(for: Self.request(url)) else {
            await MetadataRateLimiter.shared.noteFailure(id)
            MetadataLog.info(id, "The names request failed.")
            return [:]
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entities = json["entities"] as? [String: Any]
        else {
            await MetadataRateLimiter.shared.noteFailure(id)
            MetadataLog.info(id, "The names are not available (\(status)): \(MetadataLog.body(data))")
            return [:]
        }
        await MetadataRateLimiter.shared.noteSuccess(id)

        var result: [String: String] = [:]
        for (identifier, item) in entities {
            guard let item = item as? [String: Any] else { continue }
            let labels = item["labels"] as? [String: Any] ?? [:]
            if let english = labels["en"] as? [String: Any], let value = english["value"] as? String {
                result[identifier] = value
                continue
            }
            for (_, label) in labels {
                if let label = label as? [String: Any], let value = label["value"] as? String {
                    result[identifier] = value
                    break
                }
            }
        }
        return result
    }

    /// The request with the user agent that the service needs.
    private static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("TruchiEmu/1.0 (macOS; https://github.com/JuanchoGithub/truchiemu)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30
        return request
    }
}

// MARK: - The item of Wikidata

/// The values of a game item that the service sent.
struct WikidataEntity {
    /// The item of a video game.
    static let videoGameItem = "Q7889"

    var genreIDs: [String] = []
    var seriesIDs: [String] = []
    var developerIDs: [String] = []
    var publisherIDs: [String] = []
    var releaseDate: String?
    var isVideoGame: Bool = false

    init(json: [String: Any]) {
        let claims = json["claims"] as? [String: Any] ?? [:]

        // P136 is the genre.
        genreIDs = Self.ids(in: claims["P136"])
        // P179 is the series.
        seriesIDs = Self.ids(in: claims["P179"])
        // P178 is the developer.
        developerIDs = Self.ids(in: claims["P178"])
        // P123 is the publisher.
        publisherIDs = Self.ids(in: claims["P123"])
        // P577 is the date of publication.
        releaseDate = Self.date(in: claims["P577"])
        // P31 is the type of the item.
        isVideoGame = Self.ids(in: claims["P31"]).contains(Self.videoGameItem)
    }

    /// All items that the game names.
    var referencedIDs: [String] {
        genreIDs + seriesIDs + developerIDs + publisherIDs
    }

    /// The items of the claims.
    static func ids(in claim: Any?) -> [String] {
        guard let items = claim as? [[String: Any]] else { return [] }
        var result: [String] = []
        for item in items {
            guard let value = item["mainsnak"] as? [String: Any],
                  let data = value["datavalue"] as? [String: Any],
                  let id = data["value"] as? [String: Any],
                  let identifier = id["id"] as? String else { continue }
            result.append(identifier)
        }
        return result
    }

    /// The date of the claims. The date uses the ISO format.
    static func date(in claim: Any?) -> String? {
        guard let items = claim as? [[String: Any]] else { return nil }
        for item in items {
            guard let value = item["mainsnak"] as? [String: Any],
                  let data = value["datavalue"] as? [String: Any],
                  let time = data["value"] as? [String: Any],
                  let text = time["time"] as? String else { continue }
            // The value looks like "+1998-03-31T00:00:00Z".
            let trimmed = text.replacingOccurrences(of: "+", with: "")
            let datePart = trimmed.split(separator: "T").first
            if let datePart, datePart.count >= 10 { return String(datePart.prefix(10)) }
            if let datePart, datePart.count == 4 { return String(datePart) }
        }
        return nil
    }
}
