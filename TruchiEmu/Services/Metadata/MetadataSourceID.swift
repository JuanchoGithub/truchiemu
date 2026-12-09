import Foundation

/// The metadata sources that can write values into a game record.
///
/// The raw value is the stable name of the source. The name is stored beside
/// each value in `ROMMetadata.metadataSources`, so the app always knows which
/// source wrote a value.
enum MetadataSourceID: String, CaseIterable, Identifiable, Codable {
    case launchbox
    case libretro
    case screenScraper
    case igdb
    case theGamesDB
    case mobyGames
    case wikidata
    case retroAchievements
    case mame

    var id: String { rawValue }

    /// The priority of the source. A higher number means a better source.
    /// The merge service keeps the value of the source with the highest
    /// priority. Two sources with the same priority keep the first value.
    var priority: Int {
        switch self {
        case .screenScraper: return 100
        case .igdb: return 95
        case .theGamesDB: return 90
        case .mobyGames: return 88
        case .retroAchievements: return 85
        case .wikidata: return 80
        case .launchbox: return 70
        case .libretro: return 60
        case .mame: return 50
        }
    }

    /// The name of the source for the user interface.
    var displayName: String {
        switch self {
        case .launchbox: return "LaunchBox GamesDB"
        case .libretro: return "Libretro Database"
        case .screenScraper: return "ScreenScraper"
        case .igdb: return "IGDB"
        case .theGamesDB: return "TheGamesDB"
        case .mobyGames: return "MobyGames"
        case .wikidata: return "Wikidata"
        case .retroAchievements: return "RetroAchievements"
        case .mame: return "Progetto-SNAPS"
        }
    }

    /// True when the source sends requests to a server. The local sources do
    /// not use the rate limiter.
    var usesNetwork: Bool {
        switch self {
        case .screenScraper, .igdb, .theGamesDB, .mobyGames, .wikidata, .retroAchievements:
            return true
        case .launchbox, .libretro, .mame:
            return false
        }
    }
}
