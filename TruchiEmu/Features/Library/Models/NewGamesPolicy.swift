import Foundation

// Single source of truth for the "New games" library feature.
//
// A game is "new" when the feature is enabled, the user did not mark it as
// seen, and its dateAdded is inside the active window. New games float to the
// top of the library (newest first) and show the NEW badge.
//
// Settings live in AppSettings so both the library pipeline and the views
// read the same values:
//   - newGamesEnabled       Bool, default true
//   - newGamesDurationHours Int, default 48 (1 day = 24, 2 days = 48, 7 days = 168)
@MainActor
enum NewGamesPolicy {
    static let enabledKey = "newGamesEnabled"
    static let durationHoursKey = "newGamesDurationHours"
    static let defaultDurationHours = 48
    /// Fixed duration presets, in hours: 1 day, 2 days, 7 days.
    static let presetHours: [Int] = [24, 48, 168]
    /// Custom duration bounds, in days.
    static let customDaysRange: ClosedRange<Int> = 1...365

    static var isEnabled: Bool {
        AppSettings.getBool(enabledKey, defaultValue: true)
    }

    static var durationHours: Int {
        let hours = AppSettings.getInt(durationHoursKey, defaultValue: defaultDurationHours)
        return hours > 0 ? hours : defaultDurationHours
    }

    /// Cutoff date for the current window. Games with dateAdded >= cutoff are new.
    static func cutoff(now: Date = Date()) -> Date {
        now.addingTimeInterval(-Double(durationHours) * 3600)
    }

    /// True when the game shows the NEW badge and floats to the top.
    static func isNew(_ rom: ROM, now: Date = Date()) -> Bool {
        guard isEnabled, !rom.isNewSeen else { return false }
        return rom.dateAdded >= cutoff(now: now)
    }

    /// Posts after the user changes the enable flag or the duration.
    static func postSettingsChanged() {
        NotificationCenter.default.post(name: .newGamesSettingsChanged, object: nil)
    }
}

extension Notification.Name {
    static let newGamesSettingsChanged = Notification.Name("newGamesSettingsChanged")
}
