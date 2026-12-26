import Foundation
import Translation

/// Translates Japanese text detected on game frames into a target language.
///
/// Uses Apple's Translation framework on macOS 15+. Successful translations
/// are cached in memory so repeated screens translate instantly with no
/// framework call.
///
/// If the Japanese → target language models are not installed on this Mac,
/// the engine falls back to the original Japanese text (not a fake marker),
/// so the pipeline never displays garbage. To get real English translation,
/// install the Japanese language models in System Settings → General →
/// Language & Region → Manage... → download Japanese.
@MainActor
final class TranslationEngine: ObservableObject {
    static let shared = TranslationEngine()

    /// In-memory cache: `"\(targetLanguage)|\(sourceText)"` → translated text.
    private var cache: [String: String] = [:]

    /// Reused framework session, recreated when the target language changes.
    private var session: TranslationSession?
    private var sessionTargetLanguage: String?

    private init() {}

    /// Clears the in-memory translation cache (e.g. when starting a new game).
    func clearCache() {
        cache.removeAll()
        session = nil
        sessionTargetLanguage = nil
    }

    // MARK: - Single translation

    /// Translates `text` from Japanese to `targetLanguage` (ISO 639-1).
    ///
    /// - Returns: The translated text, `""` for empty input, or the original
    ///   Japanese text when translation is unavailable or fails.
    func translate(_ text: String, to targetLanguage: String) async -> String {
        if text.isEmpty { return "" }

        let key = cacheKey(text, to: targetLanguage)
        if let cached = cache[key] { return cached }

        do {
            if #available(macOS 26.0, *) {
                if let translated = try await attemptFrameworkTranslation(text, to: targetLanguage) {
                    cache[key] = translated
                    return translated
                }
            } else {
                LoggerService.info(category: "Translation", "macOS < 26: Translation framework unavailable")
            }
        } catch {
            LoggerService.info(category: "Translation", "Framework translation failed: \(error.localizedDescription)")
        }

        // Fallback: return original Japanese text so we never show fake "[translated]" markers.
        return text
    }

    // MARK: - Batch translation

    /// Translates every region's `sourceText` and populates `translatedText`.
    ///
    /// The returned array preserves the order of `regions`. Cached translations
    /// are reused; uncached regions go through the framework's batch API.
    func translateBatch(_ regions: [TranslationTextRegion], to targetLanguage: String) async -> [TranslationTextRegion] {
        var results = regions

        for index in results.indices {
            let source = results[index].sourceText
            if source.isEmpty {
                results[index].translatedText = ""
            } else if let cached = cache[cacheKey(source, to: targetLanguage)] {
                results[index].translatedText = cached
            }
        }

        let pending = results.indices.filter {
            let source = results[$0].sourceText
            return !source.isEmpty && cache[cacheKey(source, to: targetLanguage)] == nil
        }
        guard !pending.isEmpty else { return results }

        do {
            if #available(macOS 26.0, *) {
                guard let session = try await self.session(for: targetLanguage) else {
                    LoggerService.info(category: "Translation", "Japanese → \(targetLanguage) models not installed")
                    // Fall back to single-translation path per region.
                    for index in pending {
                        results[index].translatedText = await translate(results[index].sourceText, to: targetLanguage)
                    }
                    return results
                }
                let requests = pending.map {
                    TranslationSession.Request(sourceText: results[$0].sourceText)
                }
                let responses = try await session.translations(from: requests)
                for (offset, index) in pending.enumerated() {
                    let translated = responses[offset].targetText
                    results[index].translatedText = translated
                    cache[cacheKey(results[index].sourceText, to: targetLanguage)] = translated
                }
            } else {
                LoggerService.info(category: "Translation", "macOS < 26: Translation framework unavailable")
                for index in pending {
                    results[index].translatedText = results[index].sourceText
                }
            }
        } catch {
            LoggerService.info(category: "Translation", "Batch translation failed: \(error.localizedDescription)")
            for index in pending {
                results[index].translatedText = await translate(results[index].sourceText, to: targetLanguage)
            }
        }

        return results
    }

    // MARK: - Translation framework

    /// Returns the shared session for `targetLanguage`, creating it when needed.
    /// Returns nil when the required language models are not installed.
    @available(macOS 26.0, *)
    private func session(for targetLanguage: String) async throws -> TranslationSession? {
        if let session, sessionTargetLanguage == targetLanguage { return session }

        let source = Locale.Language(languageCode: Locale.LanguageCode("ja"), script: nil, region: nil)
        let target = Locale.Language(languageCode: Locale.LanguageCode(targetLanguage), script: nil, region: nil)

        let availability = LanguageAvailability()
        let status = try await availability.status(from: source, to: target)
        guard status == .installed else {
            LoggerService.info(category: "Translation", "Japanese → \(targetLanguage) models not installed (status: \(status))")
            return nil
        }

        let newSession = TranslationSession(installedSource: source, target: target)
        self.session = newSession
        self.sessionTargetLanguage = targetLanguage
        LoggerService.info(category: "Translation", "Created TranslationSession for Japanese → \(targetLanguage)")
        return newSession
    }

    /// Attempts a single framework translation. Returns nil when unavailable.
    @available(macOS 26.0, *)
    private func attemptFrameworkTranslation(_ text: String, to targetLanguage: String) async throws -> String? {
        guard let session = try await self.session(for: targetLanguage) else { return nil }
        let response = try await session.translate(text)
        return response.targetText
    }

    // MARK: - Helpers

    private func cacheKey(_ text: String, to targetLanguage: String) -> String {
        "\(targetLanguage)|\(text)"
    }
}
