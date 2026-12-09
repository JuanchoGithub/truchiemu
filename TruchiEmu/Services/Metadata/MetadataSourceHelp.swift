import Foundation

/// The help of a metadata source.
///
/// The help tells the user where to get the key of the source and how to get
/// it. The help is used in the settings and in the setup wizard.
struct MetadataSourceHelp {

    /// The source of the help.
    let source: MetadataSourceID

    /// The page where the user gets the key. The value is nil when the source
    /// has no page.
    let url: URL?

    /// The key of the text with the steps. The text is in the translation
    /// files.
    let instructionKey: String

    /// True when the user must give a key to the source.
    let needsKey: Bool

    init(source: MetadataSourceID) {
        self.source = source
        switch source {
        case .screenScraper:
            url = URL(string: "https://www.screenscraper.fr/membreinscription.php")
            instructionKey = "metadata.help.screenScraper"
            needsKey = true
        case .igdb:
            url = URL(string: "https://dev.twitch.tv/console/apps")
            instructionKey = "metadata.help.igdb"
            needsKey = true
        case .theGamesDB:
            url = URL(string: "https://www.thegamesdb.net/apikeys")
            instructionKey = "metadata.help.theGamesDB"
            needsKey = true
        case .mobyGames:
            url = URL(string: "https://www.mobygames.com/info/api/")
            instructionKey = "metadata.help.mobyGames"
            needsKey = true
        case .wikidata:
            url = URL(string: "https://www.wikidata.org/wiki/Wikidata:API")
            instructionKey = "metadata.help.wikidata"
            needsKey = false
        case .retroAchievements:
            url = URL(string: "https://retroachievements.org/controlpanel.php")
            instructionKey = "metadata.help.retroAchievements"
            needsKey = true
        case .launchbox:
            url = URL(string: "https://gamesdb.launchbox-app.com/")
            instructionKey = "metadata.help.launchbox"
            needsKey = false
        case .libretro:
            url = URL(string: "https://github.com/libretro/libretro-database")
            instructionKey = "metadata.help.libretro"
            needsKey = false
        case .mame:
            url = URL(string: "https://www.mamedev.org/")
            instructionKey = "metadata.help.mame"
            needsKey = false
        }
    }
}

extension MetadataSourceID {

    /// The help of the source.
    var help: MetadataSourceHelp {
        MetadataSourceHelp(source: self)
    }
}
