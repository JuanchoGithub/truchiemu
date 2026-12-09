import Foundation

/// The values that one metadata source found for one game.
///
/// A patch holds only the values that the source knows. A value that is nil
/// means that the source did not find it. The merge service writes a value
/// only when the game does not have it yet, or when the source has a higher
/// priority than the source that wrote the current value.
struct MetadataPatch: Sendable {
    var genre: String?
    var subgenres: String?
    var series: String?
    var tags: String?
    var developer: String?
    var publisher: String?
    var year: String?
    var releaseDate: String?
    var players: Int?
    var rating: Double?
    var esrb: String?
    var cooperative: Bool?
    var description: String?
    var similarGameIDs: [Int]?
    /// The ID of the game in IGDB. The value lets the app match the games
    /// that IGDB says are similar.
    var igdbGameID: Int?

    init(
        genre: String? = nil,
        subgenres: String? = nil,
        series: String? = nil,
        tags: String? = nil,
        developer: String? = nil,
        publisher: String? = nil,
        year: String? = nil,
        releaseDate: String? = nil,
        players: Int? = nil,
        rating: Double? = nil,
        esrb: String? = nil,
        cooperative: Bool? = nil,
        description: String? = nil,
        similarGameIDs: [Int]? = nil,
        igdbGameID: Int? = nil
    ) {
        self.genre = genre
        self.subgenres = subgenres
        self.series = series
        self.tags = tags
        self.developer = developer
        self.publisher = publisher
        self.year = year
        self.releaseDate = releaseDate
        self.players = players
        self.rating = rating
        self.esrb = esrb
        self.cooperative = cooperative
        self.description = description
        self.similarGameIDs = similarGameIDs
        self.igdbGameID = igdbGameID
    }

    /// True when the patch holds no value.
    var isEmpty: Bool {
        genre == nil && subgenres == nil && series == nil && tags == nil &&
        developer == nil && publisher == nil && year == nil && releaseDate == nil &&
        players == nil && rating == nil && esrb == nil && cooperative == nil &&
        description == nil && similarGameIDs == nil && igdbGameID == nil
    }
}
