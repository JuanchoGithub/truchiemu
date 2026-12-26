import SwiftUI

// MARK: - Translation Settings

/// Settings for game-text translation (any language → any language).
///
/// When disabled, no OCR, translation, or frame processing runs — zero cost
/// to emulation speed or input latency.
struct TranslationSettingsView: View {
    @Environment(\.colorScheme) private var colorScheme

    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject private var translation = TranslationService.shared

    @Binding var searchText: String
    @Binding var focusedSectionID: String?
    @Binding var scopedSectionID: String?

    init(searchText: Binding<String> = .constant(""),
         focusedSectionID: Binding<String?> = .constant(nil),
         scopedSectionID: Binding<String?> = .constant(nil)) {
        self._searchText = searchText
        self._focusedSectionID = focusedSectionID
        self._scopedSectionID = scopedSectionID
    }

    private var isSearching: Bool { !searchText.isEmpty }

    private func matchesSearch(_ keywords: String) -> Bool {
        if searchText.isEmpty { return true }
        return SettingsIndex.matches(haystack: keywords, query: searchText)
    }

    var body: some View {
        ScrollView {
            ScrollViewReader { proxy in
                VStack(alignment: .leading, spacing: AppSpacing.lg) {
                    settingsCard(
                        id: "section-general",
                        title: loc.localized("translation.enabled"),
                        icon: "text.bubble",
                        keywords: "translation enable disable toggle OCR vision language"
                    ) {
                        generalSectionContent
                    }

                    settingsCard(
                        id: "section-languages",
                        title: loc.localized("translation.languages"),
                        icon: "character",
                        keywords: "translation source target language translate"
                    ) {
                        languagesSectionContent
                    }

                    settingsCard(
                        id: "section-info",
                        title: loc.localized("translation.zeroCostWhenOff"),
                        icon: "speedometer",
                        keywords: "translation zero cost performance latency off disabled"
                    ) {
                        infoSectionContent
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
        }
    }

    // MARK: - Sections

    private var generalSectionContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(loc.localized("translation.enabled"), isOn: $translation.isEnabled)
                .font(.body)
                .accessibilityLabel(loc.localized("translation.enabled"))

            Text(verbatim: loc.localized("translation.enabledDescription"))
                .font(.footnote)
                .foregroundColor(AppColors.textSecondary(colorScheme))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var languagesSectionContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Source language
            VStack(alignment: .leading, spacing: 6) {
                Text(loc.localized("translation.sourceLanguage"))
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(AppColors.textPrimary(colorScheme))
                Picker(loc.localized("translation.sourceLanguage"), selection: $translation.sourceLanguage) {
                    ForEach(translationLanguages, id: \.code) { lang in
                        Text(verbatim: lang.name).tag(lang.code)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 200, alignment: .leading)
                .accessibilityLabel(loc.localized("translation.sourceLanguage"))
            }

            Divider()

            // Target language
            VStack(alignment: .leading, spacing: 6) {
                Text(loc.localized("translation.targetLanguage"))
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(AppColors.textPrimary(colorScheme))
                Picker(loc.localized("translation.targetLanguage"), selection: $translation.targetLanguage) {
                    ForEach(translationLanguages.filter { $0.code != "auto" }, id: \.code) { lang in
                        Text(verbatim: lang.name).tag(lang.code)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 200, alignment: .leading)
                .accessibilityLabel(loc.localized("translation.targetLanguage"))
            }

            Text(verbatim: loc.localized("translation.languagesDescription"))
                .font(.footnote)
                .foregroundColor(AppColors.textSecondary(colorScheme))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var infoSectionContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "info.circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(AppColors.brandAccent)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 4) {
                    Text(loc.localized("translation.zeroCostWhenOff"))
                        .font(.body)
                        .fontWeight(.semibold)
                    Text(loc.localized("translation.zeroCostWhenOffDescription"))
                        .font(.footnote)
                        .foregroundColor(AppColors.textSecondary(colorScheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()

            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(AppColors.textTertiary(colorScheme))
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 4) {
                    Text(loc.localized("translation.cacheCleared"))
                        .font(.body)
                        .fontWeight(.semibold)
                    Text(loc.localized("translation.cacheDescription"))
                        .font(.footnote)
                        .foregroundColor(AppColors.textSecondary(colorScheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button {
                TranslationEngine.shared.clearCache()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "trash")
                        .font(.system(size: 12, weight: .medium))
                    Text(loc.localized("translation.cacheCleared"))
                        .font(.callout)
                }
                .foregroundColor(AppColors.brandAccent)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Helpers

    @ViewBuilder
    private func settingsCard<Content: View>(
        id: String,
        title: String,
        icon: String,
        keywords: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if !matchesSearch(keywords) { EmptyView() }
        else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(AppColors.brandAccent)
                        .frame(width: 18)
                    Text(verbatim: title)
                        .font(.headline)
                }
                content()
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(AppColors.cardBackground(colorScheme).opacity(colorScheme == .dark ? 0.45 : 0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(AppColors.cardBorder(colorScheme), lineWidth: 0.5)
            )
        }
    }
}
