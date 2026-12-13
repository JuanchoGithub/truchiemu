// End-to-end check of the similar-games engine.
//
// The harness compiles the real engine files. It reads the real library of
// the app, applies the real LaunchBox snapshot with the real merge service,
// and then runs the real recommendation engine. The harness does not change
// the library of the app.
//
// Usage:
//   similar_check <library.sqlite> <snapshot.zlib> <platform map.json> <query>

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
           m.ZRATING, m.ZRELEASEDATE, m.ZGAMEDESCRIPTION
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
            description: text(22)
        ))
    }
    return rows
}

// MARK: - Snapshot

/// The index of the LaunchBox snapshot.
func readSnapshot(path: String) -> [String: [LaunchBoxSnapshotEntry]] {
    guard let data = FileManager.default.contents(atPath: path),
          let raw = CompressedData.inflate(data),
          let payload = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
          let rows = payload["games"] as? [[Any?]]
    else { return [:] }

    var result: [String: [LaunchBoxSnapshotEntry]] = [:]
    for row in rows {
        let entry = LaunchBoxSnapshotEntry(row: row)
        guard !entry.name.isEmpty else { continue }
        result[entry.normalizedPlatform, default: []].append(entry)
    }
    return result
}

/// The map of the system IDs to the platform names of LaunchBox.
func readPlatformMap(path: String) -> [String: String] {
    guard let data = FileManager.default.contents(atPath: path),
          let payload = try? JSONSerialization.jsonObject(with: data) as? [String: String]
    else { return [:] }
    return payload
}

// MARK: - Main

let arguments = CommandLine.arguments
guard arguments.count >= 5 else {
    print("Usage: similar_check <library.sqlite> <snapshot.zlib> <platform map.json> <query>")
    exit(1)
}

let libraryPath = arguments[1]
let snapshotPath = arguments[2]
let platformMapPath = arguments[3]
let query = arguments[4]

let rows = readLibrary(path: libraryPath)
let snapshot = readSnapshot(path: snapshotPath)
let platformMap = readPlatformMap(path: platformMapPath)
print("Library rows: \(rows.count)")
print("Snapshot platforms: \(snapshot.count)")

// The folder of the raw answers of the RetroAchievements service.
let raFolder = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/TruchiEmu/RetroAchievements/Games")

// Build the games with the values that the app stores today.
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

    // The app uses the name of the file without the extension when no source
    // knows the name of the game.
    let display = ((row.path as NSString).lastPathComponent as NSString).deletingPathExtension
    let rom = ROM(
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
    )
    games.append(rom)
}

// Apply the LaunchBox snapshot with the real merge service.
var launchBoxHits = 0
for index in games.indices {
    guard let systemID = games[index].systemID,
          let platform = platformMap[systemID] else { continue }
    let name = games[index].metadata?.title ?? games[index].displayName
    guard let entry = LaunchBoxSnapshotMatcher.entry(
        for: name, platform: platform, in: snapshot
    ) else { continue }

    var patch = MetadataPatch()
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
    guard !patch.isEmpty else { continue }
    games[index] = MetadataMergeService.apply(
        patch, from: .launchbox, to: games[index], overwrite: false
    )
    launchBoxHits += 1
}
print("LaunchBox snapshot matched \(launchBoxHits) games")

// Apply the raw answers of the RetroAchievements service with the real merge
// service. The service has a higher priority than LaunchBox.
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
        patch, from: .retroAchievements, to: games[index], overwrite: false
    )
    raHits += 1
}
print("RetroAchievements cache matched \(raHits) games")

// Find the target game.
let targets = games.filter { $0.displayName.lowercased().contains(query.lowercased()) }
guard let target = targets.first else {
    print("No game matches the query '\(query)'")
    exit(1)
}

print("")
print("Target: \(target.displayName) [\(target.systemID ?? "?")]")
print("  genre: \(target.metadata?.genre ?? "nil")")
print("  subgenres: \(target.metadata?.subgenres ?? "nil")")
print("  developer: \(target.metadata?.developer ?? "nil")")
print("  publisher: \(target.metadata?.publisher ?? "nil")")
print("  year: \(target.metadata?.year ?? "nil")")
print("  players: \(target.metadata?.players ?? 1)")
print("  fine genres: \(GameTaxonomy.fineGenres(from: target.metadata?.genre, subgenres: target.metadata?.subgenres))")
print("  broad genres: \(GameTaxonomy.broadGenres(from: target.metadata?.genre, subgenres: target.metadata?.subgenres))")

let matches = SimilarGamesEngine.recommendations(for: target, in: games, limit: 100)
print("")
print("Matches: \(matches.count)")
for (position, match) in matches.enumerated() {
    let mark = match.isStrong ? "S" : "w"
    let reason: String
    switch match.reason {
    case .genre: reason = "genre"
    case .subgenre: reason = "subgenre"
    case .tags: reason = "tags"
    case .developer: reason = "developer"
    case .series: reason = "series"
    case .publisher: reason = "publisher"
    case .year: reason = "year"
    case .related: reason = "related"
    }
    print(String(format: "%2d. %.4f %@ %-45@ [%@] %@",
                 position + 1, match.score, mark,
                 match.rom.displayName as NSString,
                 match.rom.systemID ?? "?",
                 reason))
    print("       genre=\(match.rom.metadata?.genre ?? "nil") sub=\(match.rom.metadata?.subgenres ?? "nil") tags=\(match.rom.metadata?.tags ?? "nil") year=\(match.rom.metadata?.year ?? "nil") players=\(match.rom.metadata?.players ?? 1) dev=\(match.rom.metadata?.developer ?? "nil")")
}

// Show the place of the games that the user named.
let watched = ["Tennis", "Ice Climber", "NES Open", "Winter Games", "Air Boarder"]
print("")
print("Places of the watched games:")
for name in watched {
    let all = SimilarGamesEngine.recommendations(for: target, in: games, limit: 10_000)
    guard let position = all.firstIndex(where: { $0.rom.displayName.contains(name) }) else {
        print("  \(name): not in the list")
        continue
    }
    let match = all[position]
    print("  \(name): place \(position + 1), score \(String(format: "%.4f", match.score)), strong=\(match.isStrong)")
}
