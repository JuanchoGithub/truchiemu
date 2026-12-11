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
        progress = 0
        processedCount = 0
        updatedCount = 0
        status = text("metadata.enrichment.starting")

        let games = library.roms.filter { !$0.isHidden && !$0.isBios && $0.category == "game" }
        LoggerService.info(category: "Metadata",
            "The run starts: \(games.count) games, sources in request order \(providers.map { $0.id.rawValue }.joined(separator: ", ")), only missing: \(onlyMissing).")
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

        for rom in games {
            if cancelRequested { break }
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

            if didChange {
                library.updateROM(updated, persist: false, silent: true)
                changed += 1
                changedIDs.append(updated.id)
                updatedCount = changed
            }

            processedCount += 1
            progress = Double(processedCount) / Double(total)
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

        progress = 1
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
        if cancelRequested {
            status = text("metadata.enrichment.cancelled")
        } else if !rejected.isEmpty {
            status = text("metadata.enrichment.rejectedKey")
                .replacingOccurrences(of: "{count}", with: "\(changed)")
                .replacingOccurrences(of: "{sources}",
                    with: rejected.map(\.displayName).sorted().joined(separator: ", "))
        } else if !exhausted.isEmpty {
            status = text("metadata.enrichment.dailyCap")
                .replacingOccurrences(of: "{count}", with: "\(changed)")
        } else {
            status = text("metadata.enrichment.done")
                .replacingOccurrences(of: "{count}", with: "\(changed)")
        }
        return changed
    }

    /// Stops the run.
    func cancel() {
        cancelRequested = true
    }
}
