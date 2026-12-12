import Foundation

/// One game that the user can select in the manual match sheet.
/// The list comes from the system DAT first and from LaunchBox second.
struct GameMatchCandidate: Identifiable, Hashable {
    enum Source: String {
        case dat
        case launchBox

        var localizedKey: String {
            switch self {
            case .dat: return "gameInfo.matchSourceDAT"
            case .launchBox: return "gameInfo.matchSourceLaunchBox"
            }
        }
    }

    let id: String
    let source: Source
    /// The system where the game was found. The manual match does not change
    /// the system of the ROM.
    let sourceSystemID: String?
    /// The LaunchBox platform that holds the metadata of the game.
    let launchBoxPlatformName: String?
    let name: String
    let year: String?
    let publisher: String?
    let developer: String?
    let genre: String?
    let players: Int?
    let description: String?
    let esrbRating: String?
    let cooperative: Bool?
    let thumbnailLookupSystemID: String?
    /// Box art URL of a LaunchBox game. nil for DAT entries.
    let boxArtURL: URL?
    /// Diacritic-free lowercased name, used by the search field.
    let searchKey: String
    /// Extra words that also find the game. The MAME short name is an example.
    let searchAliases: String

    init(
        source: Source,
        sourceSystemID: String? = nil,
        launchBoxPlatformName: String? = nil,
        id: String,
        name: String,
        year: String? = nil,
        publisher: String? = nil,
        developer: String? = nil,
        genre: String? = nil,
        players: Int? = nil,
        description: String? = nil,
        esrbRating: String? = nil,
        cooperative: Bool? = nil,
        thumbnailLookupSystemID: String? = nil,
        boxArtURL: URL? = nil,
        searchAliases: String = ""
    ) {
        self.id = "\(source.rawValue)|\(sourceSystemID ?? "-")|\(id)"
        self.source = source
        self.sourceSystemID = sourceSystemID
        self.launchBoxPlatformName = launchBoxPlatformName
        self.name = name
        self.year = year
        self.publisher = publisher
        self.developer = developer
        self.genre = genre
        self.players = players
        self.description = description
        self.esrbRating = esrbRating
        self.cooperative = cooperative
        self.thumbnailLookupSystemID = thumbnailLookupSystemID
        self.boxArtURL = boxArtURL
        self.searchKey = Self.searchKey(for: name)
        self.searchAliases = searchAliases
    }

    static func searchKey(for name: String) -> String {
        name.folding(options: .diacriticInsensitive, locale: .current).lowercased()
    }

    /// True when the text holds a word that starts with the token.
    ///
    /// The method finds "sonic" in "Sonic the Hedgehog". The method does not
    /// find "sonic" in "Panasonic" because the word does not start with the
    /// token.
    static func containsWord(_ text: String, startingWith token: String) -> Bool {
        guard !token.isEmpty else { return false }
        var start = text.startIndex
        while start < text.endIndex {
            guard let range = text.range(of: token, range: start..<text.endIndex) else { return false }
            let startsWord = range.lowerBound == text.startIndex
                || !text[text.index(before: range.lowerBound)].isLetter
            let endsWord = range.upperBound == text.endIndex
                || !text[range.upperBound].isLetter
            if startsWord && endsWord { return true }
            start = range.upperBound
        }
        return false
    }

    /// The name of the system where the game was found.
    var sourceSystemName: String {
        if let sourceSystemID {
            return SystemDatabase.systemName(forInternalID: sourceSystemID)
        }
        return launchBoxPlatformName ?? ""
    }

    /// Second line of a result row: year, maker, and genre when known.
    var detailLine: String {
        [year, developer ?? publisher, genre]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}
