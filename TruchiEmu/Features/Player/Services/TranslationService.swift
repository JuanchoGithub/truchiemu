import Foundation

/// Japanese-game translation toggle.
///
/// Off by default — never persisted across sessions, so every time a game
/// launches translation starts disabled until the user enables it from the
/// toolbar. When off this is a pure boolean check with no frame processing,
/// so it adds zero cost to emulation speed or input latency.
/// The actual OCR/translation/render engine is intentionally not connected
/// here; wire it in later behind `isEnabled` so it only runs when enabled.
@MainActor
final class TranslationService: ObservableObject {
    static let shared = TranslationService()

    private static let targetLanguageKey = "translation.targetLanguage"

    /// Whether translation is active for the currently running game.
    /// Always starts `false`; not persisted so each new game session begins
    /// with translation disabled until the user toggles it on.
    @Published var isEnabled: Bool = false {
        didSet {
            LoggerService.info(category: "TranslationOverlay", "Translation toggle: \(isEnabled)")
        }
    }

    /// Target language code (ISO 639-1). Defaults to `"en"`.
    @Published var targetLanguage: String {
        didSet { AppSettings.setString(Self.targetLanguageKey, value: targetLanguage) }
    }

    private init() {
        self.targetLanguage = AppSettings.getString(Self.targetLanguageKey) ?? "en"
    }
}
