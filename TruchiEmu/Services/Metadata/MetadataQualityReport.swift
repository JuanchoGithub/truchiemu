import Foundation

/// The coverage of the metadata fields over the library.
///
/// The report shows how many games have a value for each field. The user can
/// see which source gives the best result.
struct MetadataQualityReport {
    var totalGames = 0
    var withGenre = 0
    var withSubgenre = 0
    var withSeries = 0
    var withYear = 0
    var withPlayers = 0
    var withRating = 0
    var withESRB = 0
    var withTags = 0
    var withReleaseDate = 0
    /// The number of games that each source wrote the genre for.
    var genreBySource: [String: Int] = [:]

    /// The number of games that have a value for the field.
    func coverage(_ value: Int) -> Double {
        guard totalGames > 0 else { return 0 }
        return Double(value) / Double(totalGames)
    }

    /// Reads the report from the library.
    @MainActor
    static func build(from roms: [ROM]) -> MetadataQualityReport {
        var report = MetadataQualityReport()
        report.totalGames = roms.count

        for rom in roms {
            guard let metadata = rom.metadata else { continue }
            if !(metadata.genre?.isEmpty ?? true) { report.withGenre += 1 }
            if !(metadata.subgenres?.isEmpty ?? true) { report.withSubgenre += 1 }
            if !(metadata.series?.isEmpty ?? true) { report.withSeries += 1 }
            if !(metadata.year?.isEmpty ?? true) { report.withYear += 1 }
            if !(metadata.esrbRating?.isEmpty ?? true) { report.withESRB += 1 }
            if !(metadata.tags?.isEmpty ?? true) { report.withTags += 1 }
            if !(metadata.releaseDate?.isEmpty ?? true) { report.withReleaseDate += 1 }
            if metadata.players > 1 { report.withPlayers += 1 }
            if metadata.rating != nil { report.withRating += 1 }

            if let source = MetadataMergeService.source(of: MetadataMergeService.Field.genre, in: rom) {
                report.genreBySource[source.rawValue, default: 0] += 1
            }
        }

        return report
    }
}
