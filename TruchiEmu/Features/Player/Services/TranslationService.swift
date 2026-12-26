import Foundation

/// Game-text translation toggle.
///
/// Off by default — never persisted across sessions, so every time a game
// launches translation starts disabled until the user toggles it on from the
/// toolbar. When off this is a pure boolean check with no frame processing,
// so it adds zero cost to emulation speed or input latency.
@MainActor
final class TranslationService: ObservableObject {
    static let shared = TranslationService()

    private static let featureEnabledKey = "translation.featureEnabled"
    private static let sourceLanguageKey = "translation.sourceLanguage"
    private static let targetLanguageKey = "translation.targetLanguage"

    /// Whether the translation feature is enabled at all. Persisted so it
    /// survives app restarts. Controls whether the toolbar button shows.
    @Published var featureEnabled: Bool {
        didSet {
            AppSettings.setBool(Self.featureEnabledKey, value: featureEnabled)
            if !featureEnabled {
                isEnabled = false
            }
        }
    }

    /// Whether translation is active for the currently running game.
    /// Always starts `false`; not persisted so each new game session begins
    /// with translation disabled until the user toggles it on from the
    /// toolbar.
    @Published var isEnabled: Bool = false {
        didSet {
            LoggerService.info(category: "TranslationOverlay", "Translation toggle: \(isEnabled)")
        }
    }

    /// Source language code (ISO 639-1). `"auto"` lets Vision detect the
    /// language automatically; otherwise OCR is tuned to that language.
    @Published var sourceLanguage: String {
        didSet { AppSettings.setString(Self.sourceLanguageKey, value: sourceLanguage) }
    }

    /// Target language code (ISO 639-1). Defaults to the app's current UI language.
    /// Use `"app"` to always follow the app's current UI language.
    @Published var targetLanguage: String {
        didSet { AppSettings.setString(Self.targetLanguageKey, value: targetLanguage) }
    }

    /// Resolved target language code. If `targetLanguage` is `"app"`, resolves
    /// to the app's current UI language; otherwise returns `targetLanguage` as-is.
    var resolvedTargetLanguage: String {
        if targetLanguage == "app" {
            return LocalizationManager.shared.currentLanguage
        }
        return targetLanguage
    }

    private init() {
        self.featureEnabled = AppSettings.getBool(Self.featureEnabledKey, defaultValue: false)
        self.sourceLanguage = AppSettings.getString(Self.sourceLanguageKey) ?? "auto"
        // Default target language to "app" so it follows the app UI language
        self.targetLanguage = AppSettings.getString(Self.targetLanguageKey) ?? "app"
    }
}

/// Common languages offered in the UI, as (code, displayName) pairs.
/// Codes are ISO 639-1. Vision and Apple Translation support many more;
/// these are the most commonly needed ones.
let translationLanguages: [(code: String, name: String)] = [
    ("auto", "Auto-detect"),
    ("app", "App language"),
    ("en", "English"),
    ("es", "Spanish"),
    ("pt", "Portuguese"),
    ("ja", "Japanese"),
    ("fr", "French"),
    ("de", "German"),
    ("it", "Italian"),
    ("zh", "Chinese"),
    ("ko", "Korean"),
    ("ru", "Russian"),
    ("ar", "Arabic"),
]
