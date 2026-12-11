import Foundation

/// The on/off state of each metadata source.
///
/// A source that needs a key is off when the user did not give the key. A
/// source without a key is on when the user did not turn it off.
enum MetadataSourceSettings {

    private static func key(for source: MetadataSourceID) -> String {
        "metadata_source_enabled_\(source.rawValue)"
    }

    /// True when the source may send requests.
    @MainActor
    static func isEnabled(_ source: MetadataSourceID) -> Bool {
        switch source {
        case .launchbox, .libretro, .mame:
            // Local sources. They are always on.
            return true
        case .retroAchievements:
            // The user must log in. The service knows the state.
            return RetroAchievementsService.shared.isLoggedIn
        case .screenScraper:
            if let stored = storedState(for: source) { return stored }
            return MetadataCredentials.hasScreenScraperCredentials
        case .igdb:
            if let stored = storedState(for: source) { return stored }
            return false
        case .theGamesDB:
            if let stored = storedState(for: source) { return stored }
            return false
        case .mobyGames:
            if let stored = storedState(for: source) { return stored }
            return false
        case .wikidata:
            if let stored = storedState(for: source) { return stored }
            return false
        }
    }

    /// Turns a source on or off.
    @MainActor
    static func setEnabled(_ enabled: Bool, for source: MetadataSourceID) {
        AppSettings.setString(key(for: source), value: enabled ? "1" : "0")
    }

    /// The sources that the app may use now.
    @MainActor
    static var enabledSources: [MetadataSourceID] {
        MetadataSourceID.allCases.filter { isEnabled($0) }
    }

    // MARK: - The sources of the last run

    /// The key of the source set of the last finished run.
    private static let lastRunKey = "metadata_sources_last_run"

    /// A stable text value for a set of sources. The order of the list does
    /// not change the value.
    static func signature(of sources: [MetadataSourceID]) -> String {
        sources.map(\.rawValue).sorted().joined(separator: ",")
    }

    /// Saves the sources of a finished run.
    @MainActor
    static func noteRunCompleted(_ sources: [MetadataSourceID]) {
        AppSettings.setString(lastRunKey, value: signature(of: sources))
    }

    /// True when the user changed the sources after the last run.
    ///
    /// The settings page shows a hint with this value. A source that the user
    /// turned on sends its values only in a new run. The method also returns
    /// true when the app has no record of a run yet.
    @MainActor
    static var hasUnrunSourceChanges: Bool {
        guard let last = AppSettings.getString(lastRunKey, defaultValue: nil) else { return true }
        return last != signature(of: enabledSources)
    }

    /// The state that the user set. The method returns nil when the user did
    /// not set the state yet.
    private static func storedState(for source: MetadataSourceID) -> Bool? {
        guard let value = AppSettings.getString(key(for: source), defaultValue: nil) else { return nil }
        return value == "1"
    }
}
