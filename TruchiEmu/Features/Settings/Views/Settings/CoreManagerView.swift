import SwiftUI

/// Centralized core management page: lists ALL installed cores across all systems,
/// shows their version, last-updated date, supported systems, and update status.
/// Provides per-core update and delete actions plus a global "Check for Updates" button.
struct CoreManagerView: View {
    @EnvironmentObject var coreManager: CoreManager
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject private var prefs = SystemPreferences.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(SystemDatabaseWrapper.self) private var systemDatabase

    @State private var showDeleteConfirmation = false
    @State private var coreToDelete: LibretroCore? = nil
    @State private var defaultSheetCoreID: String? = nil
    @State private var showCreateSystem = false
    @State private var creatingCoreID: String? = nil
    @State private var showOrphanCores: Bool = false
    @State private var cachedOrphanCores: [RemoteCoreInfo] = []
    @State private var orphanRowContent: AnyView?

    var body: some View {
        Group {
            if coreManager.installedCores.isEmpty {
                emptyState
            } else {
                ScrollView {
                    ScrollViewReader { proxy in
                        VStack(alignment: .leading, spacing: AppSpacing.md) {
                            headerCard

                            orphanCoresCard

                            installedCoresCard

                            if isSearching && !hasMatchingSections {
                                noResultsView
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
                        .onChange(of: coreManager.availableCores.count) {
                            refreshOrphanCores()
                        }
                        .task {
                            refreshOrphanCores()
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .background(AppColors.windowBackground(colorScheme, tinted: themeManager.tintedSurfacesEnabled))
            }
        }
        .navigationTitle(loc.localized("coreManager.title"))
        .confirmationDialog(
            loc.localized("cores.deleteCore"),
            isPresented: $showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button(loc.localized("cores.delete"), role: .destructive) {
                if let core = coreToDelete {
                    coreManager.deleteCore(core)
                }
                coreToDelete = nil
            }
            Button(loc.localized("core.cancel"), role: .cancel) {
                coreToDelete = nil
            }
        } message: {
            if let core = coreToDelete {
                Text(loc.localized("cores.deleteConfirmation").replacingOccurrences(of: "{0}", with: core.displayName))
            }
        }
        .sheet(isPresented: Binding(
            get: { defaultSheetCoreID != nil },
            set: { if !$0 { defaultSheetCoreID = nil } }
        )) {
            if let coreID = defaultSheetCoreID,
               let core = coreManager.installedCores.first(where: { $0.id == coreID }) {
                DefaultCoreAssignmentSheet(core: core)
                    .gamepadDismissable { defaultSheetCoreID = nil }
            }
        }
        .sheet(isPresented: $showCreateSystem) {
            if let coreID = creatingCoreID,
               let orphan = coreManager.availableCores.first(where: { $0.coreID == coreID }) {
                CreateSystemView(
                    remoteCore: orphan,
                    coreManager: coreManager
                ) { newSystemID in
                    CoreManager.assignCore(orphan.coreID, to: [newSystemID])
                    showCreateSystem = false
                    creatingCoreID = nil
                }
            }
        }
    }

    // MARK: - Search

    @Binding var searchText: String
    @Binding var focusedSectionID: String?
    @Binding var scopedSectionID: String?

    init(searchText: Binding<String> = .constant(""), focusedSectionID: Binding<String?> = .constant(nil),
         scopedSectionID: Binding<String?> = .constant(nil)) {
        self._searchText = searchText
        self._focusedSectionID = focusedSectionID
        self._scopedSectionID = scopedSectionID
    }

    private var isSearching: Bool { !searchText.isEmpty }

    private func matchesSearch(_ keywords: String) -> Bool {
        if searchText.isEmpty { return true }
        if SettingsSearchRuntime.pageMatches(.coreManager, query: searchText) { return true }
        return SettingsIndex.matches(haystack: keywords, query: searchText)
    }

    private var hasMatchingSections: Bool {
        matchesSearch("core cores manager installed update version systems delete")
    }

    // MARK: - Header Card

    private var headerCard: some View {
        settingsCard(
            id: "section-header",
            title: loc.localized("coreManager.allInstalledCores"),
            icon: "cpu.fill",
            keywords: "core cores manager installed update version systems"
        ) {
            HStack(spacing: AppSpacing.md) {
                Text(String(format: loc.localized("coreManager.installedCount"), coreManager.installedCores.count))
                    .font(.body)
                    .fontWeight(.medium)
                    .foregroundStyle(AppColors.textPrimary(colorScheme))

                if coreManager.coresNeedingUpdate.isEmpty && coreManager.hasCheckedForUpdates {
                    Label(loc.localized("coreManager.allUpToDate"), systemImage: "checkmark.seal.fill")
                        .font(.caption)
                        .foregroundStyle(AppColors.success(colorScheme))
                } else if !coreManager.coresNeedingUpdate.isEmpty {
                    Label(String(format: loc.localized("coreManager.updatesAvailableCount"), coreManager.coresNeedingUpdate.count),
                          systemImage: "arrow.down.circle.fill")
                    .font(.caption)
                    .foregroundStyle(AppColors.warning(colorScheme))
                }

                Spacer()

                SettingsActionButton(loc.localized("coreManager.updateAll"),
                                     systemImage: "arrow.down.circle.fill",
                                     role: .warning,
                                     prominent: true) {
                    Task {
                        await coreManager.updateAllCores()
                    }
                }
                .disabled(coreManager.isUpdatingAllCores || coreManager.isDownloadingCore || coreManager.isCheckingCoreUpdates)

                SettingsActionButton(loc.localized("coreManager.checkForUpdates"), systemImage: "arrow.triangle.2.circlepath") {
                    Task {
                        await coreManager.checkForCoreUpdates()
                    }
                }
                .disabled(coreManager.isCheckingCoreUpdates || coreManager.isDownloadingCore)

                if coreManager.isCheckingCoreUpdates || coreManager.isUpdatingAllCores {
                    ProgressView().controlSize(.small)
                }
            }
        }
    }

    // MARK: - Installed Cores Card

    private var installedCoresCard: some View {
        settingsCard(
            id: "section-installedCores",
            title: loc.localized("cores.installed"),
            icon: "checkmark.circle.fill",
            keywords: "cores installed update version systems delete"
        ) {
            let cores = filteredCores
            if cores.isEmpty {
                VStack(alignment: .leading, spacing: AppSpacing.md) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 32))
                        .foregroundColor(AppColors.textMuted(colorScheme))
                    Text(loc.localized("general.noMatchingSettings"))
                        .foregroundColor(AppColors.textSecondary(colorScheme))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, AppSpacing.xl2)
            } else {
                ForEach(cores) { core in
                    CoreManagerRowView(
                        core: core,
                        coreManager: coreManager,
                        defaultSystemNames: defaultSystemNames(for: core),
                        onChooseSystems: { defaultSheetCoreID = core.id }
                    )
                    Divider()
                        .padding(.leading, 48)
                }
            }
        }
    }

    // MARK: - Orphan Cores Card

    /// Cores available on the buildbot that are not yet mapped to any system.
    /// Collapsible section shown above installed cores so the user is aware of it.
    private var orphanCoresCard: some View {
        let orphans = cachedOrphanCores

        return VStack(alignment: .leading, spacing: 0) {
            // Collapsible header — always a single line
            Button {
                showOrphanCores.toggle()
            } label: {
                HStack(spacing: AppSpacing.md) {
                    Image(systemName: "questionmark.circle")
                        .foregroundColor(AppColors.warning(colorScheme))
                        .font(.body)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(loc.localized("cores.orphanCores"))
                            .font(.body)
                            .fontWeight(.medium)
                            .foregroundStyle(AppColors.textPrimary(colorScheme))
                        Text(String(format: loc.localized("cores.orphanCount"), orphans.count))
                            .font(.caption2)
                            .foregroundStyle(AppColors.textSecondary(colorScheme))
                    }

                    Spacer()

                    Image(systemName: showOrphanCores ? "chevron.up" : "chevron.down")
                        .font(.caption)
                        .foregroundStyle(AppColors.textSecondary(colorScheme))
                }
                .padding(AppSpacing.md)
                .background(AppColors.cardBackgroundSubtle(colorScheme))
                .cornerRadius(AppRadius.md)
            }
            .buttonStyle(.plain)

            if !orphans.isEmpty {
                Divider().padding(.vertical, AppSpacing.xs)
                orphanRowContent!
                    .opacity(showOrphanCores ? 1 : 0)
                    .frame(height: showOrphanCores ? nil : 0)
                    .clipped()
                    .animation(.easeInOut(duration: 0.2), value: showOrphanCores)
            }
        }
    }

    private var filteredCores: [LibretroCore] {
        let all = coreManager.installedCores
        if searchText.isEmpty { return all }
        return all.filter { core in
            core.displayName.localizedCaseInsensitiveContains(searchText)
            || core.id.localizedCaseInsensitiveContains(searchText)
            || core.systemIDs.contains { SystemDatabase.system(forID: $0)?.name.localizedCaseInsensitiveContains(searchText) == true }
        }
    }

    /// Display names of the systems that use this core as their effective default.
    private func defaultSystemNames(for core: LibretroCore) -> [String] {
        var names: [String] = []
        for system in SystemDatabase.systemsForDisplay {
            let internalIDs = SystemDatabase.allInternalIDs(forDisplayID: system.id)
            if internalIDs.contains(where: { prefs.effectiveCoreID(for: $0) == core.id }) {
                names.append(system.name)
            }
        }
        return names
    }

    /// Recompute the orphan cores list once, so it's not recalculated on every
    /// animation frame when expanding/collapsing.
    private func refreshOrphanCores() {
        let orphans = coreManager.availableCores.filter { remote in
            remote.systemIDs.isEmpty
            && !coreManager.installedCores.contains { $0.id == remote.coreID }
            && !SystemDatabase.systems.contains { $0.defaultCoreID == remote.coreID }
        }
        cachedOrphanCores = orphans

        // Pre-build the row content so expansion is instant (views are created
        // once here, not during animation frames).
        orphanRowContent = orphans.isEmpty ? nil : AnyView(
            settingsCard(
                id: "section-orphanCores",
                icon: "questionmark.circle",
                keywords: "cores orphan available buildbot unassigned"
            ) {
                VStack(alignment: .leading, spacing: AppSpacing.md) {
                    Text(loc.localized("cores.orphanCoresDescription"))
                        .font(.caption)
                        .foregroundColor(AppColors.textSecondary(colorScheme))

                    ForEach(orphans) { orphan in
                        OrphanCoreRowView(
                            remoteCore: orphan,
                            coreManager: coreManager,
                            onAssign: { sysID in
                                CoreManager.assignCore(orphan.coreID, to: [sysID])
                            },
                            onCreateNewSystem: {
                                creatingCoreID = orphan.coreID
                                showCreateSystem = true
                            }
                        )
                        Divider()
                            .padding(.leading, 48)
                    }
                }
            }
        )
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: AppSpacing.xl) {
            Image(systemName: "cpu")
                .font(.system(size: 48))
                .foregroundColor(AppColors.textMuted(colorScheme))
            Text(loc.localized("coreManager.noInstalledCores"))
                .font(.headline)
                .foregroundColor(AppColors.textSecondary(colorScheme))
            Text(loc.localized("coreManager.noInstalledCoresDescription"))
                .font(.caption)
                .foregroundColor(AppColors.textTertiary(colorScheme))
                .multilineTextAlignment(.center)
            SettingsActionButton(loc.localized("coreManager.checkForUpdates"), systemImage: "arrow.down.circle") {
                Task {
                    await coreManager.fetchAvailableCores()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - No Results

    private var noResultsView: some View {
        VStack {
            Text(loc.localized("general.noMatchingSettings") + " \"\(searchText)\"")
                .font(.caption)
                .foregroundStyle(AppColors.textSecondary(colorScheme))
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, AppSpacing.xl2)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Card Helper

    @ViewBuilder
    private func settingsCard<Content: View>(
        id: String,
        title: String = "",
        icon: String,
        keywords: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let visible = (!isSearching || matchesSearch(keywords))
        if visible {
            VStack(alignment: .leading, spacing: AppSpacing.md) {
                if !title.isEmpty {
                    HStack(spacing: AppSpacing.sm) {
                        Image(systemName: icon)
                            .font(.body)
                            .foregroundStyle(AppColors.textTertiary(colorScheme))
                        Text(title)
                            .font(AppTypography.headingSmall)
                            .foregroundStyle(AppColors.textPrimary(colorScheme))
                    }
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

/// Row view for a single core in the centralized Core Manager page.
struct CoreManagerRowView: View {
    let core: LibretroCore
    @ObservedObject var coreManager: CoreManager
    let defaultSystemNames: [String]
    let onChooseSystems: () -> Void
    @ObservedObject private var loc = LocalizationManager.shared
    @Environment(\.colorScheme) private var colorScheme

    @State private var showDeleteConfirmation = false
    @State private var coreToDelete: LibretroCore? = nil

    private var systemsText: String {
        let names = core.systemIDs.compactMap { SystemDatabase.system(forID: $0)?.name }
        if names.isEmpty { return core.systemIDs.joined(separator: ", ") }
        return names.joined(separator: ", ")
    }

    private var buildDateText: String? {
        guard let active = core.activeVersion else { return nil }
        let buildDate = active.buildDate
        guard !buildDate.isEmpty else { return nil }
        return buildDate
    }

    private var installedVersionText: String {
        if let version = coreManager.installedVersion(for: core), !version.isEmpty {
            return version
        }
        return loc.localized("coreManager.unknownVersion")
    }

    private var availableVersionText: String {
        if let version = coreManager.availableVersion(for: core.id), !version.isEmpty {
            return version
        }
        return loc.localized("coreManager.unknownVersion")
    }

    var body: some View {
        HStack(spacing: AppSpacing.lg) {
            Image(systemName: "cpu")
                .foregroundColor(AppColors.brandAccent)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: AppSpacing.xs) {
                    Text(core.displayName)
                        .font(.body)
                        .fontWeight(.medium)
                    if core.isCustom {
                        Text(loc.localized("cores.custom"))
                            .font(.caption2)
                            .padding(.horizontal, AppSpacing.xs)
                            .padding(.vertical, 1)
                            .background(AppColors.cardBackground(colorScheme))
                            .cornerRadius(AppRadius.xs)
                    }
                }
                Text(core.id)
                    .font(.caption)
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                    .fontDesign(.monospaced)
                Text(systemsText)
                    .font(.caption2)
                    .foregroundColor(AppColors.textTertiary(colorScheme))
                    .lineLimit(1)

                if !defaultSystemNames.isEmpty {
                    Text(verbatim: loc.localized("core.default.defaultFor")
                        .replacingOccurrences(of: "{0}", with: defaultSystemNames.joined(separator: ", ")))
                    .font(.caption2)
                    .foregroundColor(AppColors.brandAccent)
                    .lineLimit(1)
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: AppSpacing.xs) {
                    Text(loc.localized("coreManager.installedVersion"))
                        .font(.caption2)
                        .foregroundColor(AppColors.textTertiary(colorScheme))
                    Text(installedVersionText)
                        .font(.caption2)
                        .fontWeight(.medium)
                        .foregroundColor(AppColors.textPrimary(colorScheme))
                }

                HStack(spacing: AppSpacing.xs) {
                    Text(loc.localized("coreManager.availableVersion"))
                        .font(.caption2)
                        .foregroundColor(AppColors.textTertiary(colorScheme))
                    Text(availableVersionText)
                        .font(.caption2)
                        .fontWeight(.medium)
                        .foregroundColor(AppColors.textPrimary(colorScheme))
                }

                if let buildDateText {
                    HStack(spacing: AppSpacing.xs) {
                        Text(loc.localized("coreManager.buildDate"))
                            .font(.caption2)
                            .foregroundColor(AppColors.textTertiary(colorScheme))
                        Text(buildDateText)
                            .font(.caption2)
                            .foregroundColor(AppColors.textSecondary(colorScheme))
                    }
                }

                if coreManager.hasUpdate(for: core.id) {
                    SettingsActionButton(loc.localized("coreUpdates.updateButton"),
                                         systemImage: "arrow.down.circle",
                                         role: .warning) {
                        Task {
                            if let remote = coreManager.availableCores.first(where: { $0.coreID == core.id }) {
                                await coreManager.downloadCore(remote)
                            }
                        }
                    }
                    .disabled(coreManager.isDownloadingCore)
                } else if coreManager.hasCheckedForUpdates {
                    HStack(spacing: AppSpacing.xs) {
                        Image(systemName: "checkmark.seal")
                            .font(.caption2)
                        Text(loc.localized("coreUpdates.upToDate"))
                            .font(.caption2)
                            .fontWeight(.medium)
                    }
                    .foregroundColor(AppColors.success(colorScheme))
                }
            }

            Button(action: onChooseSystems) {
                Image(systemName: defaultSystemNames.isEmpty ? "star" : "star.fill")
            }
            .buttonStyle(.plain)
            .foregroundColor(defaultSystemNames.isEmpty ? AppColors.textSecondary(colorScheme) : AppColors.brandAccent)
            .help(loc.localized("core.default.setForSystems"))

            Button(role: .destructive) {
                coreToDelete = core
                showDeleteConfirmation = true
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain)
            .foregroundColor(AppColors.error(colorScheme).opacity(0.6))
            .symbolVariant(.circle)
            .confirmationDialog(
                loc.localized("cores.deleteCore"),
                isPresented: $showDeleteConfirmation,
                titleVisibility: .visible
            ) {
                Button(loc.localized("cores.delete"), role: .destructive) {
                    if let core = coreToDelete {
                        coreManager.deleteCore(core)
                    }
                    coreToDelete = nil
                }
                Button(loc.localized("core.cancel"), role: .cancel) {
                    coreToDelete = nil
                }
            } message: {
                if let core = coreToDelete {
                    Text(loc.localized("cores.deleteConfirmation").replacingOccurrences(of: "{0}", with: core.displayName))
                }
            }
        }
        .frame(minHeight: 56)
        .padding(.vertical, AppSpacing.sm)
        .contentShape(Rectangle())
        .contextMenu {
            Button(action: onChooseSystems) {
                Label(loc.localized("core.default.setForSystems"), systemImage: "star")
            }
        }
    }
}

// MARK: - Orphan Core Row

/// A row for an available (buildbot) core that has no system mapping yet.
/// Lets the user assign it to an existing system or create a new one.
struct OrphanCoreRowView: View {
    let remoteCore: RemoteCoreInfo
    @ObservedObject var coreManager: CoreManager
    let onAssign: (String) -> Void
    let onCreateNewSystem: () -> Void
    @ObservedObject private var loc = LocalizationManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(SystemDatabaseWrapper.self) private var systemDatabase

    @State private var selectedSystemID: String? = nil
    @State private var isAssigned = false

    var assignableSystems: [SystemInfo] {
        systemDatabase.systemsForDisplay.filter { sys in
            !remoteCore.systemIDs.contains(sys.id) && sys.defaultCoreID != remoteCore.coreID
        }
    }

    /// Systems whose extensions overlap with this core's extensions, ranked by overlap count.
    var suggestedSystems: [SystemInfo] {
        guard !remoteCore.validExtensions.isEmpty else { return [] }
        let coreExts = Set(remoteCore.validExtensions.map { $0.lowercased() })
        return assignableSystems
            .map { sys -> (SystemInfo, Int) in
                let sysExts = Set(sys.extensions.map { $0.lowercased() })
                let overlap = coreExts.intersection(sysExts).count
                return (sys, overlap)
            }
            .filter { $0.1 > 0 }
            .sorted { $0.1 > $1.1 }
            .map { $0.0 }
    }

    var body: some View {
        HStack(spacing: AppSpacing.md) {
            Image(systemName: "cpu")
                .foregroundColor(AppColors.warning(colorScheme))
                .font(.system(size: 16, weight: .medium))
                .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 1) {
                Text(remoteCore.displayName)
                    .font(.body)
                    .fontWeight(.medium)
                Text(remoteCore.coreID)
                    .font(.caption)
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                    .fontDesign(.monospaced)
            }

            Spacer()

            if isAssigned {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundColor(AppColors.success(colorScheme))
                    .font(.title3)
            } else {
                VStack(alignment: .trailing, spacing: AppSpacing.xs) {
                    // Extension chips
                    if !remoteCore.validExtensions.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: AppSpacing.xs) {
                                ForEach(remoteCore.validExtensions.prefix(6), id: \.self) { ext in
                                    Text(ext.uppercased())
                                        .font(.caption)
                                        .fontWeight(.medium)
                                        .padding(.horizontal, AppSpacing.xs)
                                        .padding(.vertical, 1)
                                        .background(AppColors.cardBackground(colorScheme))
                                        .cornerRadius(AppRadius.xs)
                                }
                                if remoteCore.validExtensions.count > 6 {
                                    Text("+\(remoteCore.validExtensions.count - 6)")
                                        .font(.caption)
                                        .foregroundColor(AppColors.textMuted(colorScheme))
                                        .padding(.horizontal, AppSpacing.xs)
                                        .padding(.vertical, 1)
                                        .background(AppColors.cardBackground(colorScheme))
                                        .cornerRadius(AppRadius.xs)
                                }
                            }
                        }
                    }

                    Picker(loc.localized("cores.orphanAssignSystem"), selection: Binding(
                        get: { selectedSystemID ?? "" },
                        set: { newValue in
                            if newValue == "__create_new__" {
                                onCreateNewSystem()
                                selectedSystemID = nil
                            } else {
                                selectedSystemID = newValue.isEmpty ? nil : newValue
                            }
                        }
                    )) {
                        Text(loc.localized("cores.selectSystem")).tag("")

                        if !suggestedSystems.isEmpty {
                            Section(loc.localized("cores.orphanSuggestedSystems")) {
                                ForEach(suggestedSystems) { sys in
                                    Text(sys.name).tag(sys.id)
                                }
                            }
                        }

                        Section(loc.localized("cores.orphanAllSystems")) {
                            ForEach(assignableSystems) { sys in
                                Text(sys.name).tag(sys.id)
                            }
                            Text(loc.localized("cores.orphanCreateNewSystem")).tag("__create_new__")
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(width: 200)

                    SettingsActionButton(loc.localized("cores.orphanAssignSystem")) {
                        guard let sysID = selectedSystemID else { return }
                        onAssign(sysID)
                        isAssigned = true
                    }
                    .disabled(selectedSystemID == nil)
                }
            }
        }
        .padding(AppSpacing.sm)
    }
}

// MARK: - Create System View

/// Sheet to create a new system for an orphan core, pre-filled with the core's extensions.
struct CreateSystemView: View {
    let remoteCore: RemoteCoreInfo
    @ObservedObject var coreManager: CoreManager
    @ObservedObject private var loc = LocalizationManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(SystemDatabaseWrapper.self) private var systemDatabase

    var onCreate: (String) -> Void

    @State private var systemName: String = ""
    @State private var systemID: String = ""
    @State private var extensions: String = ""
    @State private var pathKeywords: String = ""
    @State private var iconName: String = "gamecontroller"
    @State private var manufacturer: String = "Various"
    @State private var year: String = ""
    @State private var isCreating = false
    @State private var createError: String? = nil

    var body: some View {
        NavigationStack {
            Form {
                Section(loc.localized("cores.orphanCreateSystem")) {
                    TextField(loc.localized("cores.systemName"), text: $systemName)
                    TextField(loc.localized("cores.systemId"), text: $systemID)
                        .fontDesign(.monospaced)
                    Text(loc.localized("cores.systemIdDescription"))
                        .font(.caption2)
                        .foregroundColor(AppColors.textTertiary(colorScheme))

                    TextField(loc.localized("cores.systemExtensions"), text: $extensions)
                    Text(loc.localized("cores.systemExtensionsDescription"))
                        .font(.caption2)
                        .foregroundColor(AppColors.textTertiary(colorScheme))

                    TextField(loc.localized("cores.systemPathKeywords"), text: $pathKeywords)
                    Text(loc.localized("cores.systemPathKeywordsDescription"))
                        .font(.caption2)
                        .foregroundColor(AppColors.textTertiary(colorScheme))

                    TextField(loc.localized("cores.systemIconName"), text: $iconName)
                    Text(loc.localized("cores.systemIconNameDescription"))
                        .font(.caption2)
                        .foregroundColor(AppColors.textTertiary(colorScheme))

                    TextField(loc.localized("cores.systemManufacturer"), text: $manufacturer)
                    TextField(loc.localized("cores.systemYear"), text: $year)
                }

                if let error = createError {
                    Text(error)
                        .font(.caption)
                        .foregroundColor(AppColors.error(colorScheme))
                }
            }
            .navigationTitle(loc.localized("cores.orphanCreateSystem"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(loc.localized("core.cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(loc.localized("cores.systemCreate")) {
                        createSystem()
                    }
                    .disabled(isCreating || systemName.isEmpty || systemID.isEmpty || extensions.isEmpty)
                }
            }
        }
        .onAppear {
            extensions = remoteCore.validExtensions.joined(separator: "|")
            if systemID.isEmpty {
                systemID = remoteCore.coreID
                    .replacingOccurrences(of: "_libretro", with: "")
                    .replacingOccurrences(of: "_", with: "")
                    .lowercased()
            }
            if systemName.isEmpty {
                systemName = remoteCore.displayName
            }
        }
    }

    private func createSystem() {
        isCreating = true
        createError = nil

        let extList = extensions.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        let keywordList = pathKeywords.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }

        let newSystem = SystemInfo(
            id: systemID,
            name: systemName,
            pathKeywords: keywordList,
            magicHeaders: [],
            filenamePatterns: [],
            manufacturer: manufacturer.isEmpty ? "Various" : manufacturer,
            extensions: extList,
            defaultCoreID: remoteCore.coreID,
            iconName: iconName.isEmpty ? "gamecontroller" : iconName,
            emuIconName: nil,
            year: year.isEmpty ? nil : year,
            sortOrder: 80,
            defaultBoxType: .vertical,
            displayInUI: true
        )

        var currentSystems = SystemDatabase.systems
        currentSystems.removeAll { $0.id == systemID }
        currentSystems.append(newSystem)
        SystemDatabase.saveSystems(currentSystems)

        isCreating = false
        onCreate(systemID)
    }
}
