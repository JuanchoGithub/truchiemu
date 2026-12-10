import SwiftUI

extension GameDetailView {
    var coreSection: some View {
        ModernSectionCard(title: loc.localized("core.title"), icon: "cpu") {
            VStack(alignment: .leading, spacing: AppSpacing.md) {
                // MARK: - Emulation core
                HStack(spacing: AppSpacing.md) {
                    Image(systemName: "cpu").foregroundColor(AppColors.brandAccent).frame(width: 20)
                    Text(loc.localized("core.emulationCore"))
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .foregroundColor(AppColors.textPrimary(colorScheme))
                    Spacer()
                    if installedCores.isEmpty {
                        Text(loc.localized("core.noCoresInstalled")).font(.caption).foregroundColor(AppColors.textMuted(colorScheme))
                    } else {
                        Picker("Core", selection: Binding(
                            get: { selectedCoreID },
                            set: { newValue in
                                guard let newValue else { return }
                                selectedCoreID = newValue
                                // The picker changes the core of this game.
                                // The system default changes only when the user
                                // uses the button below.
                                applyCoreToSystem = false
                                applyCoreConfiguration()
                            }
                        )) {
                            ForEach(installedCores) { core in
                                Text(core.metadata.displayName).tag(core.id as String?)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .frame(width: 220)
                    }
                }

                // MARK: - Apply to system
                HStack(spacing: AppSpacing.md) {
                    Image(systemName: "globe").foregroundColor(AppColors.brandAccent).frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(loc.localized("core.applyToSystemDefault"))
                            .font(.subheadline)
                            .fontWeight(.medium)
                            .foregroundColor(AppColors.textPrimary(colorScheme))
                    }
                    Spacer()
                    Toggle("", isOn: $applyCoreToSystem)
                        .toggleStyle(SwitchToggleStyle())
                        .labelsHidden()
                }

                if !installedCores.isEmpty {
                    HStack(spacing: AppSpacing.sm) {
                        Image(systemName: "info.circle").foregroundColor(AppColors.textMuted(colorScheme)).font(.caption)
                        Text(applyCoreToSystem
                             ? loc.localized("core.changeSystemCoreWarning").replacingOccurrences(of: "{0}", with: systemName)
                             : loc.localized("core.onlyThisGameUsesSelectedCore"))
                            .font(.caption)
                            .foregroundColor(AppColors.textTertiary(colorScheme))
                            .lineSpacing(2)
                    }
                }

                // MARK: - Result
                if coreStatus.isVisible {
                    if case .result(let message, let tone) = coreStatus.status {
                        HStack(spacing: AppSpacing.sm) {
                            Image(systemName: tone.iconName)
                                .font(.caption)
                                .foregroundStyle(tone.foregroundColor)
                            Text(message)
                                .font(.caption)
                                .fontWeight(.medium)
                                .foregroundColor(AppColors.textPrimary(colorScheme))
                            Spacer()
                            AppIconButton(icon: "xmark.circle.fill", help: "Dismiss") {
                                coreStatus.clear()
                            }
                        }
                        .padding(.horizontal, AppSpacing.md)
                        .padding(.vertical, AppSpacing.sm)
                        .background(AppColors.cardBackgroundSubtle(colorScheme))
                        .cornerRadius(AppRadius.sm)
                    }
                }

                // MARK: - Actions
                HStack(spacing: AppSpacing.sm) {
                    SettingsActionButton(loc.localized("gameInfo.coreOptions"), systemImage: "slider.horizontal.3") {
                        if let coreID = activeCoreID {
                            let context = CoreOptionsContext(coreID: coreID, systemID: currentROM.systemID, gameFilename: currentROM.filenameWithoutExtension)
                            openWindow(id: "core-options", value: context)
                        }
                    }
                    .disabled(selectedCoreID == nil || installedCores.isEmpty)

                    Button { applyCoreConfiguration() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: applyCoreToSystem ? "globe" : "gamecontroller")
                            Text(applyCoreToSystem ? loc.localized("core.setSystemDefault") : loc.localized("core.setForThisGame"))
                        }
                        .font(.subheadline)
                        .foregroundColor(AppColors.textOnAccent(colorScheme))
                        .padding(.horizontal, AppSpacing.lg)
                        .padding(.vertical, AppSpacing.sm)
                        .background(AppColors.brandAccent)
                        .cornerRadius(AppRadius.md)
                    }
                    .buttonStyle(.plain)
                    .disabled(selectedCoreID == nil || installedCores.isEmpty)
                }
            }
        }
        .onAppear { syncCoreSelection() }
    }

    /// Reads the core of the game into the controls of the section.
    ///
    /// The section shows the core that the game uses now. A game without its
    /// own core follows the default core of the system.
    func syncCoreSelection() {
        useCustomCore = currentROM.useCustomCore
        applyCoreToSystem = !currentROM.useCustomCore
        selectedCoreID = currentROM.selectedCoreID
            ?? sysPrefs.preferredCoreID(for: currentROM.systemID ?? "")
            ?? system?.defaultCoreID
    }

    /// Saves the selected core.
    ///
    /// The picker calls this method when the user picks a core. The picker
    /// always applies the core to this game. The button calls this method too.
    /// The button uses the scope that the toggle shows.
    func applyCoreConfiguration() {
        guard let sysID = currentROM.systemID, let coreID = selectedCoreID, !coreID.isEmpty else { return }
        let coreName = installedCores.first { $0.id == coreID }?.metadata.displayName ?? coreID
        if applyCoreToSystem {
            sysPrefs.setPreferredCoreID(coreID, for: sysID)
            library.setCore(coreID: nil, for: currentROM, useCustomCore: false)
            useCustomCore = false
            coreStatus.showResult(
                loc.localized("core.appliedToSystem")
                    .replacingOccurrences(of: "{0}", with: coreName)
                    .replacingOccurrences(of: "{1}", with: systemName),
                tone: .success,
                autoDismissAfter: 6_000_000_000
            )
        } else {
            library.setCore(coreID: coreID, for: currentROM, useCustomCore: true)
            useCustomCore = true
            coreStatus.showResult(
                loc.localized("core.appliedToGame").replacingOccurrences(of: "{0}", with: coreName),
                tone: .success,
                autoDismissAfter: 6_000_000_000
            )
        }
        #if LOG_DEBUG
        LoggerService.debug(category: "GameDetailView", "Core applied for \(currentROM.displayName): \(coreID), system default: \(applyCoreToSystem)")
        #endif
    }

    var achievementsSection: some View {
        ModernSectionCard(
            title: loc.localized("gameDetail.achievements"),
            icon: "trophy",
            badge: gameAchievements.isEmpty ? nil : "\(unlockedAchievementCount)/\(gameAchievements.count)",
            headerTrailing: achievementsHeaderTrailing
    ) {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            if achievementsService.isEnabled, currentROM.raMatchStatus == "matched" {
                HStack {
                    Image(systemName: "shield.lefthalf.filled").foregroundColor(AppColors.brandAccent).frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(loc.localized("hardcore.perGame"))
                            .font(.subheadline)
                            .fontWeight(.medium)
                            .foregroundColor(AppColors.textPrimary(colorScheme))
                        Text(loc.localized("hardcore.perGameDescription"))
                            .font(.caption)
                            .foregroundColor(AppColors.textTertiary(colorScheme))
                    }
                    Spacer()
                    Toggle("", isOn: Binding<Bool>(
                        get: {
                            if let override = currentROM.settings.hardcoreMode { return override }
                            return HardcoreModeManager.shared.isHardcoreActive(for: currentROM)
                        },
                        set: { newValue in
                            updateSettings { settings in
                                settings.hardcoreMode = newValue
                            }
                        }
                    ))
                    .toggleStyle(SwitchToggleStyle())
                    .labelsHidden()
                }
            }

            if raVerification.isVisible {
                HStack(spacing: AppSpacing.sm) {
                    switch raVerification.status {
                    case .working(let title):
                        ProgressView().controlSize(.small)
                        Text(title).font(.caption).foregroundColor(AppColors.textSecondary(colorScheme))
                    case .result(let message, let tone):
                        Image(systemName: tone.iconName)
                        .font(.caption)
                        .foregroundColor(AppColors.success(colorScheme))
                        Text(message)
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundColor(AppColors.success(colorScheme))
                    default:
                        EmptyView()
                    }
                    Spacer()
                    if case .result = raVerification.status {
                        Button {
                            raVerification.clear()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                            .font(.caption2)
                            .foregroundColor(AppColors.textMuted(colorScheme))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, AppSpacing.md)
                .padding(.vertical, AppSpacing.sm)
                .background(AppColors.success(colorScheme).opacity(0.08))
                .cornerRadius(AppRadius.sm)
                .padding(.bottom, AppSpacing.sm)
            }

            if isAchievementsLoading {
                    HStack(spacing: AppSpacing.md) {
                        ProgressView().controlSize(.small)
                        Text(loc.localized("achievement.loadingAchievements")).font(.subheadline).foregroundColor(AppColors.textSecondary(colorScheme))
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, AppSpacing.xl)
                } else if let mismatchStatus = currentROM.raMatchStatus, mismatchStatus.hasPrefix("mismatch") {
                    VStack(spacing: AppSpacing.md) {
                        HStack(spacing: AppSpacing.sm) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 24))
                                .foregroundColor(AppColors.warning(colorScheme))
                            VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                                Text(loc.localized("achievement.versionMismatch"))
                                    .font(.headline)
                                    .foregroundColor(AppColors.textPrimary(colorScheme))
                                Text(loc.localized("achievement.romVersionMismatchInfo"))
                                    .font(.caption)
                                    .foregroundColor(AppColors.textTertiary(colorScheme))
                                    .lineLimit(3)
                            }
                            Spacer()
                        }
                        if let raGameId = currentROM.raGameId {
                            Button {
                                if let url = URL(string: "https://retroachievements.org/game/\(raGameId)") {
                                    NSWorkspace.shared.open(url)
                                }
                            } label: {
                                Text(loc.localized("achievement.viewOnRetroAchievements"))
                                    .font(.caption)
                            }
                            .buttonStyle(.link)
                        }
                        Button {
                            findInRA()
                        } label: {
                            Label(loc.localized("achievement.findDifferentVersion"), systemImage: "magnifyingglass")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.vertical, AppSpacing.sm)
        } else if let matchStatus = currentROM.raMatchStatus, matchStatus == "not_supported" {
            VStack(spacing: AppSpacing.sm) {
                Image(systemName: "trophy.circle").font(.system(size: 30)).foregroundColor(AppColors.textMuted(colorScheme))
                Text(loc.localized("achievement.noAchievements")).font(.subheadline).foregroundColor(AppColors.textSecondary(colorScheme))
                Text(loc.localized("achievement.gameNotSupported")).font(.caption).foregroundColor(AppColors.textTertiary(colorScheme))
                Button {
                    findInRA()
                } label: {
Label(loc.localized("achievement.searchRetroAchievements"), systemImage: "checkmark.shield")
					.font(.caption)
				}
				.buttonStyle(.bordered)
				.controlSize(.small)
				.padding(.top, AppSpacing.xxs)
			}
			.frame(maxWidth: .infinity).padding(.vertical, AppSpacing.xl)
		} else if gameAchievements.isEmpty {
            if let raGameId = currentROM.raGameId, raGameId > 0, currentROM.raMatchStatus == "matched" {
                // Hash matched a known RA game but the server has no achievements for it.
                VStack(spacing: AppSpacing.sm) {
                    Image(systemName: "trophy.circle").font(.system(size: 30)).foregroundColor(AppColors.textMuted(colorScheme))
                    Text(loc.localized("achievement.gameMatchedNoAchievements")).font(.subheadline).foregroundColor(AppColors.textSecondary(colorScheme))
                    Text(loc.localized("achievement.zeroAchievementsExplanation")).font(.caption).foregroundColor(AppColors.textMuted(colorScheme)).multilineTextAlignment(.center)
                    Button {
                        Task {
                            if let raGameId = currentROM.raGameId, raGameId > 0 {
                                isAchievementsLoading = true
                                _ = await loadAchievementsAndReturnCount(raGameId: raGameId, force: true)
                            }
                        }
                    } label: {
                        Label(loc.localized("achievement.checkForNewAchievements"), systemImage: "arrow.clockwise")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .padding(.top, AppSpacing.xxs)
                }
                .frame(maxWidth: .infinity).padding(.vertical, AppSpacing.xl)
            } else {
                VStack(spacing: AppSpacing.sm) {
                    Image(systemName: "trophy.circle").font(.system(size: 30)).foregroundColor(AppColors.textMuted(colorScheme))
                    Text(loc.localized("achievement.noAchievementsAvailable")).font(.subheadline).foregroundColor(AppColors.textSecondary(colorScheme))
                    Text(loc.localized("achievement.gameMayNotHaveRAData")).font(.caption).foregroundColor(AppColors.textMuted(colorScheme)).multilineTextAlignment(.center)
                    Button {
                        findInRA()
                    } label: {
                        Label(loc.localized("achievement.searchRetroAchievements"), systemImage: "checkmark.shield")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .padding(.top, AppSpacing.xxs)
                }
                .frame(maxWidth: .infinity).padding(.vertical, AppSpacing.xl)
            }
 } else {
 HStack(spacing: AppSpacing.xl2) {
 VStack(alignment: .leading, spacing: AppSpacing.xxs) {
 Text("\(unlockedAchievementCount)/\(gameAchievements.count)").font(.title2).fontWeight(.bold).foregroundColor(AppColors.textPrimary(colorScheme))
 Text(loc.localized("achievement.achievements")).font(.caption).foregroundColor(AppColors.textSecondary(colorScheme))
 }
 VStack(alignment: .leading, spacing: AppSpacing.xxs) {
 Text("\(earnedPoints)/\(totalAchievementPoints)").font(.title2).fontWeight(.bold).foregroundColor(AppColors.textPrimary(colorScheme))
 Text(loc.localized("achievement.points")).font(.caption).foregroundColor(AppColors.textSecondary(colorScheme))
 }
 Spacer()
 let progress = gameAchievements.isEmpty ? 0.0 : Double(unlockedAchievementCount) / Double(gameAchievements.count)
 DetailProgressRing(fraction: progress, tint: AppColors.warning(colorScheme), size: 64, lineWidth: 6)

 Picker(selection: $achievementViewMode) {
 ForEach(AchievementViewMode.allCases, id: \.self) { mode in
 Image(systemName: mode.icon).tag(mode)
 }
 } label: {
 EmptyView()
 }
 .pickerStyle(.segmented)
 .frame(width: 80)
 }.padding(.vertical, AppSpacing.xs)
 .onAppear {
 if !gameAchievements.isEmpty {
 RABadgeCacheService.shared.prefetchBadges(for: gameAchievements)
 }
 }

                if achievementViewMode == .grid {
                        achievementGridView
                    } else {
                        achievementListView
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var achievementGridView: some View {
        let sorted = sortedAchievements
        let columns = [GridItem(.adaptive(minimum: 64, maximum: 64), spacing: AppSpacing.xl)]
        let chunkSize = max(1, Int(achievementGridWidth) / (64 + Int(AppSpacing.xl)))

        VStack(spacing: AppSpacing.xl2) {
            ForEach(Array(stride(from: 0, to: sorted.count, by: chunkSize)), id: \.self) { rowIndex in
                let chunk = Array(sorted[rowIndex..<(min(rowIndex + chunkSize, sorted.count))])

                LazyVGrid(columns: columns, spacing: AppSpacing.xl2) {
                    ForEach(chunk, id: \.id) { achievement in
                        AchievementBadgeView(achievement: achievement, expandedAchievementID: $expandedAchievementID)
                            .onTapGesture {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    if expandedAchievementID == achievement.id {
                                        expandedAchievementID = nil
                                    } else {
                                        expandedAchievementID = achievement.id
                                    }
                                }
                            }
                    }
                }

                if let expandedID = expandedAchievementID,
                   let expandedAchievement = sorted.first(where: { $0.id == expandedID }),
                   chunk.contains(where: { $0.id == expandedID }) {
                    AchievementExpandedDetailView(achievement: expandedAchievement)
                        .transition(.opacity)
                }
            }
        }
        .padding(.vertical, AppSpacing.sm)
        .background(GeometryReader { geo in
            Color.clear.onChange(of: geo.size.width) { _, newWidth in
                achievementGridWidth = newWidth
            }
        })
    }

    @ViewBuilder
    private var achievementListView: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(sortedAchievements) { achievement in
                    AchievementRowView(achievement: achievement)
                }
            }
            .padding(.vertical, AppSpacing.sm)
        }
    }

    private var sortedAchievements: [Achievement] {
        gameAchievements.sorted {
            if $0.isUnlocked != $1.isUnlocked {
                return $0.isUnlocked
            }
            if $0.isUnlocked && $1.isUnlocked {
                if let d0 = $0.unlockDate, let d1 = $1.unlockDate {
                    return d0 > d1
                }
                if $0.unlockDate != nil { return true }
                if $1.unlockDate != nil { return false }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    func loadAchievementViewMode() {
        let perGameKey = "achievementViewMode_\(currentROM.id.uuidString)"
        if let perGame = AppSettings.getString(perGameKey),
           let mode = AchievementViewMode(rawValue: perGame) {
            achievementViewMode = mode
        } else if let global = AppSettings.getString("achievementViewMode"),
                  let mode = AchievementViewMode(rawValue: global) {
            achievementViewMode = mode
        } else {
            achievementViewMode = .grid
        }
    }

    @ViewBuilder
    private var viewOnRALink: some View {
        if let raGameId = currentROM.raGameId, raGameId > 0, currentROM.raMatchStatus == "matched",
           let url = URL(string: "https://retroachievements.org/game/\(raGameId)") {
            Button {
                NSWorkspace.shared.open(url)
            } label: {
                HStack(spacing: 3) {
                    Text(loc.localized("raHash.viewOnRetroAchievements"))
                    Image(systemName: "arrow.up.forward.square")
                }
                .font(.caption2)
            }
            .buttonStyle(.link)
            .help(loc.localized("raHash.viewOnRetroAchievements"))
        }
    }

    private var viewOnRALinkAnyView: AnyView? {
        if let raGameId = currentROM.raGameId, raGameId > 0, currentROM.raMatchStatus == "matched",
           URL(string: "https://retroachievements.org/game/\(raGameId)") != nil {
            return AnyView(viewOnRALink)
        }
        return nil
    }

    private var achievementsHeaderTrailing: AnyView? {
        if let raGameId = currentROM.raGameId, raGameId > 0, achievementsService.isLoggedIn {
            let refreshButton: AnyView
            if isAchievementsLoading {
                refreshButton = AnyView(ProgressView().controlSize(.small))
            } else {
                refreshButton = AnyView(AppIconButton(icon: "arrow.clockwise", help: loc.localized("achievement.refreshFromServer")) {
                    Task {
                        isAchievementsLoading = true
                        _ = await loadAchievementsAndReturnCount(raGameId: raGameId, force: true)
                    }
                })
            }

            if let link = viewOnRALinkAnyView {
                return AnyView(HStack(spacing: AppSpacing.sm) { refreshButton; link })
            }
            return AnyView(refreshButton)
        }
        return viewOnRALinkAnyView
    }
}
