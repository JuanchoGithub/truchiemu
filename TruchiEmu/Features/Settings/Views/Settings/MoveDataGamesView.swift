import SwiftUI
import SwiftData

struct MoveDataGamesView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject private var storageService = MoveListStorageService.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    let onBack: () -> Void
    let onSelectGame: (String, Bool) -> Void

    @State private var indexEntries: [FightDataIndexEntry] = []
    @State private var showAddGameSheet = false
    @State private var newGameName = ""
    @State private var showImportPanel = false
    @State private var searchText = ""
    @State private var positionCompatibleOnly = false
    @State private var positionCompatibleNames: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            navBar
            Divider()
            searchBar
            positionFilterBar
            contentList
        }
        .background(AppColors.windowBackground(colorScheme, tinted: themeManager.tintedSurfacesEnabled))
        .onAppear {
            storageService.loadIfNeeded()
            if indexEntries.isEmpty {
                indexEntries = MoveListService.shared.loadIndexEntries()
            }
            if positionCompatibleNames.isEmpty {
                positionCompatibleNames = Set(indexEntries.filter(isPositionCompatible).map(\.name))
            }
        }
        .fileImporter(isPresented: $showImportPanel, allowedContentTypes: [.json], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    _ = storageService.importGameJSON(from: url)
                }
            case .failure:
                break
            }
        }
        .alert(loc.localized("settings.moveList.addGame"), isPresented: $showAddGameSheet) {
            TextField(loc.localized("settings.moveList.gameName"), text: $newGameName)
            Button(loc.localized("movelist.cancel"), role: .cancel) { newGameName = "" }
            Button(loc.localized("movelist.ok")) {
                if !newGameName.isEmpty {
                    let emptyGame: [String: Any] = [
                        "schemaVersion": 1,
                        "name": newGameName,
                        "romIds": [] as [String],
                        "year": NSNull(),
                        "manufacturer": "" as String,
                        "credits": "" as String,
                        "controls": [:] as [String: String],
                        "controlAbbr": [:] as [String: String],
                        "controlGroups": [:] as [String: [String]],
                        "categories": [:] as [String: String],
                        "characters": [] as [[String: Any]]
                    ]
                    if let jsonData = try? JSONSerialization.data(withJSONObject: emptyGame, options: [.sortedKeys, .prettyPrinted]),
                       let jsonString = String(data: jsonData, encoding: .utf8) {
                        storageService.addCustomGame(name: newGameName, gameJSON: jsonString)
                    }
                    newGameName = ""
                }
            }
        } message: {
            Text(loc.localized("settings.moveList.gameNamePrompt"))
        }
    }

    private var navBar: some View {
        HStack(spacing: 4) {
            Button(action: onBack) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                    Text(loc.localized("settings.moveList.games"))
                        .font(.system(size: 13))
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(AppColors.brandAccent)

            Spacer()

            EmptyView()
        }
        .padding(.horizontal, AppSpacing.lg)
        .padding(.vertical, AppSpacing.md)
    }

    private var searchBar: some View {
        HStack(spacing: AppSpacing.sm) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(AppColors.textTertiary(colorScheme))
            TextField(loc.localized("settings.moveList.searchGames"), text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
            if !searchText.isEmpty {
                Button(action: { searchText = "" }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(AppColors.textTertiary(colorScheme))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, AppSpacing.lg)
        .padding(.vertical, AppSpacing.sm)
    }

    private var positionFilterBar: some View {
        Toggle(isOn: $positionCompatibleOnly) {
            Label(
                loc.localized("settings.moveList.positionCompatibleOnly"),
                systemImage: "arrow.left.arrow.right"
            )
            .font(.system(size: 12))
        }
        .toggleStyle(.checkbox)
        .padding(.horizontal, AppSpacing.lg)
        .padding(.bottom, AppSpacing.sm)
    }

    private var contentList: some View {
        ScrollView {
            ScrollViewReader { proxy in
                VStack(alignment: .leading, spacing: AppSpacing.lg) {
                    settingsCard(
                        id: "section-games",
                        title: loc.localized("settings.moveList.games"),
                        icon: "gamecontroller",
                        keywords: "games add import custom bundled json"
                    ) {
                        HStack(spacing: AppSpacing.md) {
                            Button(action: { showAddGameSheet = true }) {
                                Label(loc.localized("settings.moveList.addGame"), systemImage: "plus")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .tint(.green)

                            SettingsActionButton(loc.localized("settings.moveList.importJSON"), systemImage: "square.and.arrow.down") { showImportPanel = true }

                            Spacer()
                        }

                        let custom = storageService.customGames.filter {
                            !positionCompatibleOnly || isCustomGamePositionCompatible($0.gameName)
                        }
                        if !custom.isEmpty {
                            Section {
                                ForEach(custom, id: \.gameName) { game in
                                    HStack(spacing: 0) {
                                        Button(action: { onSelectGame(game.gameName, true) }) {
                                            GameRowView(
                                                name: game.gameName,
                                                subtitle: game.isImported ? loc.localized("settings.moveList.imported") : nil,
                                                year: nil,
                                                characterCount: customGameCharCount(game.gameName),
                                                isCustom: true,
                                                colorScheme: colorScheme
                                            )
                                        }
                                        .buttonStyle(.plain)

                                        Menu {
                                            Group {
                                            Button(role: .destructive) {
                                                storageService.deleteCustomGame(name: game.gameName)
                                            } label: {
                                                Label(loc.localized("settings.moveList.deleteGame"), systemImage: "trash")
                                            }
                                            }
                                            .menuIconsAlwaysVisible()
                                        } label: {
                                            Image(systemName: "ellipsis.circle")
                                                .font(.title3)
                                                .foregroundStyle(AppColors.textTertiary(colorScheme))
                                                .frame(width: 32, height: 32)
                                        }
                                        .menuIndicator(.hidden)
                                    }
                                }
                            } header: {
                                Label(loc.localized("settings.moveList.customGames"), systemImage: "plus.circle.fill")
                                    .foregroundStyle(.green)
                            }
                        }

                        Section {
                            ForEach(filteredEntries, id: \.file) { entry in
                                Button(action: { onSelectGame(entry.name, false) }) {
                                    GameRowView(
                                        name: entry.name,
                                        subtitle: entry.manufacturer,
                                        year: entry.year,
                                        characterCount: 0,
                                        isCustom: false,
                                        colorScheme: colorScheme
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        } header: {
                            Label(loc.localized("settings.moveList.bundledGames"), systemImage: "square.stack.3d.down.forward")
                        }

                        if positionCompatibleOnly && searchText.isEmpty && filteredEntries.isEmpty && custom.isEmpty {
                            Text(loc.localized("settings.moveList.noPositionGames"))
                                .font(.caption)
                                .foregroundStyle(AppColors.textSecondary(colorScheme))
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, AppSpacing.md)
                        }
                    }

                    Spacer(minLength: AppSpacing.xl5)
                }
                .padding(.horizontal, AppSpacing.lg)
                .padding(.top, AppSpacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppColors.windowBackground(colorScheme, tinted: themeManager.tintedSurfacesEnabled))
    }

    private var filteredEntries: [FightDataIndexEntry] {
        var entries = indexEntries
        if positionCompatibleOnly {
            entries = entries.filter { positionCompatibleNames.contains($0.name) }
        }
        guard !searchText.isEmpty else { return entries }
        let query = searchText.lowercased()
        return entries.filter { entry in
            entry.name.lowercased().contains(query) ||
            entry.manufacturer?.lowercased().contains(query) == true ||
            entry.romIds.contains(where: { $0.lowercased().contains(query) })
        }
    }

    private func isPositionCompatible(_ entry: FightDataIndexEntry) -> Bool {
        entry.romIds.contains { FacingRuleStore.shared.hasRule(forShortName: $0) }
    }

    private func isCustomGamePositionCompatible(_ gameName: String) -> Bool {
        guard let entry = storageService.getCustomGame(name: gameName),
              let data = entry.gameJSON.data(using: .utf8),
              let game = try? JSONDecoder().decode(FightDataGame.self, from: data) else { return false }
        return game.romIds.contains { FacingRuleStore.shared.hasRule(forShortName: $0) }
    }

    private func customGameCharCount(_ gameName: String) -> Int {
        guard let entry = storageService.getCustomGame(name: gameName),
              let data = entry.gameJSON.data(using: .utf8),
              let game = try? JSONDecoder().decode(FightDataGame.self, from: data) else { return 0 }
        return game.characters.count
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

private struct GameRowView: View {
    let name: String
    let subtitle: String?
    let year: Int?
    let characterCount: Int
    let isCustom: Bool
    let colorScheme: ColorScheme

    private var gameColor: Color {
        isCustom ? .green : AppColors.brandAccent
    }

    var body: some View {
        HStack(spacing: AppSpacing.lg) {
            ZStack {
                RoundedRectangle(cornerRadius: AppRadius.md)
                    .fill(gameColor.opacity(0.15))
                    .frame(width: 34, height: 34)
                Image(systemName: isCustom ? "plus.circle.fill" : "gamecontroller.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(gameColor)
            }

            VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                Text(name)
                    .font(.system(size: 13, weight: .medium))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(AppColors.textTertiary(colorScheme))
                }
                if let year {
                    Text("\(year)")
                        .font(.caption2)
                        .foregroundStyle(AppColors.textTertiary(colorScheme))
                }
            }

            Spacer()

            if characterCount > 0 {
                Text("\(characterCount)")
                    .font(.caption2)
                    .foregroundStyle(AppColors.textSecondary(colorScheme))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(AppColors.cardBackground(colorScheme))
                    .clipShape(Capsule())
            }
        }
        .padding(.vertical, AppSpacing.xxs)
        .contentShape(Rectangle())
    }
}
