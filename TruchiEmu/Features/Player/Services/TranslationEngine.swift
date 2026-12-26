import Foundation
import Translation

/// Translates text detected on game frames from any source language to any
/// target language using Apple's Translation framework.
///
/// Successful translations are cached in memory so repeated screens translate
/// instantly with no framework call. Cache is keyed by source|target|text.
///
/// If the required language models are not installed on this Mac, the engine
/// falls back to the original source text (not a fake marker), so the
/// pipeline never displays garbage. Install language models in System
/// Settings → General → Language & Region → Manage... → download the
/// languages you need.
@MainActor
final class TranslationEngine: ObservableObject {
    static let shared = TranslationEngine()

    /// In-memory cache: `"\(source)|\(target)|\(text)"` → translated text.
    private var cache: [String: String] = [:]

    /// Reused framework session, recreated when the source/target pair changes.
    private var session: TranslationSession?
    private var sessionSourceLanguage: String?
    private var sessionTargetLanguage: String?

    private init() {}

    /// Clears the in-memory translation cache (e.g. when starting a new game).
    func clearCache() {
        cache.removeAll()
        session = nil
        sessionSourceLanguage = nil
        sessionTargetLanguage = nil
    }

    // MARK: - Single translation

    /// Translates `text` from `sourceLanguage` to `targetLanguage` (ISO 639-1).
    ///
    /// - Returns: The translated text, `""` for empty input, or the original
    ///   source text when translation is unavailable or fails.
    func translate(_ text: String, from sourceLanguage: String, to targetLanguage: String) async -> String {
        if text.isEmpty { return "" }

        let key = cacheKey(text, from: sourceLanguage, to: targetLanguage)
        if let cached = cache[key] { return cached }

        do {
            if #available(macOS 26.0, *) {
                if let translated = try await attemptFrameworkTranslation(text, from: sourceLanguage, to: targetLanguage) {
                    cache[key] = translated
                    return translated
                }
            } else {
                LoggerService.info(category: "Translation", "macOS < 26: Translation framework unavailable")
            }
        } catch {
            LoggerService.info(category: "Translation", "Framework translation failed: \(error.localizedDescription)")
        }

        // Fallback: return original source text so we never show fake markers.
        return text
    }

    // MARK: - Batch translation

    /// Translates every region's `sourceText` and populates `translatedText`.
    ///
    /// The returned array preserves the order of `regions`. Cached translations
    /// are reused; uncached regions go through the framework's batch API.
    func translateBatch(
        _ regions: [TranslationTextRegion],
        from sourceLanguage: String,
        to targetLanguage: String
    ) async -> [TranslationTextRegion] {
        var results = regions

        for index in results.indices {
            let source = results[index].sourceText
            if source.isEmpty {
                results[index].translatedText = ""
            } else if let cached = cache[cacheKey(source, from: sourceLanguage, to: targetLanguage)] {
                results[index].translatedText = cached
            }
        }

        let pending = results.indices.filter {
            let source = results[$0].sourceText
            return !source.isEmpty && cache[cacheKey(source, from: sourceLanguage, to: targetLanguage)] == nil
        }
        guard !pending.isEmpty else { return results }

        do {
            if #available(macOS 26.0, *) {
                guard let session = try await self.session(for: sourceLanguage, to: targetLanguage) else {
                    LoggerService.info(category: "Translation", "\(sourceLanguage) → \(targetLanguage) models not installed")
                    // Fall back to single-translation path per region.
                    for index in pending {
                        results[index].translatedText = await translate(results[index].sourceText, from: sourceLanguage, to: targetLanguage)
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
                    cache[cacheKey(results[index].sourceText, from: sourceLanguage, to: targetLanguage)] = translated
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
                results[index].translatedText = await translate(results[index].sourceText, from: sourceLanguage, to: targetLanguage)
            }
        }

        return results
    }

    // MARK: - Translation framework

    /// Returns the shared session for `sourceLanguage` → `targetLanguage`,
    /// creating it when needed. Returns nil when the required language models
    /// are not installed.
    @available(macOS 26.0, *)
    private func session(for sourceLanguage: String, to targetLanguage: String) async throws -> TranslationSession? {
        if let session,
           sessionSourceLanguage == sourceLanguage,
           sessionTargetLanguage == targetLanguage {
            return session
        }

        let source = Locale.Language(languageCode: Locale.LanguageCode(sourceLanguage), script: nil, region: nil)
        let target = Locale.Language(languageCode: Locale.LanguageCode(targetLanguage), script: nil, region: nil)

        let availability = LanguageAvailability()
        let status = try await availability.status(from: source, to: target)
        guard status == .installed else {
            LoggerService.info(category: "Translation", "\(sourceLanguage) → \(targetLanguage) models not installed (status: \(status))")
            return nil
        }

        let newSession = TranslationSession(installedSource: source, target: target)
        self.session = newSession
        self.sessionSourceLanguage = sourceLanguage
        self.sessionTargetLanguage = targetLanguage
        LoggerService.info(category: "Translation", "Created TranslationSession for \(sourceLanguage) → \(targetLanguage)")
        return newSession
    }

    /// Attempts a single framework translation. Returns nil when unavailable.
    @available(macOS 26.0, *)
    private func attemptFrameworkTranslation(_ text: String, from sourceLanguage: String, to targetLanguage: String) async throws -> String? {
        guard let session = try await self.session(for: sourceLanguage, to: targetLanguage) else { return nil }
        let response = try await session.translate(text)
        return response.targetText
    }

    // MARK: - Availability checking

    /// Availability status of language models for a source→target pair.
    enum TranslationAvailability: Equatable {
        case installed
        case notInstalled
        case unknown
    }

    /// Cached availability results per source→target pair.
    private var availabilityCache: [String: TranslationAvailability] = [:]

    /// Checks whether translation models are installed for `sourceLanguage → targetLanguage`.
    /// Returns `.installed` if models are ready, `.notInstalled` if they need downloading,
    /// or `.unknown` if the check couldn't be performed (e.g. macOS < 26).
    func checkAvailability(from sourceLanguage: String, to targetLanguage: String) async -> TranslationAvailability {
        guard #available(macOS 26.0, *) else { return .unknown }

        let key = "\(sourceLanguage)|\(targetLanguage)"
        if let cached = availabilityCache[key] { return cached }

        let source = Locale.Language(languageCode: Locale.LanguageCode(sourceLanguage), script: nil, region: nil)
        let target = Locale.Language(languageCode: Locale.LanguageCode(targetLanguage), script: nil, region: nil)

        let availability = LanguageAvailability()
        let status: TranslationAvailability
        do {
            let availabilityStatus = try await availability.status(from: source, to: target)
            switch availabilityStatus {
            case .installed:
                status = .installed
            default:
                status = .notInstalled
            }
        } catch {
            status = .notInstalled
        }

        availabilityCache[key] = status
        return status
    }

    // MARK: - Helpers

    private func cacheKey(_ text: String, from sourceLanguage: String, to targetLanguage: String) -> String {
        "\(sourceLanguage)|\(targetLanguage)|\(text)"
    }
}
