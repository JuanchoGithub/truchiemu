import Foundation

/// The related-games index of RetroAchievements.
///
/// RetroAchievements publishes "hubs": named lists of games, such as
/// "[Series - Castlevania]". Two games in one hub are related. The v2 API
/// gives the games of a hub, but it does not give the hubs of a game. The
/// index reads the hub list and the games of each hub, then answers without a
/// network call.
///
/// The index holds the series and the subseries hubs only. Those hubs name a
/// family of games. The other hubs name a developer, a publisher, a genre, or
/// a difficulty, and they are too wide for a strong "related" signal.
///
/// The first read sends about 1500 requests and takes about 27 minutes. The
/// v2 API allows 60 requests in one minute. The index stores its result on the
/// disk after each small batch, so a stopped read continues at the next run.
/// A complete index stays current for 30 days.
actor RetroAchievementsHubIndex {
    static let shared = RetroAchievementsHubIndex()

    /// The time that a complete index stays current.
    private static let refreshInterval: TimeInterval = 30 * 86_400
    /// The shortest time between two requests. The API allows 60 requests in
    /// one minute. The small extra time prevents a boundary error.
    private static let requestInterval: TimeInterval = 1.05
    private static let pageSize = 100
    private static let apiRoot = "https://api.retroachievements.org/v2"

    /// The result of a read of the index.
    enum Outcome: Equatable {
        /// The index is current. The app sends no request.
        case current
        /// The app read the index, or continued a stopped read.
        case updated
        /// The user stopped the run. The index holds the hubs that it read.
        case stopped
        /// A game started. The index holds the hubs that it read.
        case paused
        /// The app cannot read the index. The run goes on without it.
        case unavailable
    }

    private struct Hub: Codable {
        var id: Int
        var games: [Int]
    }

    private struct Snapshot: Codable {
        var version: Int = 1
        /// The IDs of the hubs that the index reads.
        var hubIDs: [Int] = []
        /// The hubs that the index already read.
        var hubs: [Hub] = []
        /// The hubs that the index read in the current round.
        var refreshed: [Int] = []
        /// The end time of the last complete read.
        var finishedAt: Date?
    }

    private var snapshot: Snapshot?
    /// The hubs of a game. The index builds it from `snapshot.hubs`.
    private var hubsByGame: [Int: [Int]]?
    /// The games of a hub. The index builds it from `snapshot.hubs`.
    private var gamesByHub: [Int: [Int]]?
    private var isSyncing = false
    private var lastRequestAt = Date.distantPast

    private init() {}

    // MARK: - Reading the index

    /// True when the index holds at least one hub.
    func hasData() -> Bool {
        loadIfNeeded()
        return !(snapshot?.hubs.isEmpty ?? true)
    }

    /// The IDs of the games that share a hub with the game.
    ///
    /// The method returns only the IDs in `libraryIDs`, so the value matches
    /// the games that the app can show. The method returns no ID when the
    /// index holds no hub of the game.
    func relatedIDs(for gameID: Int, within libraryIDs: Set<Int>, limit: Int = 400) -> [Int] {
        loadIfNeeded()
        guard let hubIDs = hubsByGame?[gameID], !hubIDs.isEmpty else { return [] }

        var result = Set<Int>()
        for hubID in hubIDs {
            guard let games = gamesByHub?[hubID] else { continue }
            for id in games where id != gameID && libraryIDs.contains(id) {
                result.insert(id)
                if result.count >= limit { break }
            }
            if result.count >= limit { break }
        }
        return result.sorted()
    }

    // MARK: - Sync

    /// Reads the index when it is missing or older than 30 days.
    ///
    /// The method continues an incomplete read. The caller shows the progress
    /// with `progress(done, total)`.
    func syncIfNeeded(
        progress: @escaping @Sendable (Int, Int) async -> Void
    ) async -> Outcome {
        guard !isSyncing else { return .current }
        isSyncing = true
        defer { isSyncing = false }
        loadIfNeeded()
        // The index of an earlier run stays in memory when the new read
        // fails. It holds valid relations, even when it is old.
        let previous = snapshot

        if let snapshot, let finishedAt = snapshot.finishedAt,
           Date().timeIntervalSince(finishedAt) < Self.refreshInterval {
            return .current
        }

        // An incomplete index continues, so a stopped read keeps its work. A
        // complete index that is older than 30 days reads the hubs again. The
        // old values stay in the index until a hub is read again, so a
        // stopped refresh does not remove the signal.
        if snapshot == nil { snapshot = Snapshot() }
        guard var current = snapshot else { return .unavailable }
        let needsRefresh = previous?.finishedAt != nil
        if needsRefresh {
            current.refreshed = []
            current.hubIDs = []
            current.finishedAt = nil
            snapshot = current
            save()
        }

        let key = await MainActor.run { RetroAchievementsService.shared.webApiKeyValue }
        guard !key.isEmpty else {
            MetadataLog.info(.retroAchievements, "The hub index has no API key. The app sends no request.")
            return .unavailable
        }

        // The hub list. The list is large and the app keeps it in the index,
        // so the next run reads only the hubs that are missing.
        if current.hubIDs.isEmpty {
            LoggerService.info(category: "Metadata",
                "The hub index reads the list of RetroAchievements hubs.")
            guard let hubIDs = await readHubList(key: key) else {
                return await endWithoutList(previous)
            }
            guard !hubIDs.isEmpty else {
                // An empty list is not a complete index. The app tries again
                // at the next run.
                LoggerService.info(category: "Metadata",
                    "The hub list is empty. The app uses the index of an earlier run.")
                return await endWithoutList(previous)
            }
            current.hubIDs = hubIDs
            snapshot = current
            save()
            LoggerService.info(category: "Metadata",
                "The hub index holds \(hubIDs.count) series hubs. It reads the games of each hub.")
        }

        let refreshed = Set(current.refreshed)
        let total = max(current.hubIDs.count, 1)
        await progress(refreshed.count, total)

        for hubID in current.hubIDs where !refreshed.contains(hubID) {
            if await MetadataRateLimiter.shared.stopRequested() {
                save()
                LoggerService.info(category: "Metadata",
                    "The user stopped the hub index after \(current.refreshed.count) of \(current.hubIDs.count) hubs.")
                return .stopped
            }
            if await MainActor.run(body: { RunningGamesTracker.shared.isGameRunning }) {
                save()
                LoggerService.info(category: "Metadata",
                    "A game started. The hub index stops after \(current.refreshed.count) of \(current.hubIDs.count) hubs.")
                return .paused
            }

            guard let games = await readHubGames(hubID, key: key) else {
                // The app keeps the hubs that it read. The next run continues
                // at the hub that failed.
                save()
                if await MetadataRateLimiter.shared.stopRequested() { return .stopped }
                return .unavailable
            }
            if let index = current.hubs.firstIndex(where: { $0.id == hubID }) {
                current.hubs[index].games = games
            } else {
                current.hubs.append(Hub(id: hubID, games: games))
            }
            current.refreshed.append(hubID)
            snapshot = current
            // A short batch keeps the work of a long read.
            if current.refreshed.count % 20 == 0 {
                save()
                LoggerService.info(category: "Metadata",
                    "The hub index read \(current.refreshed.count) of \(current.hubIDs.count) hubs.")
            }
            await progress(current.refreshed.count, total)
        }

        if needsRefresh {
            // The service may remove a hub. The hub no longer describes a
            // family, so the index drops it.
            let live = Set(current.hubIDs)
            current.hubs.removeAll { !live.contains($0.id) }
        }
        current.finishedAt = Date()
        snapshot = current
        save()
        LoggerService.info(category: "Metadata",
            "The hub index is complete: \(current.hubs.count) hubs with \(current.hubs.reduce(0) { $0 + $1.games.count }) game entries. The index stays current for 30 days.")
        return .updated
    }

    private func endWithoutList(_ previous: Snapshot?) async -> Outcome {
        // The hub list is the base of the index. A partial list is not
        // useful, so the app does not store it. The index of an earlier run
        // stays available.
        snapshot = previous ?? Snapshot()
        rebuildMaps()
        if await MetadataRateLimiter.shared.stopRequested() { return .stopped }
        return .unavailable
    }

    // MARK: - Requests

    /// Reads the list of the series and subseries hubs.
    private func readHubList(key: String) async -> [Int]? {
        var hubIDs: [Int] = []
        var page = 1
        var lastPage = 1

        repeat {
            guard let url = URL(string:
                "\(Self.apiRoot)/hubs?page%5Bsize%5D=\(Self.pageSize)&page%5Bnumber%5D=\(page)&sort=gamesCount&fields%5Bhubs%5D=title")
            else { return nil }
            let (status, object) = await getJSON(url, key: key)
            guard status == 200, let object,
                  let data = object["data"] as? [[String: Any]]
            else { return nil }

            for item in data {
                guard let id = Self.intID(item["id"]),
                      let attributes = item["attributes"] as? [String: Any],
                      let title = attributes["title"] as? String,
                      Self.isRelatedHub(title)
                else { continue }
                hubIDs.append(id)
            }

            lastPage = Self.lastPage(in: object)
            page += 1
        } while page <= lastPage

        return hubIDs
    }

    /// Reads all the games of one hub.
    private func readHubGames(_ hubID: Int, key: String) async -> [Int]? {
        var gameIDs: [Int] = []
        var page = 1
        var lastPage = 1

        repeat {
            guard let url = URL(string:
                "\(Self.apiRoot)/hubs/\(hubID)/games?page%5Bsize%5D=\(Self.pageSize)&page%5Bnumber%5D=\(page)&fields%5Bgames%5D=")
            else { return nil }
            let (status, object) = await getJSON(url, key: key)
            guard status == 200, let object,
                  let data = object["data"] as? [[String: Any]]
            else { return nil }

            for item in data {
                guard let id = Self.intID(item["id"]) else { continue }
                gameIDs.append(id)
            }

            lastPage = Self.lastPage(in: object)
            page += 1
        } while page <= lastPage

        return gameIDs
    }

    /// Sends one request and returns the answer as JSON.
    ///
    /// The method waits between two requests, so the app stays below the limit
    /// of 60 requests per minute. A `429` answer makes the rate limiter wait
    /// longer. The method returns no answer when the user stops the run, when
    /// the app has no allowance, or when the request failed.
    private func getJSON(_ url: URL, key: String) async -> (status: Int, object: [String: Any]?) {
        for _ in 0..<5 {
            if await MetadataRateLimiter.shared.stopRequested() { return (0, nil) }
            await pauseBetweenRequests()

            guard case .ok = await MetadataRateLimiter.shared.acquire(.retroAchievements) else {
                return (0, nil)
            }

            var request = URLRequest(url: url)
            request.timeoutInterval = 60
            request.setValue("TruchiEmu/1.0", forHTTPHeaderField: "User-Agent")
            request.setValue(key, forHTTPHeaderField: "X-API-Key")

            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 429 {
                    await MetadataRateLimiter.shared.noteFailure(.retroAchievements, status: 429)
                    MetadataLog.info(.retroAchievements,
                        "Answer 429. The hub index waits before the next request.")
                    continue
                }
                guard (200..<300).contains(status) else {
                    await MetadataRateLimiter.shared.noteFailure(.retroAchievements, status: status)
                    MetadataLog.info(.retroAchievements,
                        "The hub index request failed with \(status).")
                    return (status, nil)
                }
                await MetadataRateLimiter.shared.noteSuccess(.retroAchievements)
                return (status, try? JSONSerialization.jsonObject(with: data) as? [String: Any])
            } catch {
                await MetadataRateLimiter.shared.noteFailure(.retroAchievements)
                MetadataLog.info(.retroAchievements,
                    "The hub index request failed: \(error.localizedDescription)")
                return (0, nil)
            }
        }
        return (429, nil)
    }

    /// Waits until the time between two requests is long enough.
    private func pauseBetweenRequests() async {
        let wait = Self.requestInterval - Date().timeIntervalSince(lastRequestAt)
        if wait > 0 {
            let deadline = Date().addingTimeInterval(wait)
            while Date() < deadline {
                if await MetadataRateLimiter.shared.stopRequested() { return }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        lastRequestAt = Date()
    }

    // MARK: - Parsing

    /// True when the title of the hub names a family of games.
    ///
    /// The "[Series Hacks - ...]" hubs are fangames and hacks, not the games
    /// of the family. The app leaves them out.
    private static func isRelatedHub(_ title: String) -> Bool {
        title.hasPrefix("[Series - ") || title.hasPrefix("[Subseries - ")
    }

    /// The integer value of an ID field. The API sends the IDs as strings.
    private static func intID(_ value: Any?) -> Int? {
        if let text = value as? String { return Int(text) }
        if let number = value as? Int { return number }
        if let number = value as? NSNumber { return number.intValue }
        return nil
    }

    private static func lastPage(in object: [String: Any]) -> Int {
        guard let meta = object["meta"] as? [String: Any],
              let page = meta["page"] as? [String: Any],
              let last = page["lastPage"] as? Int
        else { return 1 }
        return max(last, 1)
    }

    // MARK: - Disk

    /// The file of the index.
    private static let fileURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let folder = base
            .appendingPathComponent("TruchiEmu", isDirectory: true)
            .appendingPathComponent("Metadata", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("ra-hub-index.json")
    }()

    private func loadIfNeeded() {
        guard snapshot == nil else { return }
        guard let data = try? Data(contentsOf: Self.fileURL) else {
            snapshot = Snapshot()
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        snapshot = (try? decoder.decode(Snapshot.self, from: data)) ?? Snapshot()
        rebuildMaps()
    }

    /// Builds the maps of the games and the hubs from the snapshot.
    private func rebuildMaps() {
        guard let snapshot else { return }
        var byGame: [Int: [Int]] = [:]
        var byHub: [Int: [Int]] = [:]
        for hub in snapshot.hubs {
            byHub[hub.id] = hub.games
            for gameID in hub.games {
                byGame[gameID, default: []].append(hub.id)
            }
        }
        hubsByGame = byGame
        gamesByHub = byHub
    }

    /// Writes the index.
    private func save() {
        guard let snapshot else { return }
        rebuildMaps()

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(snapshot) else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
    }
}
