// Builds the library of a clean app and measures the quality of the lists.
//
// The program reads the games of the library of the app. It then builds the
// metadata of every game from the sources, in the same way that a clean app
// does. The program then runs the real engine and prints the measurements.
//
// The program does not change the library of the app.
//
// Usage:
//   clean_app_check <library.sqlite> <snapshot.zlib> <platform map.json>

import Foundation
import SQLite3

// MARK: - SQLite

struct LibraryRow {
    var name: String
    var path: String
    var systemID: String?
    var isHidden: Bool
    var isBios: Bool
    var category: String
    var mameRomType: String?
    var switchContentType: String?
    var raGameId: Int?
    var title: String?
    var genre: String?
    var subgenres: String?
    var tags: String?
    var developer: String?
    var publisher: String?
    var series: String?
    var year: String?
    var players: Int
    var cooperative: Bool
    var esrb: String?
    var rating: Double?
    var releaseDate: String?
    var description: String?
    var similarGameIDs: [String: [Int]]?
    var igdbGameID: Int?
    var genreSource: String?
    var sources: [String: String]
}

func readLibrary(path: String) -> [LibraryRow] {
    var handle: OpaquePointer?
    guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
          let handle else { return [] }
    defer { sqlite3_close(handle) }

    let sql = """
    SELECT e.ZNAME, e.ZPATH, e.ZSYSTEMID, e.ZISHIDDEN, e.ZISBIOS,
           e.ZCATEGORY, e.ZMAMEROMTYPE, e.ZSWITCHCONTENTTYPE, e.ZRAGAMEID,
           m.ZTITLE, m.ZGENRE, m.ZSUBGENRES, m.ZTAGS, m.ZDEVELOPER, m.ZPUBLISHER,
           m.ZSERIES, m.ZYEAR, m.ZPLAYERS, m.ZCOOPERATIVE, m.ZESRBRATING,
           m.ZRATING, m.ZRELEASEDATE, m.ZGAMEDESCRIPTION, m.ZSIMILARGAMEIDSJSON,
           m.ZIGDBGAMEID, m.ZMETADATASOURCESJSON
    FROM ZROMENTRY e
    LEFT JOIN ZROMMETADATAENTRY m ON m.ZPATHKEY = e.ZPATH
    """

    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK,
          let statement else { return [] }
    defer { sqlite3_finalize(statement) }

    var rows: [LibraryRow] = []
    while sqlite3_step(statement) == SQLITE_ROW {
        func text(_ index: Int32) -> String? {
            guard let value = sqlite3_column_text(statement, index) else { return nil }
            return String(cString: value)
        }
        func int(_ index: Int32) -> Int {
            sqlite3_column_type(statement, index) == SQLITE_NULL
                ? 0 : Int(sqlite3_column_int64(statement, index))
        }
        func double(_ index: Int32) -> Double? {
            sqlite3_column_type(statement, index) == SQLITE_NULL
                ? nil : sqlite3_column_double(statement, index)
        }
        func bool(_ index: Int32) -> Bool { int(index) != 0 }

        var similar: [String: [Int]]?
        if let json = text(23), let data = json.data(using: .utf8),
           let ids = try? JSONDecoder().decode([String: [Int]].self, from: data) {
            similar = ids
        }
        var genreSource: String?
        var sources: [String: String] = [:]
        if let json = text(25), let data = json.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            sources = decoded
            genreSource = decoded["genre"]
        }

        rows.append(LibraryRow(
            name: text(0) ?? "",
            path: text(1) ?? "",
            systemID: text(2),
            isHidden: bool(3),
            isBios: bool(4),
            category: text(5) ?? "game",
            mameRomType: text(6),
            switchContentType: text(7),
            raGameId: int(8) > 0 ? int(8) : nil,
            title: text(9),
            genre: text(10),
            subgenres: text(11),
            tags: text(12),
            developer: text(13),
            publisher: text(14),
            series: text(15),
            year: text(16),
            players: int(17),
            cooperative: bool(18),
            esrb: text(19),
            rating: double(20),
            releaseDate: text(21),
            description: text(22),
            similarGameIDs: similar,
            igdbGameID: int(24) > 0 ? int(24) : nil,
            genreSource: genreSource,
            sources: sources
        ))
    }
    return rows
}

// MARK: - Main

let arguments = CommandLine.arguments
guard arguments.count >= 4 else {
    print("Usage: clean_app_check <library.sqlite> <snapshot.zlib> <platform map.json>")
    exit(1)
}

let rows = readLibrary(path: arguments[1])

// The index of the LaunchBox snapshot.
var snapshot: [String: [LaunchBoxSnapshotEntry]] = [:]
if let data = FileManager.default.contents(atPath: arguments[2]),
   let raw = CompressedData.inflate(data),
   let payload = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
   let rawRows = payload["games"] as? [[Any?]] {
    for row in rawRows {
        let entry = LaunchBoxSnapshotEntry(row: row)
        guard !entry.name.isEmpty else { continue }
        snapshot[entry.normalizedPlatform, default: []].append(entry)
    }
}

// The list of the games of the full database of LaunchBox.
//
// The app reads the platform lists when the snapshot has no game. The program
// uses the same rule as the app.
struct PlatformGame: Codable {
    let databaseID: Int
    let name: String
    let platform: String
    let releaseDate: String?
    let releaseYear: String?
    let overview: String?
    let developer: String?
    let publisher: String?
    let genres: String?
    let communityRating: Double?
    let esrb: String?
    let maxPlayers: Int?
    let cooperative: Bool?
    let alternateNames: [String]
}

enum PlatformMatcher {
    static func load(platformName: String) -> [PlatformGame] {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_."))
        let fileName = platformName.components(separatedBy: allowed.inverted).joined()
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TruchiEmu/LaunchBox/Platforms")
            .appendingPathComponent("\(fileName).json")
        guard let data = try? Data(contentsOf: url),
              let games = try? JSONDecoder().decode([PlatformGame].self, from: data)
        else { return [] }
        return games
    }

    /// The game of the list that matches the name. The program uses the same
    /// rule as the app.
    static func match(gameName: String, games: [PlatformGame]) -> PlatformGame? {
        var candidates: [LaunchBoxNameMatcher.Candidate] = []
        var owners: [PlatformGame] = []
        for game in games {
            let numbers = LaunchBoxNameMatcher.numbers(in: game.name)
            candidates.append(.init(name: game.name,
                                    isAlternate: false,
                                    gameNumbers: numbers,
                                    releaseDate: game.releaseDate,
                                    releaseYear: game.releaseYear))
            owners.append(game)
            for alternate in game.alternateNames {
                candidates.append(.init(name: alternate,
                                        isAlternate: true,
                                        gameNumbers: numbers,
                                        releaseDate: game.releaseDate,
                                        releaseYear: game.releaseYear))
                owners.append(game)
            }
        }
        guard let index = LaunchBoxNameMatcher.matchIndex(query: gameName, in: candidates) else {
            return nil
        }
        return owners[index]
    }

    /// The numbers of a name.
    static func numbers(of name: String) -> Set<Int> {
        LaunchBoxNameMatcher.numbers(in: name)
    }
}

// The map of the system IDs to the platform names of LaunchBox.
var platformMap: [String: String] = [:]
if let data = FileManager.default.contents(atPath: arguments[3]),
   let payload = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
    platformMap = payload
}

// The folder of the raw answers of the RetroAchievements service.
let raFolder = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/TruchiEmu/RetroAchievements/Games")

// Build the games with no metadata. This is the state of a clean app.
var games: [ROM] = []
for row in rows {
    let display = ((row.path as NSString).lastPathComponent as NSString).deletingPathExtension
    games.append(ROM(
        name: row.name,
        path: URL(fileURLWithPath: row.path),
        systemID: row.systemID,
        isBios: row.isBios,
        isHidden: row.isHidden,
        category: row.category,
        mameRomType: row.mameRomType,
        switchContentType: row.switchContentType,
        displayName: display,
        metadata: nil,
        raGameId: row.raGameId
    ))
}

// The first step of a clean app is the identification of the games.
//
// The identification of the MAME games writes the description of the MAME
// list. The match of the library of RetroAchievements writes the title of the
// service. The sources of the metadata then use this title.
for index in games.indices {
    let row = rows[index]
    var title: String?
    if row.systemID == "mame", let stored = row.title, !stored.isEmpty {
        title = stored
    } else if let gameID = row.raGameId, gameID > 0 {
        let fileURL = raFolder.appendingPathComponent("\(gameID).json")
        if let data = try? Data(contentsOf: fileURL),
           let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let value = payload["Title"] as? String, !value.isEmpty {
            title = value
        }
    }
    guard let title else { continue }
    var meta = games[index].metadata ?? ROMMetadata()
    meta.title = title
    games[index].metadata = meta
}

// The source LaunchBox. The source uses the title of the game when the
// identification gives one. Otherwise the source uses the name of the file.
var launchBoxHits = 0
var launchBoxWrong = 0
var launchBoxSamples: [(String, String)] = []
var snapshotHits = 0
var platformHits = 0
var platformWrong = 0
var platformSamples: [(String, String)] = []
var platformCache: [String: [PlatformGame]] = [:]
var looseGenres: [Int: String?] = [:]
var matchedNames: [Int: String] = [:]
var wrongGame = 0
var wrongGameSamples: [(String, String)] = []

for index in games.indices {
    guard let systemID = games[index].systemID,
          let platform = platformMap[systemID] else { continue }
    let name = games[index].metadata?.title ?? games[index].displayName

    var patch = MetadataPatch()
    var matchedName = ""
    var fromPlatformList = false

    if let entry = LaunchBoxSnapshotMatcher.entry(
        for: name, platform: platform, in: snapshot
    ) {
        snapshotHits += 1
        matchedName = entry.name
        patch.genre = entry.genres
        patch.developer = entry.developer
        patch.publisher = entry.publisher
        patch.esrb = entry.esrb
        patch.players = entry.maxPlayers
        patch.cooperative = entry.cooperative
        patch.rating = entry.communityRating
        patch.releaseDate = entry.releaseDate
        patch.year = entry.releaseYear
        if patch.year == nil, let releaseDate = entry.releaseDate {
            patch.year = String(releaseDate.prefix(4))
        }
    } else {
        // The app reads the platform lists when the snapshot has no game.
        if platformCache[platform] == nil {
            platformCache[platform] = PlatformMatcher.load(platformName: platform)
        }
        let platformGames = platformCache[platform] ?? []
        guard let match = PlatformMatcher.match(gameName: name, games: platformGames) else {
            continue
        }
        platformHits += 1
        fromPlatformList = true
        matchedName = match.name
        patch.genre = match.genres
        patch.developer = match.developer
        patch.publisher = match.publisher
        patch.esrb = match.esrb
        patch.players = match.maxPlayers
        patch.cooperative = match.cooperative
        patch.rating = match.communityRating
        patch.releaseDate = match.releaseDate
        patch.year = match.releaseYear
        if patch.year == nil, let releaseDate = match.releaseDate {
            patch.year = String(releaseDate.prefix(4))
        }
    }

    // The words of the names, without the tags.
    func words(of raw: String) -> [String] {
        var value = raw
        let pairs: [(Character, Character)] = [("(", ")"), ("[", "]"), ("{", "}")]
        for (open, close) in pairs {
            while let start = value.firstIndex(of: open),
                  let end = value[start...].firstIndex(of: close) {
                value.removeSubrange(start...end)
            }
        }
        return value.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
    let queryWords = Set(words(of: name))
    let entryWords = Set(words(of: matchedName))
    // The names can have the same words with another space. The rule then
    // finds the same game.
    let sameWords = words(of: name).joined() == words(of: matchedName).joined()
    if !queryWords.isEmpty, !sameWords,
       !queryWords.subtracting(entryWords).isEmpty {
        if fromPlatformList {
            platformWrong += 1
            if platformSamples.count < 10 {
                platformSamples.append((name, matchedName))
            }
        } else {
            launchBoxWrong += 1
            if launchBoxSamples.count < 10 {
                launchBoxSamples.append((name, matchedName))
            }
        }
    }
    // Another number means another game. The source can leave out the number
    // of the game. The method only reports a number that the name of the game
    // has and the name of the file does not have.
    let queryNumbers = PlatformMatcher.numbers(of: name)
    let entryNumbers = PlatformMatcher.numbers(of: matchedName)
    if !entryNumbers.subtracting(queryNumbers).isEmpty {
        wrongGame += 1
        if wrongGameSamples.count < 10 {
            wrongGameSamples.append((name, matchedName))
        }
    }

    guard !patch.isEmpty else { continue }
    games[index] = MetadataMergeService.apply(
        patch, from: .launchbox, to: games[index], overwrite: true
    )
    launchBoxHits += 1
    looseGenres[index] = GameTaxonomy.canonicalGenre(from: patch.genre)
    matchedNames[index] = matchedName
}

// The source RetroAchievements. The source reads the cache of the library
// match.
var raHits = 0
for index in games.indices {
    guard let gameID = games[index].raGameId, gameID > 0 else { continue }
    let fileURL = raFolder.appendingPathComponent("\(gameID).json")
    guard let data = try? Data(contentsOf: fileURL),
          let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { continue }

    var patch = MetadataPatch()
    if let genre = payload["Genre"] as? String, !genre.isEmpty {
        patch.genre = genre
        patch.subgenres = genre
    }
    if let developer = payload["Developer"] as? String, !developer.isEmpty {
        patch.developer = developer
    }
    if let publisher = payload["Publisher"] as? String, !publisher.isEmpty {
        patch.publisher = publisher
    }
    if let released = payload["Released"] as? String, !released.isEmpty {
        patch.releaseDate = released
        patch.year = String(released.prefix(4))
    }
    guard !patch.isEmpty else { continue }
    games[index] = MetadataMergeService.apply(
        patch, from: .retroAchievements, to: games[index], overwrite: true
    )
    raHits += 1
}

// The source Wikidata. The source writes the names of the items of Wikidata.
// The library of the app holds these names, because the vocabulary of the app
// does not know them.
var wikidataHits = 0
for index in games.indices {
    let row = rows[index]
    guard row.genreSource == "wikidata" else { continue }
    var patch = MetadataPatch()
    patch.genre = row.genre
    patch.subgenres = row.subgenres
    patch.series = row.series
    patch.developer = row.developer
    patch.publisher = row.publisher
    patch.releaseDate = row.releaseDate
    patch.year = row.year
    guard !patch.isEmpty else { continue }
    games[index] = MetadataMergeService.apply(
        patch, from: .wikidata, to: games[index], overwrite: true
    )
    wikidataHits += 1
}

// The source TheGamesDB. The service sends no answer at this time. The
// library of the app holds the values that the service wrote.
var gamesDBHits = 0
for index in games.indices {
    let row = rows[index]
    guard row.genreSource != nil else { continue }
    let sources = row.sources
    guard sources["year"] == "theGamesDB" || sources["description"] == "theGamesDB"
    else { continue }
    var patch = MetadataPatch()
    patch.description = row.description
    patch.releaseDate = row.releaseDate
    patch.year = row.year
    patch.esrb = row.esrb
    patch.players = row.players
    patch.cooperative = row.cooperative
    guard !patch.isEmpty else { continue }
    games[index] = MetadataMergeService.apply(
        patch, from: .theGamesDB, to: games[index], overwrite: true
    )
    gamesDBHits += 1
}

// The list of the related games. The source of the list is the index of the
// hubs of RetroAchievements.
var relatedHits = 0
for index in games.indices {
    let row = rows[index]
    guard let ids = row.similarGameIDs?[MetadataSourceID.retroAchievements.rawValue],
          !ids.isEmpty else { continue }
    var meta = games[index].metadata ?? ROMMetadata()
    var map = meta.similarGameIDs ?? [:]
    map[MetadataSourceID.retroAchievements.rawValue] = ids
    meta.similarGameIDs = map
    games[index].metadata = meta
    relatedHits += 1
}

// MARK: - Measurements

let visible = games.filter { !$0.isHidden && !$0.isBios && $0.category == "game" }
var targetsWithList = 0
var targetsWithoutList = 0
var targetsWithFullList = 0
var totalSlots = 0
var strongSlots = 0
var weakSlots = 0
var reasonCounts: [String: Int] = [:]
var reasonFirstCounts: [String: Int] = [:]

func reasonName(_ reason: SimilarGameMatch.Reason) -> String {
    switch reason {
    case .genre: return "genre"
    case .subgenre: return "subgenre"
    case .tags: return "tags"
    case .developer: return "developer"
    case .series: return "series"
    case .publisher: return "publisher"
    case .year: return "year"
    case .related: return "related"
    }
}

for target in visible {
    let matches = SimilarGamesEngine.recommendations(for: target, in: games, limit: 6)
    guard !matches.isEmpty else {
        targetsWithoutList += 1
        continue
    }
    targetsWithList += 1
    if matches.count == 6 { targetsWithFullList += 1 }
    for match in matches {
        totalSlots += 1
        if match.isStrong { strongSlots += 1 } else { weakSlots += 1 }
        reasonCounts[reasonName(match.reason), default: 0] += 1
    }
    if let first = matches.first {
        reasonFirstCounts[reasonName(first.reason), default: 0] += 1
    }
}

print("=== A clean app ===")
print("games: \(visible.count)")
print("the source LaunchBox matched \(launchBoxHits) games")
print("  the snapshot matched \(snapshotHits) games")
print("  the platform lists matched \(platformHits) games")
print("  the snapshot matched a game with other words: \(launchBoxWrong)")
for sample in launchBoxSamples {
    print("    '\(sample.0)' -> '\(sample.1)'")
}
print("  the platform lists matched a game with other words: \(platformWrong)")
for sample in platformSamples {
    print("    '\(sample.0)' -> '\(sample.1)'")
}
print("  the source matched a game with another number: \(wrongGame)")
for sample in wrongGameSamples {
    print("    '\(sample.0)' -> '\(sample.1)'")
}
print("the source RetroAchievements matched \(raHits) games")
print("the source Wikidata matched \(wikidataHits) games")
print("the source TheGamesDB matched \(gamesDBHits) games")
print("the index of the hubs gave \(relatedHits) games a list of related games")
print("")
print("games with at least one suggestion: \(targetsWithList) (\(targetsWithList * 100 / max(visible.count, 1))%)")
print("games with no suggestion: \(targetsWithoutList)")
print("games with a full list of 6: \(targetsWithFullList)")
let gamesWithGenre = games.filter { !($0.metadata?.genre ?? "").isEmpty }.count
let gamesWithFine = games.filter {
    !GameTaxonomy.fineGenres(
        from: $0.metadata?.genre, subgenres: $0.metadata?.subgenres
    ).isEmpty
}.count
print("games with a genre: \(gamesWithGenre)")
print("games with a fine genre: \(gamesWithFine)")
print("games without a suggestion, the first 12:")
for game in visible where SimilarGamesEngine.recommendations(for: game, in: games, limit: 6).isEmpty {
    print("  \(game.displayName) [\(game.systemID ?? "?")] | genre: \(game.metadata?.genre ?? "nil") | title: \(game.metadata?.title ?? "nil")")
}
print("")
print("=== The games that the source LaunchBox matched ===")
print("count: \(looseGenres.count)")
for (index, genre) in looseGenres.sorted(by: { $0.key < $1.key }) {
    print("  \(games[index].displayName) [\(games[index].systemID ?? "?")] -> '\(matchedNames[index] ?? "?")' | genre: \(genre ?? "nil")")
}
print("suggestions: \(totalSlots)")
print("strong: \(strongSlots) (\(strongSlots * 100 / max(totalSlots, 1))%)")
print("weak: \(weakSlots) (\(weakSlots * 100 / max(totalSlots, 1))%)")
print("the reason of every suggestion:")
for (name, count) in reasonCounts.sorted(by: { $0.value > $1.value }) {
    print("  \(name): \(count) (\(count * 100 / max(totalSlots, 1))%)")
}
print("the reason of the first suggestion:")
for (name, count) in reasonFirstCounts.sorted(by: { $0.value > $1.value }) {
    print("  \(name): \(count) (\(count * 100 / max(targetsWithList, 1))%)")
}
