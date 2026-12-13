import Foundation

/// Reads the metadata of a game from RetroAchievements.
///
/// The provider uses the raw answer that the service already stored on the
/// disk. This path sends no request. The provider only calls the server when
/// the disk holds no file for the game.
@MainActor
final class RetroAchievementsMetadataProvider: MetadataProvider {
    static let shared = RetroAchievementsMetadataProvider()

    let id = MetadataSourceID.retroAchievements

    var isConfigured: Bool {
        // The provider reads the raw answer of an earlier run from the disk.
        // The disk holds the answer of the games that the service read. The
        // provider only needs a login for the games that the disk does not
        // hold.
        RetroAchievementsService.shared.isLoggedIn || hasCachedGameData
    }

    /// True when the folder of the service holds the answer of at least one
    /// game.
    private var hasCachedGameData: Bool {
        let folder = RetroAchievementsService.sharedGameDataFolder
        let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        return files?.contains { $0.pathExtension == "json" } ?? false
    }

    private init() {}

    func fetch(for rom: ROM) async -> MetadataPatch? {
        guard let gameID = rom.raGameId, gameID > 0 else {
            MetadataLog.debug(id, "The game '\(rom.displayName)' has no RetroAchievements number.")
            return nil
        }

        // The disk holds the raw answer of an earlier run. Use it first.
        if let response = loadCachedResponse(gameID: gameID) {
            let patch = Self.patch(from: response)
            if !patch.isEmpty {
                MetadataLog.debug(id, "The disk holds the game \(gameID). The source sends no request.")
                return patch
            }
        }

        guard isConfigured else {
            MetadataLog.info(id, "The user is not logged in and the disk holds no game \(gameID).")
            return nil
        }
        guard case .ok = await MetadataRateLimiter.shared.acquire(id) else {
            MetadataLog.info(id, "The source sends no request. The allowance is gone, the source is blocked, or the run is stopped.")
            return nil
        }

        var components = URLComponents(string: "https://retroachievements.org/API/API_GetGameInfoAndUserProgress.php")!
        components.queryItems = [
            URLQueryItem(name: "g", value: String(gameID)),
            URLQueryItem(name: "u", value: RetroAchievementsService.shared.username ?? ""),
            URLQueryItem(name: "y", value: RetroAchievementsService.shared.webApiKeyValue),
            URLQueryItem(name: "a", value: "1")
        ]

        guard let url = components.url else {
            await MetadataRateLimiter.shared.noteFailure(id)
            return nil
        }

        MetadataLog.info(id, "GET the game \(gameID) from RetroAchievements.")
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            MetadataLog.debug(id, "Answer \(status): \(MetadataLog.body(data))")
            if status == 429 {
                await MetadataRateLimiter.shared.noteFailure(id, status: 429)
                MetadataLog.info(id, "Answer 429. The run stops for today.")
                return nil
            }
            guard httpOK(response) else {
                await MetadataRateLimiter.shared.noteFailure(id, status: (response as? HTTPURLResponse)?.statusCode)
                MetadataLog.info(id, "The server rejected the request with \(status): \(MetadataLog.body(data))")
                return nil
            }
            await MetadataRateLimiter.shared.noteSuccess(id)

            // Store the raw answer so the next run needs no request.
            let fileURL = RetroAchievementsService.sharedGameDataFolder
                .appendingPathComponent("\(gameID).json")
            try? data.write(to: fileURL)

            let decoded = try JSONDecoder().decode(RAGameResponse.self, from: data)
            return Self.patch(from: decoded)
        } catch {
            await MetadataRateLimiter.shared.noteFailure(id)
            MetadataLog.info(id, "The request failed: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Disk cache

    private func loadCachedResponse(gameID: Int) -> RAGameResponse? {
        let fileURL = RetroAchievementsService.sharedGameDataFolder
            .appendingPathComponent("\(gameID).json")
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(RAGameResponse.self, from: data)
    }

    // MARK: - Mapping

    /// Builds a patch from the answer of the service.
    static func patch(from response: RAGameResponse) -> MetadataPatch {
        var patch = MetadataPatch()

        if let genre = response.Genre?.trimmingCharacters(in: .whitespacesAndNewlines),
           !genre.isEmpty {
            patch.genre = genre
            patch.subgenres = genre
        }
        if let developer = response.Developer?.trimmingCharacters(in: .whitespacesAndNewlines),
           !developer.isEmpty {
            patch.developer = developer
        }
        if let publisher = response.Publisher?.trimmingCharacters(in: .whitespacesAndNewlines),
           !publisher.isEmpty {
            patch.publisher = publisher
        }
        if let released = response.Released?.trimmingCharacters(in: .whitespacesAndNewlines),
           !released.isEmpty {
            patch.releaseDate = released
            patch.year = String(released.prefix(4))
        }
        return patch
    }

    private func httpOK(_ response: URLResponse) -> Bool {
        guard let http = response as? HTTPURLResponse else { return true }
        return (200..<300).contains(http.statusCode)
    }
}
