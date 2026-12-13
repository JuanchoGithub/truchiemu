import Foundation

/// Writes the values of a metadata source into a game record.
///
/// The service keeps the source of every value. A value from a source with a
/// low priority is never written over a value from a source with a high
/// priority. A value that no source wrote yet is always filled.
enum MetadataMergeService {

    /// The names of the fields that the service tracks. The name is the key in
    /// `ROMMetadata.metadataSources`.
    enum Field {
        static let genre = "genre"
        static let subgenres = "subgenres"
        static let series = "series"
        static let tags = "tags"
        static let developer = "developer"
        static let publisher = "publisher"
        static let year = "year"
        static let releaseDate = "releaseDate"
        static let players = "players"
        static let rating = "rating"
        static let esrb = "esrb"
        static let cooperative = "cooperative"
        static let description = "description"
        static let similarGameIDs = "similarGameIDs"
    }

    /// The fields that a source can fill.
    ///
    /// The run asks a source only about these fields. A field that the source
    /// never fills must not keep the source in the run for every game. The
    /// list must match the fields that the provider writes.
    static func fields(of source: MetadataSourceID) -> [String] {
        switch source {
        case .screenScraper:
            return [Field.genre, Field.subgenres, Field.series, Field.tags,
                    Field.developer, Field.publisher, Field.year, Field.releaseDate,
                    Field.players, Field.rating, Field.esrb, Field.description]
        case .igdb:
            return [Field.genre, Field.subgenres, Field.series, Field.tags,
                    Field.developer, Field.publisher, Field.year, Field.releaseDate,
                    Field.rating, Field.description, Field.similarGameIDs]
        case .theGamesDB:
            return [Field.genre, Field.subgenres, Field.developer, Field.publisher,
                    Field.year, Field.releaseDate, Field.players, Field.esrb,
                    Field.cooperative, Field.description]
        case .mobyGames:
            return [Field.genre, Field.subgenres, Field.series, Field.year,
                    Field.releaseDate, Field.players, Field.rating, Field.description]
        case .retroAchievements:
            return [Field.genre, Field.subgenres, Field.developer, Field.publisher,
                    Field.year, Field.releaseDate]
        case .wikidata:
            return [Field.genre, Field.subgenres, Field.series, Field.developer,
                    Field.publisher, Field.year, Field.releaseDate]
        case .launchbox:
            return [Field.genre, Field.developer, Field.publisher, Field.year,
                    Field.releaseDate, Field.players, Field.rating, Field.esrb,
                    Field.cooperative, Field.description]
        case .libretro:
            return [Field.genre, Field.developer, Field.publisher, Field.players,
                    Field.year, Field.releaseDate]
        case .mame:
            return [Field.genre]
        }
    }

    /// True when the source can still add a value to the game.
    ///
    /// The method returns false when every field that the source can fill
    /// already holds a value of a source with the same or a higher priority.
    /// The caller then sends no request to the source.
    static func canAdd(_ source: MetadataSourceID, to rom: ROM) -> Bool {
        let meta = rom.metadata ?? ROMMetadata()
        let sources = meta.metadataSources ?? [:]
        for field in fields(of: source) {
            guard let current = sources[field].flatMap({ MetadataSourceID(rawValue: $0) }) else {
                // The field has no record. A value with no record comes from
                // an older build. The source may improve it.
                return true
            }
            if source.priority > current.priority { return true }
        }
        return false
    }

    /// Writes a patch into a game.
    ///
    /// The method returns a new game. The method does not save the game.
    ///
    /// - Parameters:
    ///   - patch: The values that the source found.
    ///   - source: The source that found the values.
    ///   - rom: The game to write into.
    ///   - overwrite: When true, a source with a high priority may replace a
    ///     value from a source with a low priority.
    static func apply(
        _ patch: MetadataPatch,
        from source: MetadataSourceID,
        to rom: ROM,
        overwrite: Bool = true
    ) -> ROM {
        guard !patch.isEmpty else { return rom }
        var updated = rom
        var meta = updated.metadata ?? ROMMetadata()
        var sources = meta.metadataSources ?? [:]

        // Genre and genre words go through the shared taxonomy. Every source
        // must use the same words.
        let genre = GameTaxonomy.canonicalGenre(from: patch.genre)
        let subgenres = GameTaxonomy.canonicalSubgenres(from: patch.subgenres)
        let tags = GameTaxonomy.canonicalTags(from: patch.tags)

        if let genre {
            write(genre, field: Field.genre, source: source, into: &meta, sources: &sources, overwrite: overwrite)
        }
        if let subgenres {
            write(subgenres, field: Field.subgenres, source: source, into: &meta, sources: &sources, overwrite: overwrite)
        }
        if let tags {
            write(tags, field: Field.tags, source: source, into: &meta, sources: &sources, overwrite: overwrite)
        }
        if let value = patch.series?.trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty {
            write(value, field: Field.series, source: source, into: &meta, sources: &sources, overwrite: overwrite)
        }
        if let value = patch.developer?.trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty {
            write(value, field: Field.developer, source: source, into: &meta, sources: &sources, overwrite: overwrite)
        }
        if let value = patch.publisher?.trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty {
            write(value, field: Field.publisher, source: source, into: &meta, sources: &sources, overwrite: overwrite)
        }
        if let value = patch.esrb?.trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty {
            write(value, field: Field.esrb, source: source, into: &meta, sources: &sources, overwrite: overwrite)
        }
        if let value = patch.description?.trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty {
            write(value, field: Field.description, source: source, into: &meta, sources: &sources, overwrite: overwrite)
        }

        // The release date gives the year when the source has no year.
        let releaseDate = patch.releaseDate?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let releaseDate, !releaseDate.isEmpty {
            write(releaseDate, field: Field.releaseDate, source: source, into: &meta, sources: &sources, overwrite: overwrite)
        }
        let year = patch.year?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? releaseDate.flatMap { Self.year(from: $0) }
        if let year, !year.isEmpty {
            write(year, field: Field.year, source: source, into: &meta, sources: &sources, overwrite: overwrite)
        }

        if let players = patch.players, players > 0 {
            write(players, field: Field.players, source: source, into: &meta, sources: &sources, overwrite: overwrite)
        }
        if let rating = patch.rating {
            write(rating, field: Field.rating, source: source, into: &meta, sources: &sources, overwrite: overwrite)
        }
        if let cooperative = patch.cooperative {
            write(cooperative, field: Field.cooperative, source: source, into: &meta, sources: &sources, overwrite: overwrite)
        }
        if let ids = patch.similarGameIDs, !ids.isEmpty {
            write(ids, field: Field.similarGameIDs, source: source, into: &meta, sources: &sources, overwrite: overwrite)
        }
        if let igdbGameID = patch.igdbGameID, igdbGameID > 0 {
            meta.igdbGameID = igdbGameID
        }

        meta.metadataSources = sources
        updated.metadata = meta
        return updated
    }

    /// The source that wrote a value of a game.
    static func source(of field: String, in rom: ROM) -> MetadataSourceID? {
        guard let name = rom.metadata?.metadataSources?[field] else { return nil }
        return MetadataSourceID(rawValue: name)
    }

    /// The year of a release date. The date uses the ISO format.
    static func year(from releaseDate: String) -> String? {
        let parts = releaseDate.split(separator: "-")
        guard let first = parts.first, first.count == 4 else { return nil }
        guard first.allSatisfy({ $0.isNumber }) else { return nil }
        return String(first)
    }

    // MARK: - Writing one field

    private static func write(
        _ value: String,
        field: String,
        source: MetadataSourceID,
        into meta: inout ROMMetadata,
        sources: inout [String: String],
        overwrite: Bool
    ) {
        guard mayWrite(field: field, source: source, meta: meta, sources: sources, overwrite: overwrite) else { return }
        meta.setStringValue(value, for: field)
        sources[field] = source.rawValue
    }

    private static func write(
        _ value: Int,
        field: String,
        source: MetadataSourceID,
        into meta: inout ROMMetadata,
        sources: inout [String: String],
        overwrite: Bool
    ) {
        guard mayWrite(field: field, source: source, meta: meta, sources: sources, overwrite: overwrite) else { return }
        meta.setIntValue(value, for: field)
        sources[field] = source.rawValue
    }

    private static func write(
        _ value: Double,
        field: String,
        source: MetadataSourceID,
        into meta: inout ROMMetadata,
        sources: inout [String: String],
        overwrite: Bool
    ) {
        guard mayWrite(field: field, source: source, meta: meta, sources: sources, overwrite: overwrite) else { return }
        meta.setDoubleValue(value, for: field)
        sources[field] = source.rawValue
    }

    private static func write(
        _ value: Bool,
        field: String,
        source: MetadataSourceID,
        into meta: inout ROMMetadata,
        sources: inout [String: String],
        overwrite: Bool
    ) {
        guard mayWrite(field: field, source: source, meta: meta, sources: sources, overwrite: overwrite) else { return }
        meta.setBoolValue(value, for: field)
        sources[field] = source.rawValue
    }

    private static func write(
        _ value: [Int],
        field: String,
        source: MetadataSourceID,
        into meta: inout ROMMetadata,
        sources: inout [String: String],
        overwrite: Bool
    ) {
        guard mayWrite(field: field, source: source, meta: meta, sources: sources, overwrite: overwrite) else { return }
        var map = meta.similarGameIDs ?? [:]
        map[source.rawValue] = value
        meta.similarGameIDs = map
        sources[field] = source.rawValue
    }

    /// True when the value of the field may be written.
    ///
    /// The rule is:
    /// - An empty field is always filled.
    /// - A field that a source with a low priority wrote is only replaced when
    ///   `overwrite` is true and the new source has a high priority.
    /// - A genre field that the same source wrote is always replaced. The genre
    ///   words come from the tables of `GameTaxonomy`. A change to a table must
    ///   repair the value that an older build wrote, and no other source can
    ///   replace that value.
    private static func mayWrite(
        field: String,
        source: MetadataSourceID,
        meta: ROMMetadata,
        sources: [String: String],
        overwrite: Bool
    ) -> Bool {
        guard isKnown(field: field, meta: meta, sources: sources) else { return true }
        guard overwrite else { return false }
        let current = sources[field].flatMap { MetadataSourceID(rawValue: $0) }
        if source == current, Self.isGenreField(field) { return true }
        return source.priority > (current?.priority ?? 0)
    }

    /// True for the fields that use the shared genre words.
    private static func isGenreField(_ field: String) -> Bool {
        field == Field.genre || field == Field.subgenres || field == Field.tags
    }

    /// True when the field already holds a value.
    private static func isKnown(field: String, meta: ROMMetadata, sources: [String: String]) -> Bool {
        if sources[field] != nil { return true }
        switch field {
        case Field.genre:
            return !(meta.genre?.isEmpty ?? true)
        case Field.subgenres:
            return !(meta.subgenres?.isEmpty ?? true)
        case Field.series:
            return !(meta.series?.isEmpty ?? true)
        case Field.tags:
            return !(meta.tags?.isEmpty ?? true)
        case Field.developer:
            return !(meta.developer?.isEmpty ?? true)
        case Field.publisher:
            return !(meta.publisher?.isEmpty ?? true)
        case Field.year:
            return !(meta.year?.isEmpty ?? true)
        case Field.releaseDate:
            return !(meta.releaseDate?.isEmpty ?? true)
        case Field.esrb:
            return !(meta.esrbRating?.isEmpty ?? true)
        case Field.description:
            return !(meta.description?.isEmpty ?? true)
        case Field.players:
            return meta.players > 1
        case Field.rating:
            return meta.rating != nil
        case Field.cooperative:
            return meta.cooperative
        case Field.similarGameIDs:
            return !(meta.similarGameIDs?.isEmpty ?? true)
        default:
            return false
        }
    }
}

// MARK: - Writing values into the metadata

private extension ROMMetadata {
    mutating func setStringValue(_ value: String, for field: String) {
        switch field {
        case MetadataMergeService.Field.genre: genre = value
        case MetadataMergeService.Field.subgenres: subgenres = value
        case MetadataMergeService.Field.series: series = value
        case MetadataMergeService.Field.tags: tags = value
        case MetadataMergeService.Field.developer: developer = value
        case MetadataMergeService.Field.publisher: publisher = value
        case MetadataMergeService.Field.year: year = value
        case MetadataMergeService.Field.releaseDate: releaseDate = value
        case MetadataMergeService.Field.esrb: esrbRating = value
        case MetadataMergeService.Field.description: description = value
        default: break
        }
    }

    mutating func setIntValue(_ value: Int, for field: String) {
        if field == MetadataMergeService.Field.players { players = value }
    }

    mutating func setDoubleValue(_ value: Double, for field: String) {
        if field == MetadataMergeService.Field.rating { rating = value }
    }

    mutating func setBoolValue(_ value: Bool, for field: String) {
        if field == MetadataMergeService.Field.cooperative { cooperative = value }
    }
}
