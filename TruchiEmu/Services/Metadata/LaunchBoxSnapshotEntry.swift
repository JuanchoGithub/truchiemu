import Foundation

/// The metadata of one game of the snapshot.
struct LaunchBoxSnapshotEntry {
    let databaseID: Int
    let name: String
    let platform: String
    let genres: String?
    let developer: String?
    let publisher: String?
    let releaseYear: String?
    let releaseDate: String?
    let maxPlayers: Int?
    let cooperative: Bool?
    let esrb: String?
    let communityRating: Double?

    nonisolated var normalizedName: String {
        LaunchBoxSnapshotMatcher.normalize(name)
    }

    nonisolated var normalizedPlatform: String {
        LaunchBoxSnapshotMatcher.normalize(platform)
    }

    init(row: [Any?]) {
        databaseID = (row.first as? Int) ?? 0
        name = (row.count > 1 ? row[1] as? String : nil) ?? ""
        platform = (row.count > 2 ? row[2] as? String : nil) ?? ""
        genres = row.count > 3 ? row[3] as? String : nil
        developer = row.count > 4 ? row[4] as? String : nil
        publisher = row.count > 5 ? row[5] as? String : nil
        releaseYear = row.count > 6 ? row[6] as? String : nil
        releaseDate = row.count > 7 ? row[7] as? String : nil
        maxPlayers = row.count > 8 ? row[8] as? Int : nil
        cooperative = row.count > 9 ? row[9] as? Bool : nil
        esrb = row.count > 10 ? row[10] as? String : nil
        communityRating = row.count > 11 ? row[11] as? Double : nil
    }
}
