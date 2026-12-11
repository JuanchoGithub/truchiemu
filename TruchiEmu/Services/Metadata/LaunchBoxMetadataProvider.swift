import Foundation

/// Reads the metadata of a game from the LaunchBox GamesDB.
///
/// The database is a local file. The provider sends no request. The provider
/// uses the snapshot that ships inside the app. It uses the full platform
/// lists when the snapshot has no game for the system.
@MainActor
final class LaunchBoxMetadataProvider: MetadataProvider {
    static let shared = LaunchBoxMetadataProvider()

    let id = MetadataSourceID.launchbox

    var isConfigured: Bool {
        // The snapshot ships inside the app. The provider sends no request.
        LaunchBoxSnapshotService.shared.isAvailable
    }

    private init() {}

    func fetch(for rom: ROM) async -> MetadataPatch? {
        guard isConfigured else {
            MetadataLog.info(id, "The metadata database is not on the disk. The source is off.")
            return nil
        }
        guard let systemID = rom.systemID else {
            MetadataLog.debug(id, "The game '\(rom.displayName)' has no system.")
            return nil
        }
        let gameName = rom.metadata?.title ?? rom.displayName
        guard !gameName.isEmpty else {
            MetadataLog.info(id, "The game has no name. The source reads no game.")
            return nil
        }

        if let patch = snapshotPatch(gameName: gameName, systemID: systemID) {
            MetadataLog.debug(id, "The snapshot holds '\(gameName)'.")
            return patch
        }
        MetadataLog.debug(id, "The snapshot has no '\(gameName)'. Read the platform lists.")
        return platformPatch(gameName: gameName, systemID: systemID)
    }

    // MARK: - Snapshot

    /// The values of the game in the snapshot that ships inside the app.
    private func snapshotPatch(gameName: String, systemID: String) -> MetadataPatch? {
        guard let platformName = LaunchBoxMetadataService.shared.platformName(forSystemID: systemID)
        else { return nil }
        guard let entry = LaunchBoxSnapshotService.shared.entry(for: gameName, platform: platformName)
        else { return nil }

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
        return patch.isEmpty ? nil : patch
    }

    // MARK: - Platform lists

    /// The values of the game in the full platform lists. The lists are there
    /// when the user downloaded the full database.
    private func platformPatch(gameName: String, systemID: String) -> MetadataPatch? {
        guard let match = LaunchBoxMetadataService.shared.bestMatch(for: gameName, systemID: systemID)
        else { return nil }

        var patch = MetadataPatch()
        patch.genre = match.genres
        patch.developer = match.developer
        patch.publisher = match.publisher
        patch.description = match.overview
        patch.esrb = match.esrb
        patch.players = match.maxPlayers
        patch.cooperative = match.cooperative
        patch.rating = match.communityRating
        patch.releaseDate = match.releaseDate
        patch.year = match.releaseYear
        if patch.year == nil, let releaseDate = match.releaseDate {
            patch.year = String(releaseDate.prefix(4))
        }
        return patch.isEmpty ? nil : patch
    }
}
