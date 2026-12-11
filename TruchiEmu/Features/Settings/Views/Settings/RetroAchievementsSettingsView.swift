import SwiftUI

// MARK: - RetroAchievements Settings View
struct RetroAchievementsSettingsView: View {
    static let searchKeywords = "retro achievements hardcore"

    @ObservedObject private var raService = RetroAchievementsService.shared
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject private var raCacheCoordinator = RAGameCacheCoordinator.shared
    @ObservedObject private var raMatchProgress = RAMatchProgress.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    @EnvironmentObject private var library: ROMLibrary
    @Environment(\.colorScheme) private var colorScheme
    @State private var username = ""
    @State private var webApiKey = ""
    @State private var password = ""
    @State private var loginError: RAError?
    @State private var isLoggingIn = false
    @State private var showApiKey = false
    @State private var cacheRefreshError: String?
    @State private var isCacheRefreshing = false
    @State private var matchingStatus: String?
    @State private var showEnablePrompt = false
    @State private var enableHardcore = false

    @Binding var searchText: String
    @Binding var focusedSectionID: String?
    @Binding var scopedSectionID: String?
    let system: SystemInfo?

    init(searchText: Binding<String> = .constant(""), focusedSectionID: Binding<String?> = .constant(nil),
         scopedSectionID: Binding<String?> = .constant(nil), system: SystemInfo? = nil) {
        self._searchText = searchText
        self._focusedSectionID = focusedSectionID
        self._scopedSectionID = scopedSectionID
        self.system = system
    }

    private var isSearching: Bool {
        !searchText.isEmpty
    }

    private func matchesSearch(_ text: String) -> Bool {
        if SettingsSearchRuntime.pageMatches(.retroAchievements, query: searchText) { return true }
        return SettingsIndex.matches(haystack: text, query: searchText)
    }

    private func highlightText(_ text: String) -> String {
        return text
    }

    private func sectionVisible(_ id: String) -> Bool {
        guard let scope = scopedSectionID else { return true }
        return scope == id || scope == id.replacingOccurrences(of: "section-", with: "")
    }

    var body: some View {
        Group {
            if true {
                ScrollView {
                    ScrollViewReader { proxy in
                        VStack(alignment: .leading, spacing: AppSpacing.lg) {
                            // Enable
                            if (!isSearching || matchesSearch("RetroAchievements enable disable")) && sectionVisible("section-enable") {
                                settingsCard(
                                    id: "section-enable",
                                    title: loc.localized("retroAchievements.title"),
                                    icon: "trophy.fill",
                                    keywords: "RetroAchievements enable disable"
                                ) {
                                    Toggle(loc.localized("retroAchievements.enable"), isOn: Binding(
                                        get: { raService.isEnabled },
                                        set: { raService.setEnabled($0) }
                                    ))
                                    if !raService.isEnabled {
                                        Text(loc.localized("retroAchievements.enableDescription"))
                                            .font(.caption)
                                            .foregroundColor(AppColors.textSecondary(colorScheme))
                                    }
                                }
                            }

                            // Account
                            if (!isSearching || matchesSearch("account username login logout connect api key")) && sectionVisible("section-account") {
                                settingsCard(
                                    id: "section-account",
                                    title: loc.localized("retroAchievements.account"),
                                    icon: "person.badge.key",
                                    keywords: "account username login logout connect api key"
                                ) {
                                    if raService.isLoggedIn {
                                        LoggedInAccountContent()
                                    } else {
                                        LoginFormContent(
                                            username: $username,
                                            password: $password,
                                            webApiKey: $webApiKey,
                                            showApiKey: $showApiKey,
                                            loginError: loginError,
                                            isLoggingIn: isLoggingIn,
                                            onLogin: login
                                        )
                                    }
                                }
                            }

                            // Hardcore Mode
                            if (!isSearching || matchesSearch("hardcore mode")) && sectionVisible("section-hardcore") {
                                settingsCard(
                                    id: "section-hardcore",
                                    title: loc.localized("retroAchievements.hardcoreMode"),
                                    icon: "shield.lefthalf.filled",
                                    keywords: "hardcore mode"
                                ) {
                                    Toggle(loc.localized("retroAchievements.enabled"), isOn: Binding(
                                        get: { raService.hardcoreMode },
                                        set: { newValue in
                                            if newValue {
                                                raService.setHardcoreMode(true)
                                                HardcoreModeManager.shared.activateHardcore()
                                            } else {
                                                HardcoreModeManager.shared.deactivateHardcore()
                                                raService.setHardcoreMode(false)
                                            }
                                        }
                                    ))
                                    .disabled(!raService.isEnabled)

                                    Text(loc.localized("retroAchievements.hardcoreModeDescription"))
                                        .font(.caption)
                                        .foregroundColor(AppColors.textSecondary(colorScheme))

                                    VStack(alignment: .leading, spacing: 4) {
                                        hardcoreRule(loc.localized("retroAchievements.saveStatesDisabled"))
                                        hardcoreRule(loc.localized("retroAchievements.rewindDisabled"))
                                        hardcoreRule(loc.localized("retroAchievements.slowMotionDisabled"))
                                        hardcoreRule(loc.localized("retroAchievements.fastForwardDisabled"))
                                        hardcoreRule(loc.localized("retroAchievements.cheatCodesDisabled"))
                                    }

                                    Text(loc.localized("retroAchievements.softcoreModeWarning"))
                                        .font(.caption)
                                        .foregroundColor(AppColors.warning(colorScheme))
                                }
                            }

                            // Display
                            if (!isSearching || matchesSearch("display view grid list achievements")) && sectionVisible("section-display") {
                                settingsCard(
                                    id: "section-display",
                                    title: loc.localized("achievement.display"),
                                    icon: "eye",
                                    keywords: "display view grid list achievements"
                                ) {
                                    Picker(loc.localized("achievement.defaultViewMode"), selection: Binding<AchievementViewMode>(
                                        get: {
                                            if let raw = AppSettings.getString("achievementViewMode") {
                                                AchievementViewMode(rawValue: raw) ?? .grid
                                            } else { .grid }
                                        },
                                        set: { newMode in
                                            AppSettings.setString("achievementViewMode", value: newMode.rawValue)
                                        }
                                    )) {
                                        ForEach(AchievementViewMode.allCases, id: \.self) { mode in
                                            Text(mode.localizedName).tag(mode)
                                        }
                                    }
                                    .pickerStyle(.segmented)

                                    Text(loc.localized("achievement.defaultViewModeDescription"))
                                        .font(.caption)
                                        .foregroundColor(AppColors.textTertiary(colorScheme))
                                }
                            }

                            // Rich Presence
                            if (!isSearching || matchesSearch("rich presence game active")) && sectionVisible("section-richPresence") {
                                settingsCard(
                                    id: "section-richPresence",
                                    title: loc.localized("retroAchievements.richPresence"),
                                    icon: "text.bubble.fill",
                                    keywords: "rich presence game active"
                                ) {
                                    if let richPresence = raService.richPresence {
                                        Text(richPresence)
                                            .font(.caption)
                                            .foregroundColor(AppColors.textSecondary(colorScheme))
                                    } else {
                                        Text(loc.localized("retroAchievements.noGameActive"))
                                            .font(.caption)
                                            .foregroundColor(AppColors.textMuted(colorScheme))
                                    }
                                }
                            }

                            // Game Cache
                            if (!isSearching || matchesSearch("refresh cache systems games data")) && sectionVisible("section-refresh") {
                                settingsCard(
                                    id: "section-refresh",
                                    title: loc.localized("retroAchievements.gameCache"),
                                    icon: "internaldrive",
                                    keywords: "refresh cache systems games data"
                                ) {
                                    CacheSectionContent(
                                        isCacheRefreshing: $isCacheRefreshing,
                                        cacheRefreshError: cacheRefreshError,
                                        matchingStatus: matchingStatus,
                                        onRefreshConsoles: refreshConsoles,
                                        onRefreshGames: refreshGames,
                                        onMatchAllGames: matchAllGames
                                    )
                                }
                            }

                            // About
                            if (!isSearching || matchesSearch("about info")) && sectionVisible("section-about") {
                                settingsCard(
                                    id: "section-about",
                                    title: loc.localized("retroAchievements.about"),
                                    icon: "info.circle",
                                    keywords: "about info"
                                ) {
                                    Text(loc.localized("retroAchievements.aboutDescription"))
                                        .font(.caption)
                                        .foregroundColor(AppColors.textSecondary(colorScheme))
                                    Link(loc.localized("retroAchievements.visitWebsite"), destination: URL(string: "https://retroachievements.org")!)
                                        .font(.caption)
                                }
                            }

                            // No results message
                            if isSearching && !hasAnyResults {
                                VStack {
                                    ContentUnavailableView(
                                        loc.localized("retroAchievements.noResults"),
                                        systemImage: "magnifyingglass",
                                        description: Text(loc.localized("retroAchievements.tryAdjustingSearch"))
                                    )
                                }
                                .frame(maxWidth: .infinity)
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
            } else {
                Color.clear
                    .frame(maxWidth: .infinity, minHeight: 400)
            }
        }
        .navigationTitle(loc.localized("retroAchievements.title"))
        .sheet(isPresented: $showEnablePrompt) {
            EnableRetroAchievementsPromptView(enableHardcore: $enableHardcore) {
                raService.setEnabled(true)
                if enableHardcore {
                    raService.setHardcoreMode(true)
                    HardcoreModeManager.shared.activateHardcore()
                }
            }
        }
    }

    private var hasAnyResults: Bool {
        matchesSearch("RetroAchievements enable disable") ||
        matchesSearch("account username login logout connect api key") ||
        matchesSearch("refresh cache systems games data") ||
        matchesSearch("hardcore mode") ||
        matchesSearch("display view grid list achievements") ||
        matchesSearch("rich presence game active") ||
        matchesSearch("about info")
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

    // MARK: - Section Views

    @ViewBuilder
    private func LoggedInAccountContent() -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.lg) {
            HStack {
                Image(systemName: "person.circle.fill")
                    .font(.title)
                    .foregroundColor(AppColors.brandAccent)
                VStack(alignment: .leading) {
                    Text(raService.username ?? loc.localized("retroAchievements.unknown"))
                        .font(.headline)
                    if let userInfo = raService.userInfo {
                        Text(loc.localized("retroAchievements.rankInfo", userInfo.rank, userInfo.totalPoints))
                            .font(.caption)
                            .foregroundColor(AppColors.textSecondary(colorScheme))
                    }
                }
                Spacer()
                SettingsActionButton("", systemImage: "arrow.clockwise") {
                    Task { await raService.refreshUserSummary() }
                }
                .help(loc.localized("retroAchievements.refreshStats"))
                SettingsActionButton(loc.localized("retroAchievements.logout"), role: .destructive) {
                    raService.logout()
                    username = ""
                    webApiKey = ""
                }
            }

            if let userInfo = raService.userInfo {
                VStack(alignment: .leading, spacing: AppSpacing.md) {
                    LabeledContent(loc.localized("retroAchievements.totalPoints"), value: "\(userInfo.totalPoints)")
                    LabeledContent(loc.localized("retroAchievements.hardcorePoints"), value: "\(userInfo.totalHardcorePoints)")
                    LabeledContent(loc.localized("retroAchievements.truePoints"), value: "\(userInfo.totalTruePoints)")
                    LabeledContent(loc.localized("retroAchievements.memberSince"), value: userInfo.memberSince)
                }
                .font(.caption)
            }
        }
    }

    @ViewBuilder
    private func LoginFormContent(
        username: Binding<String>,
        password: Binding<String>,
        webApiKey: Binding<String>,
        showApiKey: Binding<Bool>,
        loginError: RAError?,
        isLoggingIn: Bool,
        onLogin: @escaping () -> Void
    ) -> some View {
        VStack(spacing: AppSpacing.lg) {
            TextField(loc.localized("retroAchievements.username"), text: username)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()

            SecureField(loc.localized("retroAchievements.password"), text: password)
                .textFieldStyle(.roundedBorder)

            HStack {
                if showApiKey.wrappedValue {
                    TextField(loc.localized("retroAchievements.webApiKey"), text: webApiKey)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                } else {
                    SecureField(loc.localized("retroAchievements.webApiKey"), text: webApiKey)
                        .textFieldStyle(.roundedBorder)
                }
                Button(action: { showApiKey.wrappedValue.toggle() }) {
                    Image(systemName: showApiKey.wrappedValue ? "eye.slash" : "eye")
                }
                .buttonStyle(.plain)
            }

            if let error = loginError {
                LoginErrorView(error: error)
            }

            Button(action: onLogin) {
                if isLoggingIn {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text(loc.localized("retroAchievements.connect"))
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(isLoggingIn || username.wrappedValue.isEmpty || password.wrappedValue.isEmpty || webApiKey.wrappedValue.isEmpty)
        }

        Text(loc.localized("retroAchievements.connectDescription"))
            .font(.caption)
            .foregroundColor(AppColors.textSecondary(colorScheme))

        HStack(spacing: 4) {
            Text(loc.localized("retroAchievements.findYourKeyAt"))
                .font(.caption)
                .foregroundColor(AppColors.textSecondary(colorScheme))
            Link("RetroAchievements Settings", destination: URL(string: "https://retroachievements.org/controlpanel.php")!)
                .font(.caption)
        }

        HStack(spacing: 4) {
            Text(loc.localized("retroAchievements.dontHaveAccount"))
                .font(.caption)
                .foregroundColor(AppColors.textSecondary(colorScheme))
            Link(loc.localized("retroAchievements.registerHere"), destination: URL(string: "https://retroachievements.org/createaccount.php")!)
                .font(.caption)
        }
    }

    @ViewBuilder
    private func CacheSectionContent(
        isCacheRefreshing: Binding<Bool>,
        cacheRefreshError: String?,
        matchingStatus: String?,
        onRefreshConsoles: @escaping () -> Void,
        onRefreshGames: @escaping () -> Void,
        onMatchAllGames: @escaping () -> Void
    ) -> some View {
        Text(loc.localized("retroAchievements.gameCacheDescription"))
            .font(.caption)
            .foregroundColor(AppColors.textSecondary(colorScheme))

        HStack(spacing: AppSpacing.xl) {
            if isCacheRefreshing.wrappedValue {
                ProgressView()
                    .controlSize(.small)
            } else {
                SettingsActionButton(loc.localized("retroAchievements.refreshSystems"), systemImage: "arrow.clockwise", action: onRefreshConsoles)
                    .disabled(raCacheCoordinator.isActive || isCacheRefreshing.wrappedValue || !raService.isLoggedIn)
            }

            SettingsActionButton(loc.localized("retroAchievements.refreshGames"), systemImage: "gamecontroller", action: onRefreshGames)
            .disabled(raCacheCoordinator.isActive || isCacheRefreshing.wrappedValue || !raService.isLoggedIn)

            SettingsActionButton(loc.localized("retroAchievements.matchAllGames"), systemImage: "trophy", action: onMatchAllGames)
            .disabled(raCacheCoordinator.isActive || raMatchProgress.isMatchingAll || !raService.isLoggedIn)
        }

        if raMatchProgress.isMatchingAll {
            VStack(alignment: .leading, spacing: 6) {
                BouncingProgressBar()
                if raMatchProgress.isImportingRACache {
                    // Cache-import phase: show files-progress instead of the
                    // matched counter (which is still 0 of N during import).
                    let format = loc.localized("retroAchievements.importingCacheProgress")
                    Text(format
                        .replacingOccurrences(of: "{0}", with: "\(raMatchProgress.importRACacheStep)")
                        .replacingOccurrences(of: "{1}", with: "\(raMatchProgress.importRACacheTotal)"))
                        .font(.caption)
                        .foregroundColor(AppColors.textSecondary(colorScheme))
                } else {
                    let format = loc.localized("retroAchievements.matchedOfTotal")
                    Text(format
                        .replacingOccurrences(of: "{0}", with: "\(raMatchProgress.matchedAllCount)")
                        .replacingOccurrences(of: "{1}", with: "\(raMatchProgress.matchedAllTotal)"))
                        .font(.caption)
                        .foregroundColor(AppColors.textSecondary(colorScheme))
                }
            }
        }

        if raCacheCoordinator.isActive && !raMatchProgress.isMatchingAll {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(raCacheCoordinator.statusLine)
                        .font(.caption)
                        .foregroundColor(AppColors.textSecondary(colorScheme))
                        .lineLimit(2)
                    Spacer()
                    if raCacheCoordinator.totalSteps > 0 {
                        Text("\(raCacheCoordinator.currentStep)/\(raCacheCoordinator.totalSteps)")
                            .font(.caption)
                            .foregroundColor(AppColors.textTertiary(colorScheme))
                            .monospacedDigit()
                    }
                }
                if raCacheCoordinator.progress > 0 {
                    ProgressView(value: raCacheCoordinator.progress)
                        .progressViewStyle(.linear)
                }
            }
        }

        if let status = matchingStatus {
            Text(status)
                .font(.caption)
                .foregroundColor(AppColors.textSecondary(colorScheme))
        }

        if let error = cacheRefreshError {
            Text(error)
                .font(.caption)
                .foregroundColor(AppColors.error(colorScheme))
        }

        if let lastConsoleDate = AppSettings.get("ra_consoles_cache_date", type: Double.self) {
            let date = Date(timeIntervalSince1970: lastConsoleDate)
            Text(loc.localized("retroAchievements.systemsCached") + " " + date.formatted(date: .abbreviated, time: .shortened))
                .font(.caption)
                .foregroundColor(AppColors.textTertiary(colorScheme))
        }
    }

    // MARK: - Logic Helpers

    private func refreshConsoles() {
        guard raService.isLoggedIn else {
            cacheRefreshError = loc.localized("retroAchievements.notLoggedIn")
            return
        }
        cacheRefreshError = nil
        isCacheRefreshing = true
        Task {
            do {
                LoggerService.info(category: "RetroAchievements", "[Settings] Refreshing console list...")
                try await raService.fetchAndCacheConsoleList(forceRefresh: true)
                LoggerService.info(category: "RetroAchievements", "[Settings] Console refresh complete.")
            } catch {
                let message = loc.localized("retroAchievements.failedToRefresh", error.localizedDescription)
                LoggerService.error(category: "RetroAchievements", message)
                await MainActor.run {
                    cacheRefreshError = message
                }
            }
            await MainActor.run {
                isCacheRefreshing = false
            }
        }
    }

    private func refreshGames() {
        guard raService.isLoggedIn else {
            cacheRefreshError = loc.localized("retroAchievements.notLoggedIn")
            return
        }
        cacheRefreshError = nil
        isCacheRefreshing = true
        Task {
            do {
                LoggerService.info(category: "RetroAchievements", "[Settings] Refreshing all game lists (this may take a while)...")
                try await raService.fetchAndCacheAllGames(forceRefresh: true)
                LoggerService.info(category: "RetroAchievements", "[Settings] Game list refresh complete.")
            } catch {
                let message = loc.localized("retroAchievements.failedToRefresh", error.localizedDescription)
                LoggerService.error(category: "RetroAchievements", message)
                await MainActor.run {
                    cacheRefreshError = message
                }
            }
            await MainActor.run {
                isCacheRefreshing = false
            }
        }
    }

    private func matchAllGames() {
        guard raService.isLoggedIn else {
            matchingStatus = loc.localized("retroAchievements.notLoggedIn")
            return
        }
        matchingStatus = nil
        Task {
            let romIDs = library.roms.map(\.id)
            let (matched, total) = await raService.matchAllCachedGames(roms: library.roms)
            await MainActor.run {
                // The operation writes the result to the database. The game
                // view reads the result from the memory of the library. The
                // memory must get the new values, or the game view shows the
                // old state.
                library.refreshRAMatchData(ids: romIDs)
                raMatchProgress.isMatchingAll = false
                let format = loc.localized("retroAchievements.matchedOfTotal")
                matchingStatus = format
                    .replacingOccurrences(of: "{0}", with: "\(matched)")
                    .replacingOccurrences(of: "{1}", with: "\(total)")
            }
        }
    }

    private func hardcoreRule(_ text: String) -> some View {
        HStack(spacing: AppSpacing.md) {
            Image(systemName: "xmark.circle.fill")
                .foregroundColor(AppColors.error(colorScheme).opacity(0.7))
                .font(.caption)
            Text(text)
                .font(.caption)
                .foregroundColor(AppColors.textSecondary(colorScheme))
        }
    }

    private func login() {
        isLoggingIn = true
        loginError = nil

        Task {
            do {
                try await raService.loginWithWebApiKey(username: username, webApiKey: webApiKey, password: password)
                await MainActor.run {
                    isLoggingIn = false
                    password = ""
                    webApiKey = ""
                    if !raService.isEnabled {
                        enableHardcore = false
                        showEnablePrompt = true
                    }
                }
            } catch {
                await MainActor.run {
                    isLoggingIn = false
                    if let raError = error as? RAError {
                        loginError = raError
                    } else {
                        loginError = .loginFailed(error.localizedDescription)
                    }
                }
            }
        }
    }
}

// MARK: - Enable Prompt Sheet

private struct EnableRetroAchievementsPromptView: View {
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject var themeManager = ThemeManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Binding var enableHardcore: Bool
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xl) {
            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                Text(loc.localized("retroAchievements.enableAfterLoginTitle"))
                    .font(.headline)
                    .foregroundColor(AppColors.textPrimary(colorScheme))
                Text(loc.localized("retroAchievements.enableAfterLoginMessage"))
                    .font(.subheadline)
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                Toggle(loc.localized("retroAchievements.enableAfterLoginHardcore"), isOn: $enableHardcore)
                    .tint(AppColors.brandAccent)
                Text(loc.localized("retroAchievements.enableAfterLoginHardcoreDescription"))
                    .font(.caption)
                    .foregroundColor(AppColors.textTertiary(colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: AppSpacing.md) {
                Spacer()
                Button(loc.localized("general.cancel"), role: .cancel) {
                    dismiss()
                }
                Button(loc.localized("retroAchievements.enable")) {
                    onConfirm()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(AppColors.brandAccent)
            }
        }
        .padding(AppSpacing.xl2)
        .frame(width: 380)
        .background(AppColors.windowBackground(colorScheme, tinted: themeManager.tintedSurfacesEnabled))
    }
}

// MARK: - Login Error Display

/// Renders a structured `RAError` with a clear message, severity-based color, and an optional
/// self-service help link (e.g. "Open RetroAchievements settings").
private struct LoginErrorView: View {
    let error: RAError
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @ObservedObject private var loc = LocalizationManager.shared

    private var color: Color {
        switch error.severity {
        case .info: return AppColors.accentTint(colorScheme)
        case .warning: return .orange
        case .error: return AppColors.error(colorScheme)
        }
    }

    private var iconName: String {
        switch error {
        case .networkUnreachable, .networkTimeout: return "wifi.slash"
        case .serverError: return "exclamationmark.triangle"
        case .unknownUser: return "person.crop.circle.badge.questionmark"
        case .invalidApiKey: return "key.slash"
        case .wrongPassword: return "lock.slash"
        case .accountLocked: return "lock"
        case .apiKeyMissing: return "key"
        default: return "exclamationmark.circle"
        }
    }

    private var localizedMessage: String {
        let key: String
        switch error {
        case .apiKeyMissing: key = "ra.error.apiKeyMissing"
        case .networkUnreachable: key = "ra.error.networkUnreachable"
        case .networkTimeout: key = "ra.error.networkTimeout"
        case .serverError: key = "ra.error.serverError"
        case .unknownUser: key = "ra.error.unknownUser"
        case .invalidApiKey: key = "ra.error.invalidApiKey"
        case .wrongPassword: key = "ra.error.wrongPassword"
        case .accountLocked: key = "ra.error.accountLocked"
        case .loginFailed: key = "ra.error.loginFailed"
        case .gameNotFound: key = "ra.error.gameNotFound"
        case .invalidHash: key = "ra.error.invalidHash"
        }
        let translated = loc.localized(key)
        if translated == key, case .loginFailed(let msg) = error {
            return loc.localized("ra.error.loginFailedWithMessage", msg)
        }
        if translated == key, case .serverError(let code) = error {
            return String(format: loc.localized("ra.error.serverErrorWithCode"), code)
        }
        return translated
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            HStack(alignment: .top, spacing: AppSpacing.xs) {
                Image(systemName: iconName)
                    .foregroundColor(color)
                Text(localizedMessage)
                    .font(.caption)
                    .foregroundColor(color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let url = error.helpURL {
                Button {
                    openURL(url)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.forward.app")
                            .font(.caption2)
                        Text(loc.localized("ra.error.openSettings"))
                            .font(.caption)
                    }
                    .foregroundColor(AppColors.accentTint(colorScheme))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(AppSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.sm)
                .fill(color.opacity(0.1))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppRadius.sm)
                .stroke(color.opacity(0.3), lineWidth: 1)
        )
    }
}
