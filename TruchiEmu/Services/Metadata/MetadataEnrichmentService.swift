import Foundation
import Combine

/// Reads the metadata of the library from the sources and writes the values
/// into the games.
///
/// The service only runs when the user starts it. The service never runs in
/// the background, so the app never sends requests without the user's
/// knowledge. The service stops when the user starts a game.
@MainActor
final class MetadataEnrichmentService: ObservableObject {
    static let shared = MetadataEnrichmentService()

    @Published private(set) var isRunning = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var status: String = ""
    @Published private(set) var processedCount = 0
    @Published private(set) var updatedCount = 0
    @Published private(set) var lastRunDate: Date?

    private var cancelRequested = false

    /// The game and the source of the current request. The watchdog writes
    /// them into the log when the run does not move.
    private var currentGameName = ""
    private var currentSource: MetadataSourceID?
    /// The long step that the run does now, when it does not read a game.
    private var currentPhase = ""
    /// The small detail of the current phase, such as "120 of 1450 hubs".
    private var phaseDetail = ""

    private init() {}

    /// The text of the status line. The value comes from the translation
    /// files.
    private func text(_ key: String) -> String {
        LocalizationManager.shared.localized(key)
    }

    /// The providers that the app can use.
    static func providers(for sources: [MetadataSourceID]) -> [MetadataProvider] {
        var result: [MetadataProvider] = []
        for source in sources {
            switch source {
            case .launchbox: result.append(LaunchBoxMetadataProvider.shared)
            case .libretro: result.append(LibretroMetadataProvider.shared)
            case .screenScraper: result.append(ScreenScraperMetadataProvider.shared)
            case .igdb: result.append(IGDBMetadataProvider.shared)
            case .theGamesDB: result.append(TheGamesDBMetadataProvider.shared)
            case .mobyGames: result.append(MobyGamesMetadataProvider.shared)
            case .wikidata: result.append(WikidataMetadataProvider.shared)
            case .retroAchievements: result.append(RetroAchievementsMetadataProvider.shared)
            case .mame: continue
            }
        }
        return result
    }

    /// Reads the metadata of every game of the library.
    ///
    /// The method returns the number of games that changed.
    @discardableResult
    func enrich(
        library: ROMLibrary,
        sources: [MetadataSourceID],
        onlyMissing: Bool = true
    ) async -> Int {
        guard !isRunning else { return 0 }
        // The best source answers first. The report of a value names the
        // source that wrote it. A source with a lower priority then cannot add
        // a value, so the run sends no request to it. The rule keeps the
        // number of requests low and gets the values of the new sources first.
        let providers = Self.providers(for: sources)
            .filter { $0.isConfigured }
            .sorted { $0.id.priority > $1.id.priority }
        guard !providers.isEmpty else {
            LoggerService.info(category: "Metadata", "The run has no ready source. The run sends no request.")
            status = text("metadata.enrichment.noSources")
            return 0
        }

        isRunning = true
        cancelRequested = false
        // A stop of an earlier run must not stop this run.
        await MetadataRateLimiter.shared.clearStop()
        progress = 0
        processedCount = 0
        updatedCount = 0
        status = text("metadata.enrichment.starting")

        let games = library.roms.filter { !$0.isHidden && !$0.isBios && $0.category == "game" }
        LoggerService.info(category: "Metadata",
            "The run starts: \(games.count) games, sources in request order \(providers.map { $0.id.rawValue }.joined(separator: ", ")), only missing: \(onlyMissing).")

        // The watchdog writes a line when the run does not move. Without the
        // line the user cannot tell a long wait from a stop, and the log file
        // holds no reason for the wait.
        let watchdog = Task { @MainActor [weak self] in
            var lastCount = -1
            var sameCount = 0
            var lastLog = Date.distantPast
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self, self.isRunning else { return }
                if self.processedCount == lastCount {
                    sameCount += 1
                } else {
                    sameCount = 0
                    lastCount = self.processedCount
                }
                // One line each minute is enough. More lines hide the reason.
                guard sameCount >= 2,
                      Date().timeIntervalSince(lastLog) >= 60
                else { continue }
                lastLog = Date()
                let place = self.currentPhase.isEmpty
                    ? "game '\(self.currentGameName)', source \(self.currentSource?.rawValue ?? "none")"
                    : self.currentPhase
                LoggerService.info(category: "Metadata",
                    "The run does not move: \(self.processedCount) of \(games.count) games, \(place). \(self.phaseDetail). The app waits for the answer of the source or for the end of a backoff.")
            }
        }
        defer { watchdog.cancel() }
        let total = max(games.count, 1)
        var changed = 0
        var paused = false
        var changedIDs: [UUID] = []
        // The sources that used their daily allowance. The run sends no
        // request to them again.
        var exhausted: Set<MetadataSourceID> = []
        // The sources that refused the credentials. The run sends no request
        // to them again.
        var rejected: Set<MetadataSourceID> = []

        let raEnabled = providers.contains { $0.id == .retroAchievements }
        // The hub read is the first part of the run. The progress bar shows
        // it, so the bar does not stay at zero for many minutes.
        let hubPhaseShare = raEnabled ? 0.25 : 0.0
        let libraryRAIDs = Set(games.compactMap(\.raGameId).filter { $0 > 0 })
        if raEnabled {
            // The related-games signal needs the hub index. The read comes
            // first, so the run writes the relations in the same pass. The
            // index sends many requests only on the first run and after 30
            // days. A stopped read continues at the next run.
            currentPhase = "read of the RetroAchievements hubs"
            phaseDetail = ""
            status = text("metadata.enrichment.hubIndexStart")
            let outcome = await RetroAchievementsHubIndex.shared.syncIfNeeded { [weak self] done, all in
                await MainActor.run {
                    guard let self else { return }
                    self.phaseDetail = "\(done) of \(all) hubs"
                    self.progress = Double(done) / Double(max(all, 1)) * hubPhaseShare
                    self.status = self.text("metadata.enrichment.hubIndex")
                        .replacingOccurrences(of: "{done}", with: "\(done)")
                        .replacingOccurrences(of: "{total}", with: "\(all)")
                }
            }
            currentPhase = ""
            phaseDetail = ""
            if outcome == .stopped {
                cancelRequested = true
            } else if outcome == .paused {
                paused = true
            }
        }
        let hubDataReady = raEnabled
            ? await RetroAchievementsHubIndex.shared.hasData()
            : false

        for rom in games {
            if cancelRequested { break }
            if paused { break }
            if RunningGamesTracker.shared.isGameRunning {
                status = text("metadata.enrichment.paused")
                paused = true
                break
            }

            var updated = rom
            var didChange = false

            for provider in providers {
                if cancelRequested { break }
                if exhausted.contains(provider.id) { continue }
                // The run sends no request to a source that cannot add a
                // value to the game. The rule keeps the number of requests
                // low.
                if onlyMissing, !MetadataMergeService.canAdd(provider.id, to: updated) { continue }

                currentSource = provider.id
                currentGameName = updated.displayName
                guard let patch = await provider.fetch(for: updated) else {
                    if await MetadataRateLimiter.shared.dailyCapReached(provider.id) {
                        exhausted.insert(provider.id)
                        if await MetadataRateLimiter.shared.stopReason(provider.id) == .credentials {
                            rejected.insert(provider.id)
                        }
                    }
                    continue
                }
                let merged = MetadataMergeService.apply(patch, from: provider.id, to: updated)
                if merged != updated {
                    updated = merged
                    didChange = true
                }
            }

            // The hubs give the games of the same series. The index answers
            // from the disk, so the value costs no request.
            if hubDataReady, let raID = updated.raGameId, raID > 0 {
                let related = await RetroAchievementsHubIndex.shared
                    .relatedIDs(for: raID, within: libraryRAIDs)
                if !related.isEmpty {
                    let merged = Self.withRelatedGames(related, in: updated)
                    if merged != updated {
                        updated = merged
                        didChange = true
                    }
                }
            }

            if didChange {
                library.updateROM(updated, persist: false, silent: true)
                changed += 1
                changedIDs.append(updated.id)
                updatedCount = changed
            }
            currentSource = nil

            processedCount += 1
            progress = hubPhaseShare
                + Double(processedCount) / Double(total) * (1 - hubPhaseShare)
            status = text("metadata.enrichment.progress")
                .replacingOccurrences(of: "{count}", with: "\(processedCount)")
                .replacingOccurrences(of: "{total}", with: "\(games.count)")

            // Give the app a chance to draw and to stop the run.
            try? await Task.sleep(nanoseconds: 1_000_000)
        }

        if changed > 0 {
            // The values of the metadata are in the memory of the store. The
            // flush writes them into the database.
            LibraryMetadataStore.shared.flushDirtyToSwiftData()
            library.saveROMsToDatabase(only: changedIDs)
        }

        // The progress bar shows a complete run only when the run reached the
        // last game. A stopped or paused run keeps its position.
        if !cancelRequested && !paused {
            progress = 1
        }
        isRunning = false
        lastRunDate = Date()
        // A run that the user stopped, or that a game stopped, does not hold
        // the values of every game. The hint stays, so the user can start the
        // run again.
        if !cancelRequested && !paused {
            MetadataSourceSettings.noteRunCompleted(sources)
        }
        LoggerService.info(category: "Metadata",
            "The run ends: \(changed) of \(games.count) games changed, stopped: \(cancelRequested), paused: \(paused), sources without allowance: \(exhausted.map { $0.rawValue }.joined(separator: ", ")), sources that refused the key: \(rejected.map { $0.rawValue }.joined(separator: ", ")).")
        currentSource = nil
        currentGameName = ""
        if cancelRequested {
            status = text("metadata.enrichment.cancelled")
        } else if paused {
            status = text("metadata.enrichment.paused")
        } else if !rejected.isEmpty {
            status = text("metadata.enrichment.rejectedKey")
                .replacingOccurrences(of: "{count}", with: "\(changed)")
                .replacingOccurrences(of: "{sources}",
                    with: rejected.map(\.displayName).sorted().joined(separator: ", "))
        } else if !exhausted.isEmpty {
            status = text("metadata.enrichment.dailyCap")
                .replacingOccurrences(of: "{count}", with: "\(changed)")
                .replacingOccurrences(of: "{sources}",
                    with: exhausted.map(\.displayName).sorted().joined(separator: ", "))
        } else {
            status = text("metadata.enrichment.done")
                .replacingOccurrences(of: "{count}", with: "\(changed)")
        }
        return changed
    }

    /// Writes the IDs of the related RetroAchievements games into a game.
    ///
    /// The value belongs to its own key in `similarGameIDs`, so it never
    /// replaces the list of another source.
    private static func withRelatedGames(_ ids: [Int], in rom: ROM) -> ROM {
        var updated = rom
        var meta = updated.metadata ?? ROMMetadata()
        var map = meta.similarGameIDs ?? [:]
        let source = MetadataSourceID.retroAchievements.rawValue
        guard map[source] != ids else { return rom }
        map[source] = ids
        meta.similarGameIDs = map
        var sources = meta.metadataSources ?? [:]
        sources[MetadataMergeService.Field.similarGameIDs] = source
        meta.metadataSources = sources
        updated.metadata = meta
        return updated
    }

    /// Stops the run.
    ///
    /// The method stops the waits of the rate limiter too. A single long wait
    /// would delay the stop for minutes, and the button would look broken. A
    /// request that the app already sent finishes, and its answer is used.
    func cancel() {
        guard isRunning, !cancelRequested else { return }
        cancelRequested = true
        LoggerService.info(category: "Metadata",
            "The user stopped the run at game '\(currentGameName)'.")
        Task { await MetadataRateLimiter.shared.requestStop() }
    }
}
