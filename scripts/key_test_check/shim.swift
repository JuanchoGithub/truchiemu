// Minimal stand-ins for the app types that `MetadataKeyTester` uses.
//
// The harness compiles the real tester files. These types keep the same API
// as the app types, so the harness measures the real behaviour.

import Foundation

// MARK: - Settings

enum AppSettings {
    private static var store: [String: String] = [:]

    static func getString(_ key: String, defaultValue: String? = nil) -> String? {
        store[key] ?? defaultValue
    }

    static func setString(_ key: String, value: String?) {
        store[key] = value
    }

    static func getData(_ key: String) -> Data? { nil }
    static func setData(_ key: String, value: Data) {}
}

// MARK: - Texts

final class LocalizationManager {
    static let shared = LocalizationManager()
    func localized(_ key: String) -> String { key }
}

// MARK: - Services

final class LoggerService {
    static func info(_ message: String) { print("LOG \(message)") }
    static func info(category: String, _ message: String) { print("LOG [\(category)] \(message)") }
    static func debug(_ message: String) { print("DBG \(message)") }
    static func debug(category: String, _ message: String) { print("DBG [\(category)] \(message)") }
}

final class BoxArtService {
    static let shared = BoxArtService()

    struct ScreenScraperCredentials: Codable {
        var username: String
        var password: String
    }

    var credentials: ScreenScraperCredentials?
}

@MainActor
final class RetroAchievementsService {
    static let shared = RetroAchievementsService()
    var username: String?
    var webApiKeyValue: String = ""
}

@MainActor
final class LaunchBoxSnapshotService {
    static let shared = LaunchBoxSnapshotService()
    var isAvailable: Bool { true }
    var gameCount: Int { 0 }
}

@MainActor
final class MAMEUnifiedService {
    static let shared = MAMEUnifiedService()

    struct Database {
        var metadata = Metadata()
    }

    struct Metadata {
        var totalEntries: Int = 0
    }

    var database: Database?
    func ensureLoaded() async {}
}
