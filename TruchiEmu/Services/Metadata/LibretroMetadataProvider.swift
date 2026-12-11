import Foundation

/// Reads the metadata of a game from the libretro database.
///
/// The libretro database is a local file. The provider sends no request.
@MainActor
final class LibretroMetadataProvider: MetadataProvider {
    static let shared = LibretroMetadataProvider()

    let id = MetadataSourceID.libretro

    var isConfigured: Bool { true }

    private init() {}

    func fetch(for rom: ROM) async -> MetadataPatch? {
        guard let systemID = rom.systemID, let crc = rom.crc32, !crc.isEmpty else {
            MetadataLog.debug(id, "The game '\(rom.displayName)' has no system or no CRC. The source reads no game.")
            return nil
        }
        await LibretroMetadataLibrary.shared.ensureLoaded(for: systemID)
        guard let supplement = await LibretroMetadataLibrary.shared.lookup(crc: crc, systemID: systemID)
        else {
            MetadataLog.debug(id, "The database has no CRC \(crc) for the system \(systemID).")
            return nil
        }

        var patch = MetadataPatch()
        patch.genre = supplement.genre
        patch.developer = supplement.developer
        patch.publisher = supplement.publisher
        patch.players = supplement.players
        patch.year = supplement.releaseyear
        if let year = supplement.releaseyear {
            patch.releaseDate = year
        }

        // The country of origin has no field in the app. The app does not
        // store it.
        return patch.isEmpty ? nil : patch
    }
}
