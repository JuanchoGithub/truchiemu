// Measures the quality of the similar-games engine.
//
// The harness compiles the real engine files. It reads the real library of
// the app, with the metadata that the app stores today. It then runs the real
// recommendation engine for every game and reports the quality of the lists.
//
// The harness does not change the library of the app.
//
// Usage:
//   similar_quality_check <library.sqlite> [detail query ...]

import Foundation
import SQLite3

// MARK: - SQLite

/// One row of the library.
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
           m.ZIGDBGAMEID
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

        // The column 23 holds the IDs of the related games. The column 24
        // holds the ID of the game at IGDB.
        var similar: [String: [Int]]?
        if let json = text(23), let data = json.data(using: .utf8),
           let ids = try? JSONDecoder().decode([String: [Int]].self, from: data) {
            similar = ids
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
            igdbGameID: int(24) > 0 ? int(24) : nil
        ))
    }
    return rows
}

/// The title of a game without the region tag and in lower case.
///
/// The method uses the same rule as the engine. The method gives the same
/// value for the names of one game on two systems.
func normalizedTitle(_ raw: String) -> String {
    var value = raw
    let pairs: [(Character, Character)] = [("(", ")"), ("[", "]"), ("{", "}")]
    for (open, close) in pairs {
        while let start = value.firstIndex(of: open),
              let end = value[start...].firstIndex(of: close) {
            value.removeSubrange(start...end)
        }
    }
    return value.folding(options: [.diacriticInsensitive], locale: nil)
        .lowercased()
        .components(separatedBy: CharacterSet.alphanumerics.inverted)
        .filter { !$0.isEmpty }
        .joined(separator: " ")
}

// MARK: - Main

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    print("Usage: similar_quality_check <library.sqlite> [detail query ...]")
    exit(1)
}

let rows = readLibrary(path: arguments[1])

var games: [ROM] = []
for row in rows {
    var metadata = ROMMetadata()
    metadata.title = row.title
    metadata.genre = row.genre
    metadata.subgenres = row.subgenres
    metadata.tags = row.tags
    metadata.developer = row.developer
    metadata.publisher = row.publisher
    metadata.series = row.series
    metadata.year = row.year
    metadata.players = row.players
    metadata.cooperative = row.cooperative
    metadata.esrbRating = row.esrb
    metadata.rating = row.rating
    metadata.releaseDate = row.releaseDate
    metadata.description = row.description
    metadata.similarGameIDs = row.similarGameIDs
    metadata.igdbGameID = row.igdbGameID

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
        metadata: metadata,
        raGameId: row.raGameId
    ))
}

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

// MARK: - Part 1: the quality of all the lists

let visible = games.filter {
    !$0.isHidden && !$0.isBios && $0.category == "game"
}

var targetsWithList = 0
var targetsWithoutList = 0
var targetsWithFullList = 0
var totalSlots = 0
var strongSlots = 0
var weakSlots = 0
var sameSystemSlots = 0
var sameSeriesSlots = 0
var sameDeveloperSlots = 0
var listsWithDuplicateTitle = 0
var listsWithOneSeries = 0
var targetInOwnList = 0
var scoreSum = 0.0
var scoreMin = Double.greatestFiniteMagnitude
var scoreMax = 0.0
var reasonCounts: [String: Int] = [:]
var reasonFirstCounts: [String: Int] = [:]
var listLengths: [Int: Int] = [:]
var lowScoreTargets: [(String, Int, Double)] = []
var singleSignalLists = 0
var singleSignalReasons: [String: Int] = [:]

// The games that share the fine genre of the target. A large group means
// that the list of the target rests on a word that many games share.
var genericPoolTargets = 0
var genericPoolSizeSum = 0
var largePoolTargets = 0
var largePoolSizeSum = 0
var tieTargets = 0
var tieCountSum = 0
var tieExamples: [(String, Int, Int)] = []
var duplicateTitleLists = 0
var duplicateTitleExamples: [String] = []
var noMetadataTargets: [(String, String?)] = []
var noListTargets: [(String, String, String, String)] = []

// The fine genre of every game of the library.
var fineGenresByGame: [UUID: Set<String>] = [:]
for game in games {
    let words = GameTaxonomy.fineGenres(
        from: game.metadata?.genre, subgenres: game.metadata?.subgenres
    )
    fineGenresByGame[game.id] = Set(words.map { $0.lowercased() })
}

for target in visible {
    let matches = SimilarGamesEngine.recommendations(for: target, in: games, limit: 6)
    guard !matches.isEmpty else {
        targetsWithoutList += 1
        noListTargets.append((target.displayName, target.systemID ?? "?",
                              target.metadata?.genre ?? "nil",
                              target.metadata?.developer ?? "nil"))
        continue
    }
    targetsWithList += 1
    listLengths[matches.count, default: 0] += 1
    if matches.count == 6 { targetsWithFullList += 1 }

    var seenSeries = Set<String>()
    var seenDeveloper = Set<String>()
    var reasonsUsed = Set<String>()
    var listTitles = Set<String>()
    var duplicate = false
    var oneSeries = true

    for match in matches {
        totalSlots += 1
        if match.isStrong { strongSlots += 1 } else { weakSlots += 1 }
        reasonCounts[reasonName(match.reason), default: 0] += 1
        reasonsUsed.insert(reasonName(match.reason))
        scoreSum += match.score
        scoreMin = min(scoreMin, match.score)
        scoreMax = max(scoreMax, match.score)
        if match.rom.systemID == target.systemID { sameSystemSlots += 1 }

        let series = match.rom.metadata?.series ?? ""
        if !series.isEmpty {
            seenSeries.insert(series)
            if series == target.metadata?.series { sameSeriesSlots += 1 }
        }
        let developer = match.rom.metadata?.developer ?? ""
        if !developer.isEmpty {
            seenDeveloper.insert(developer)
            if developer == target.metadata?.developer { sameDeveloperSlots += 1 }
        }
        let title = normalizedTitle(match.rom.displayName)
        if !listTitles.insert(title).inserted { duplicate = true }
    }
    if seenSeries.count <= 1 { oneSeries = true } else { oneSeries = false }
    if duplicate { listsWithDuplicateTitle += 1 }
    if oneSeries { listsWithOneSeries += 1 }
    if let first = matches.first { reasonFirstCounts[reasonName(first.reason), default: 0] += 1 }
    if reasonsUsed.count == 1 {
        singleSignalLists += 1
        if let only = reasonsUsed.first { singleSignalReasons[only, default: 0] += 1 }
    }
    if let first = matches.first, first.score < 0.20 {
        lowScoreTargets.append((target.displayName, matches.count, first.score))
    }

    // The size of the group of games that share the fine genre of the target.
    let targetFine = fineGenresByGame[target.id] ?? []
    if !targetFine.isEmpty {
        let size = games.filter { game in
            guard let words = fineGenresByGame[game.id], !words.isEmpty else { return false }
            return !words.isDisjoint(with: targetFine)
        }.count
        genericPoolTargets += 1
        genericPoolSizeSum += size
        if size >= 30 {
            largePoolTargets += 1
            largePoolSizeSum += size
        }
    } else {
        noMetadataTargets.append((target.displayName, target.metadata?.genre))
    }

    // The number of games that have the same score as the last suggestion.
    // A large number means that the last place of the list is arbitrary.
    if let last = matches.last {
        let all = SimilarGamesEngine.recommendations(for: target, in: games, limit: 10_000)
        let ties = all.filter { $0.score >= last.score - 0.0001 }.count
        tieTargets += 1
        tieCountSum += ties
        if tieExamples.count < 12, ties > 12 {
            tieExamples.append((target.displayName, matches.count, ties))
        }
    }

    // The list that holds the same title on two systems.
    let titleCounts = matches.reduce(into: [String: Int]()) { counts, match in
        counts[normalizedTitle(match.rom.displayName), default: 0] += 1
    }
    if titleCounts.values.contains(where: { $0 > 1 }) {
        duplicateTitleLists += 1
        if duplicateTitleExamples.count < 12 {
            let repeated = titleCounts.first { $0.value > 1 }?.key ?? ""
            duplicateTitleExamples.append("\(target.displayName): \(repeated)")
        }
    }
}

// MARK: - Part 2: the detail of the named games

func printDetail(for query: String) {
    // The query can hold the system: "Doom|genesis". The pipe then names the
    // system of the target.
    var namePart = query
    var systemPart: String?
    if let pipe = query.firstIndex(of: "|") {
        namePart = String(query[query.startIndex..<pipe])
        systemPart = String(query[query.index(after: pipe)...])
    }
    let candidates = games.filter {
        $0.systemID == systemPart || systemPart == nil
    }
    let exact = candidates.filter {
        $0.displayName.lowercased() == namePart.lowercased()
            || $0.metadata?.title?.lowercased() == namePart.lowercased()
    }
    let starts = candidates.filter {
        $0.displayName.lowercased().hasPrefix(namePart.lowercased())
    }
    let contains = candidates.filter {
        $0.displayName.lowercased().contains(namePart.lowercased())
    }
    let target = exact.first ?? starts.first ?? contains.first
    guard let target else {
        print("No game matches the query '\(query)'")
        return
    }
    print("")
    print("=== \(target.displayName) [\(target.systemID ?? "?")] ===")
    print("  genre: \(target.metadata?.genre ?? "nil")")
    print("  subgenres: \(target.metadata?.subgenres ?? "nil")")
    print("  series: \(target.metadata?.series ?? "nil")")
    print("  developer: \(target.metadata?.developer ?? "nil")")
    print("  publisher: \(target.metadata?.publisher ?? "nil")")
    print("  year: \(target.metadata?.year ?? "nil")")
    print("  players: \(target.metadata?.players ?? 1)")
    print("  fine genres: \(GameTaxonomy.fineGenres(from: target.metadata?.genre, subgenres: target.metadata?.subgenres))")
    let matches = SimilarGamesEngine.recommendations(for: target, in: games, limit: 6)
    if matches.isEmpty {
        print("  no suggestions")
        return
    }
    for (position, match) in matches.enumerated() {
        let mark = match.isStrong ? "S" : "w"
        print(String(format: "%2d. %.4f %@ %-42@ [%-4@] %-10@ | %-30@ | %@ | %@",
                     position + 1, match.score, mark,
                     match.rom.displayName as NSString,
                     match.rom.systemID ?? "?",
                     reasonName(match.reason),
                     match.rom.metadata?.genre ?? "nil",
                     match.rom.metadata?.year ?? "nil",
                     match.rom.metadata?.developer ?? "nil"))
    }
}

// MARK: - Report

print("Library rows: \(rows.count)")
print("Rows the user can see: \(visible.count)")
print("")
print("=== The lists of all the games ===")
print("games with at least one suggestion: \(targetsWithList) (\(targetsWithList * 100 / max(visible.count, 1))%)")
print("games with no suggestion: \(targetsWithoutList)")
print("games with a full list of 6: \(targetsWithFullList)")
print("length of the lists: \(listLengths.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", "))")
print("")
print("=== The signals of the suggestions ===")
print("suggestions: \(totalSlots)")
print("strong: \(strongSlots) (\(strongSlots * 100 / max(totalSlots, 1))%)")
print("weak: \(weakSlots) (\(weakSlots * 100 / max(totalSlots, 1))%)")
print("same system: \(sameSystemSlots) (\(sameSystemSlots * 100 / max(totalSlots, 1))%)")
print("same series as the target: \(sameSeriesSlots) (\(sameSeriesSlots * 100 / max(totalSlots, 1))%)")
print("same developer as the target: \(sameDeveloperSlots) (\(sameDeveloperSlots * 100 / max(totalSlots, 1))%)")
print("lists with only one series: \(listsWithOneSeries)")
print("lists with a repeated title: \(listsWithDuplicateTitle)")
print("lists that rest on one signal only: \(singleSignalLists)")
print("")
print("The reason of every suggestion:")
for (name, count) in reasonCounts.sorted(by: { $0.value > $1.value }) {
    print("  \(name): \(count) (\(count * 100 / max(totalSlots, 1))%)")
}
print("")
print("The reason of the first suggestion:")
for (name, count) in reasonFirstCounts.sorted(by: { $0.value > $1.value }) {
    print("  \(name): \(count) (\(count * 100 / max(targetsWithList, 1))%)")
}
print("")
print("The score of a suggestion: average \(String(format: "%.4f", scoreSum / Double(max(totalSlots, 1)))), lowest \(String(format: "%.4f", scoreMin)), highest \(String(format: "%.4f", scoreMax))")
print("the lists that rest on one signal only:")
for (name, count) in singleSignalReasons.sorted(by: { $0.value > $1.value }) {
    print("  \(name): \(count)")
}
print("")
print("The games with the lowest first suggestion: \(lowScoreTargets.count)")
for item in lowScoreTargets.prefix(15) {
    print("  \(item.0): \(item.1) suggestions, first score \(String(format: "%.4f", item.2))")
}
print("")
print("=== The size of the group of the fine genre ===")
print("targets with a fine genre: \(genericPoolTargets)")
print("average size of the group: \(genericPoolTargets > 0 ? genericPoolSizeSum / genericPoolTargets : 0)")
print("targets whose group holds 30 games or more: \(largePoolTargets) (\(largePoolTargets * 100 / max(genericPoolTargets, 1))%)")
print("average size of the large groups: \(largePoolTargets > 0 ? largePoolSizeSum / largePoolTargets : 0)")
print("targets without a fine genre: \(noMetadataTargets.count)")
print("")
print("=== The games without any suggestion ===")
print("count: \(noListTargets.count)")
let noListWithGenre = noListTargets.filter { $0.2 != "nil" }
print("of these, the games that have a genre: \(noListWithGenre.count)")
for item in noListWithGenre {
    print("  \(item.0) [\(item.1)] | genre: \(item.2) | developer: \(item.3)")
}
print("")
print("the games without a genre:")
for item in noListTargets.filter({ $0.2 == "nil" }).prefix(10) {
    print("  \(item.0) [\(item.1)]")
}
print("")
print("=== The words that the vocabulary of the app does not know ===")
var unknownWordGames: Set<String> = []
var unknownWordCounts: [String: Int] = [:]
for game in visible {
    var isUnknown = false
    for raw in [game.metadata?.genre, game.metadata?.subgenres] {
        for word in GameTaxonomy.storedWords(from: raw) {
            guard !GameTaxonomy.isKnownGenreWord(word) else { continue }
            unknownWordCounts[word, default: 0] += 1
            isUnknown = true
        }
    }
    if isUnknown { unknownWordGames.insert(game.displayName) }
}
print("games with an unknown word: \(unknownWordGames.count)")
for (word, count) in unknownWordCounts.sorted(by: { $0.value > $1.value }).prefix(12) {
    print("  \(word): \(count)")
}
print("")
print("=== The last place of the list ===")
print("average number of games with the same score as the last suggestion: \(tieTargets > 0 ? tieCountSum / tieTargets : 0)")
print("lists that hold the same title on two systems: \(duplicateTitleLists)")
for item in duplicateTitleExamples {
    print("  \(item)")
}

// The detail of the named games.
for query in arguments.dropFirst(2) {
    printDetail(for: query)
}
