import SwiftUI

// MARK: - Metadata Sources Settings

/// The settings of the metadata sources.
///
/// The page shows one row for each source. The user can give the key of a
/// source, turn a source on or off, and start a run that reads the metadata
/// of the library. The page also shows how many games have a value for each
/// metadata field.
struct MetadataSourcesSettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject var library: ROMLibrary

    @Binding var searchText: String
    @Binding var focusedSectionID: String?
    @Binding var scopedSectionID: String?

    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject private var enrichment = MetadataEnrichmentService.shared
    @ObservedObject private var snapshot = LaunchBoxSnapshotService.shared
    @ObservedObject var themeManager = ThemeManager.shared

    @State private var igdbClientID = ""
    @State private var igdbClientSecret = ""
    @State private var theGamesDBKey = ""
    @State private var mobyGamesKey = ""
    @State private var screenScraperAccount = ""
    @State private var screenScraperPassword = ""
    @State private var onlyMissing = true
    /// Changes when the user turns a source on or off. The value makes the
    /// page draw the hint about a new run.
    @State private var sourceRevision = 0
    @State private var report = MetadataQualityReport()

    init(searchText: Binding<String> = .constant(""),
         focusedSectionID: Binding<String?> = .constant(nil),
         scopedSectionID: Binding<String?> = .constant(nil)) {
        self._searchText = searchText
        self._focusedSectionID = focusedSectionID
        self._scopedSectionID = scopedSectionID
    }

    private var isSearching: Bool {
        !searchText.isEmpty
    }

    private func matchesSearch(_ keywords: String) -> Bool {
        if searchText.isEmpty { return true }
        if SettingsSearchRuntime.pageMatches(.metadataSources, query: searchText) { return true }
        return SettingsIndex.matches(haystack: keywords, query: searchText)
    }

    private func sectionVisible(_ id: String) -> Bool {
        guard let scope = scopedSectionID else { return true }
        return scope == id || scope == id.replacingOccurrences(of: "section-", with: "")
    }

    var body: some View {
        Group {
            ScrollView {
                ScrollViewReader { proxy in
                    VStack(alignment: .leading, spacing: AppSpacing.lg) {
                        settingsCard(
                            id: "section-sources",
                            title: loc.localized("metadata.sources.section"),
                            icon: "server.rack",
                            keywords: "metadata sources api keys screenScraper igdb thegamesdb mobygames wikidata retroachievements"
                        ) {
                            sourceRows
                        }

                        settingsCard(
                            id: "section-launchbox",
                            title: loc.localized("metadata.launchbox.section"),
                            icon: "shippingbox",
                            keywords: "launchbox database snapshot metadata download full refresh 110 MB games"
                        ) {
                            launchBoxSection
                        }

                        settingsCard(
                            id: "section-run",
                            title: loc.localized("metadata.run.section"),
                            icon: "arrow.triangle.2.circlepath",
                            keywords: "run fetch refresh enrichment update library progress cancel"
                        ) {
                            runSection
                        }

                        settingsCard(
                            id: "section-quality",
                            title: loc.localized("metadata.quality.section"),
                            icon: "chart.bar.fill",
                            keywords: "quality coverage report genre year players rating series source"
                        ) {
                            qualitySection
                        }

                        Spacer(minLength: AppSpacing.xl5)
                    }
                    .padding(.horizontal, AppSpacing.lg)
                    .padding(.top, AppSpacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onChange(of: focusedSectionID) { _, newID in
                        guard let id = newID else { return }
                        withAnimation { proxy.scrollTo("section-\(id)", anchor: .top) }
                    }
                    .onChange(of: scopedSectionID) { _, newScope in
                        guard let id = newScope else { return }
                        DispatchQueue.main.async {
                            withAnimation { proxy.scrollTo("section-\(id)", anchor: .top) }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppColors.windowBackground(colorScheme, tinted: themeManager.tintedSurfacesEnabled))
        }
        .onAppear {
            igdbClientID = MetadataCredentials.igdbClientID
            igdbClientSecret = MetadataCredentials.igdbClientSecret
            theGamesDBKey = MetadataCredentials.theGamesDBKey
            mobyGamesKey = MetadataCredentials.mobyGamesKey
            screenScraperAccount = MetadataCredentials.screenScraperAccountName
            screenScraperPassword = MetadataCredentials.screenScraperAccountPassword
            refreshReport()
        }
    }

    // MARK: - Sources

    private var sourceRows: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xl2) {
            MetadataSourceRowView(
                source: .screenScraper,
                title: loc.localized("metadata.source.screenScraper"),
                icon: "antenna.radiowaves.left.and.right",
                isOn: sourceBinding(.screenScraper),
                input: MetadataKeyTestInput(screenScraperAccount: screenScraperAccount,
                                           screenScraperPassword: screenScraperPassword),
                save: { saveKeys() }
            ) {
                TextField(loc.localized("metadata.source.screenScraperAccount"), text: $screenScraperAccount)
                    .textFieldStyle(.roundedBorder)
                SecureField(loc.localized("metadata.source.screenScraperPassword"), text: $screenScraperPassword)
                    .textFieldStyle(.roundedBorder)
            }

            Divider()

            MetadataSourceRowView(
                source: .igdb,
                title: loc.localized("metadata.source.igdb"),
                icon: "gamecontroller",
                isOn: sourceBinding(.igdb),
                input: MetadataKeyTestInput(igdbClientID: igdbClientID,
                                           igdbClientSecret: igdbClientSecret),
                save: { saveKeys() }
            ) {
                TextField(loc.localized("metadata.source.igdbClientID"), text: $igdbClientID)
                    .textFieldStyle(.roundedBorder)
                SecureField(loc.localized("metadata.source.igdbClientSecret"), text: $igdbClientSecret)
                    .textFieldStyle(.roundedBorder)
            }

            Divider()

            MetadataSourceRowView(
                source: .theGamesDB,
                title: loc.localized("metadata.source.theGamesDB"),
                icon: "square.grid.2x2",
                isOn: sourceBinding(.theGamesDB),
                input: MetadataKeyTestInput(theGamesDBKey: theGamesDBKey),
                save: { saveKeys() }
            ) {
                SecureField(loc.localized("metadata.source.theGamesDBKey"), text: $theGamesDBKey)
                    .textFieldStyle(.roundedBorder)
            }

            Divider()

            MetadataSourceRowView(
                source: .mobyGames,
                title: loc.localized("metadata.source.mobyGames"),
                icon: "shippingbox",
                isOn: sourceBinding(.mobyGames),
                input: MetadataKeyTestInput(mobyGamesKey: mobyGamesKey),
                save: { saveKeys() }
            ) {
                SecureField(loc.localized("metadata.source.mobyGamesKey"), text: $mobyGamesKey)
                    .textFieldStyle(.roundedBorder)
            }

            Divider()

            MetadataSourceRowView(
                source: .wikidata,
                title: loc.localized("metadata.source.wikidata"),
                icon: "globe",
                isOn: sourceBinding(.wikidata)
            ) {
                Text(loc.localized("metadata.source.wikidataNote"))
                    .font(.caption)
                    .foregroundStyle(AppColors.textTertiary(colorScheme))
            }

            Divider()

            MetadataSourceRowView(
                source: .retroAchievements,
                title: loc.localized("metadata.source.retroAchievements"),
                icon: "trophy"
            ) {
                Text(loc.localized("metadata.source.retroAchievementsNote"))
                    .font(.caption)
                    .foregroundStyle(AppColors.textTertiary(colorScheme))
            }

            Divider()

            MetadataSourceRowView(
                source: .launchbox,
                title: loc.localized("metadata.source.launchbox"),
                icon: "archivebox"
            ) {
                EmptyView()
            }

            Divider()

            MetadataSourceRowView(
                source: .libretro,
                title: loc.localized("metadata.source.libretro"),
                icon: "cylinder.split.1x2"
            ) {
                EmptyView()
            }

            Divider()

            MetadataSourceRowView(
                source: .mame,
                title: loc.localized("metadata.source.mame"),
                icon: "arcade"
            ) {
                EmptyView()
            }

            SettingsActionButton(loc.localized("metadata.keys.save")) {
                saveKeys()
            }

            Text(loc.localized("metadata.keys.note"))
                .font(.caption)
                .foregroundStyle(AppColors.textTertiary(colorScheme))
        }
    }

    /// Writes the keys of the sources into the settings.
    private func saveKeys() {
        MetadataCredentials.igdbClientID = igdbClientID
        MetadataCredentials.igdbClientSecret = igdbClientSecret
        MetadataCredentials.theGamesDBKey = theGamesDBKey
        MetadataCredentials.mobyGamesKey = mobyGamesKey
        MetadataCredentials.screenScraperAccountName = screenScraperAccount
        MetadataCredentials.screenScraperAccountPassword = screenScraperPassword
    }

    private func sourceBinding(_ source: MetadataSourceID) -> Binding<Bool> {
        Binding(
            get: { MetadataSourceSettings.isEnabled(source) },
            set: { enabled in
                MetadataSourceSettings.setEnabled(enabled, for: source)
                sourceRevision += 1
            }
        )
    }

    // MARK: - LaunchBox

    private var launchBoxSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            LabeledContent(loc.localized("metadata.launchbox.snapshot")) {
                Text(snapshot.isAvailable
                     ? loc.localized("metadata.launchbox.snapshotReady")
                     : loc.localized("metadata.launchbox.snapshotMissing"))
                    .foregroundStyle(AppColors.textSecondary(colorScheme))
            }

            LabeledContent(loc.localized("metadata.launchbox.size")) {
                Text(LaunchBoxSnapshotService.fullDatabaseDownloadSize)
                    .foregroundStyle(AppColors.textSecondary(colorScheme))
            }

            if let date = snapshot.fullDatabaseLastRefresh {
                LabeledContent(loc.localized("metadata.launchbox.lastRefresh")) {
                    Text(date, style: .date)
                        .foregroundStyle(AppColors.textSecondary(colorScheme))
                }
            }

            if snapshot.isRefreshingFullDatabase {
                HStack(spacing: AppSpacing.sm) {
                    ProgressView()
                        .controlSize(.small)
                    Text(loc.localized("metadata.launchbox.refreshing"))
                        .font(.caption)
                        .foregroundStyle(AppColors.textSecondary(colorScheme))
                }
            } else {
                SettingsActionButton(loc.localized("metadata.launchbox.download"),
                                     systemImage: "arrow.down.circle") {
                    Task {
                        await snapshot.refreshFullDatabase()
                        refreshReport()
                    }
                }
                .disabled(!snapshot.canRefreshFullDatabase)

                if let next = snapshot.nextFullDatabaseRefreshDate, !snapshot.canRefreshFullDatabase {
                    Text(loc.localized("metadata.launchbox.nextRefresh")
                            .replacingOccurrences(of: "{date}", with: next.formatted(date: .abbreviated, time: .omitted)))
                        .font(.caption)
                        .foregroundStyle(AppColors.textTertiary(colorScheme))
                }
            }

            Text(loc.localized("metadata.launchbox.note"))
                .font(.caption)
                .foregroundStyle(AppColors.textTertiary(colorScheme))
        }
    }

    // MARK: - Run

    private var runSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            Toggle(loc.localized("metadata.run.onlyMissing"), isOn: $onlyMissing)

            if MetadataSourceSettings.hasUnrunSourceChanges {
                Label(loc.localized("metadata.run.sourcesChanged"), systemImage: "arrow.clockwise.circle")
                    .font(.caption)
                    .foregroundStyle(AppColors.brandAccent)
            }

            Text(loc.localized("metadata.run.sourceOrder"))
                .font(.caption)
                .foregroundStyle(AppColors.textTertiary(colorScheme))

            if enrichment.isRunning {
                HStack(spacing: AppSpacing.sm) {
                    ProgressView()
                        .controlSize(.small)
                    Text(enrichment.status)
                        .font(.caption)
                        .foregroundStyle(AppColors.textSecondary(colorScheme))
                }
                ProgressView(value: enrichment.progress)
                    .progressViewStyle(.linear)
                SettingsActionButton(loc.localized("metadata.run.cancel")) {
                    enrichment.cancel()
                }
            } else {
                SettingsActionButton(loc.localized("metadata.run.start"), systemImage: "arrow.down.circle") {
                    let sources = MetadataSourceID.allCases.filter { MetadataSourceSettings.isEnabled($0) }
                    Task {
                        await enrichment.enrich(library: library, sources: sources, onlyMissing: onlyMissing)
                        refreshReport()
                    }
                }
            }

            if let date = enrichment.lastRunDate {
                LabeledContent(loc.localized("metadata.run.lastRun")) {
                    Text(date, style: .date)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Quality

    private var qualitySection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            qualityRow(loc.localized("metadata.quality.genre"), report.withGenre)
            qualityRow(loc.localized("metadata.quality.subgenre"), report.withSubgenre)
            qualityRow(loc.localized("metadata.quality.series"), report.withSeries)
            qualityRow(loc.localized("metadata.quality.tags"), report.withTags)
            qualityRow(loc.localized("metadata.quality.year"), report.withYear)
            qualityRow(loc.localized("metadata.quality.players"), report.withPlayers)
            qualityRow(loc.localized("metadata.quality.rating"), report.withRating)
            qualityRow(loc.localized("metadata.quality.esrb"), report.withESRB)

            if !report.genreBySource.isEmpty {
                Divider().padding(.vertical, AppSpacing.xs)
                Text(loc.localized("metadata.quality.bySource"))
                    .font(AppTypography.headingSmall)
                    .foregroundStyle(AppColors.textPrimary(colorScheme))
                ForEach(report.genreBySource.sorted(by: { $0.value > $1.value }), id: \.key) { entry in
                    qualityRow(sourceName(entry.key), entry.value)
                }
            }
        }
    }

    private func qualityRow(_ title: String, _ count: Int) -> some View {
        LabeledContent(title) {
            HStack(spacing: AppSpacing.sm) {
                Text("\(count) / \(report.totalGames)")
                    .foregroundStyle(AppColors.textSecondary(colorScheme))
                ProgressView(value: report.coverage(count))
                    .progressViewStyle(.linear)
                    .frame(width: 90)
            }
        }
    }

    private func sourceName(_ raw: String) -> String {
        MetadataSourceID(rawValue: raw)?.displayName ?? raw
    }

    private func refreshReport() {
        report = MetadataQualityReport.build(from: library.roms)
    }

    // MARK: - Card Helper

    @ViewBuilder
    private func settingsCard<Content: View>(
        id: String,
        title: String,
        icon: String,
        keywords: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if sectionVisible(id) && matchesSearch(keywords) {
            VStack(alignment: .leading, spacing: AppSpacing.md) {
                HStack(spacing: AppSpacing.sm) {
                    Image(systemName: icon)
                        .font(.body)
                        .foregroundStyle(AppColors.textTertiary(colorScheme))
                    Text(title)
                        .font(AppTypography.headingSmall)
                        .foregroundStyle(AppColors.textPrimary(colorScheme))
                }
                content()
            }
            .padding(AppSpacing.xl)
            .background(
                RoundedRectangle(cornerRadius: AppRadius.xl)
                    .fill(AppColors.cardBackgroundSubtle(colorScheme))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.xl)
                            .stroke(AppColors.cardBorder(colorScheme), lineWidth: 1)
                    )
            )
            .cardHoverEffect(colorScheme: colorScheme)
            .id(id)
        }
    }
}
