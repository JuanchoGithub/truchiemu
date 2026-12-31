import SwiftUI
import AppKit

private struct GamepadCycleStep: Equatable {
    let sortOrder: LibrarySortOrder
    let sortAscending: Bool
    let filter: GameFilterOption?
    let genre: String?
}

// MARK: - Library Grid View

struct SystemPickerItem: Identifiable {
    let id = UUID()
    let roms: [ROM]
}

struct LibraryGridView: View {
    @EnvironmentObject var coreManager: CoreManager
    @EnvironmentObject var controllerService: ControllerService
    @StateObject private var dragState = GameDragState.shared
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject private var raService = RetroAchievementsService.shared
    @ObservedObject private var boxArtService = BoxArtService.shared
    @ObservedObject private var libraryAutomation = LibraryAutomationCoordinator.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    @Binding var showCreateCategorySheet: Bool
    @Binding var createCategoryTargetROMs: [ROM]
    @Binding var filter: LibraryFilter
    @Binding var selectedROM: ROM?
    @Binding var searchText: String
    var searchFocused: FocusState<Bool>.Binding

    // These are now passed in via init to allow ViewModel initialization
    @ObservedObject var library: ROMLibrary
    let categoryManager: CategoryManager
    @StateObject private var viewModel: LibraryViewModel


    @Environment(\.openWindow) private var openWindow

    init(
        showCreateCategorySheet: Binding<Bool>,
        createCategoryTargetROMs: Binding<[ROM]>,
        filter: Binding<LibraryFilter>,
        selectedROM: Binding<ROM?>,
        searchText: Binding<String>,
        searchFocused: FocusState<Bool>.Binding,
        library: ROMLibrary,
        categoryManager: CategoryManager
    ) {
        self._showCreateCategorySheet = showCreateCategorySheet
        self._createCategoryTargetROMs = createCategoryTargetROMs
        self._filter = filter
        self._selectedROM = selectedROM
        self._searchText = searchText
        self.searchFocused = searchFocused
        self.library = library
        self.categoryManager = categoryManager
        self._viewModel = StateObject(wrappedValue: LibraryViewModel(
            library: library,
            categoryManager: categoryManager,
            initialFilter: filter.wrappedValue,
            initialSearchText: searchText.wrappedValue
        ))
    }

 @ViewBuilder
 private var inputDeviceButtons: some View {
 let hasControllers = controllerService.connectedControllers.contains(where: { !$0.isKeyboard })
 Button {
 openControllerSettings(selecting: ControllerService.keyboardId)
 } label: {
 Label(loc.localized("toolbar.keyboard"), systemImage: "keyboard")
 }
 ForEach(controllerService.connectedControllers, id: \.id) { player in
 if !player.isKeyboard {
 Button {
 openControllerSettings(selecting: player.id)
 } label: {
 Label(player.name, systemImage: "gamecontroller")
 }
 }
 }
 if hasControllers {
 Divider()
 Button {
 openControllerSettings(selecting: nil)
 } label: {
 Label(loc.localized("toolbar.configure"), systemImage: "gear")
 }
 }
 }

 private func openControllerSettings(selecting controllerId: UUID?) {
 if case .system(let system) = filter {
 AppSettings.set("pending_settings_system_id", value: system.id)
 }
 AppSettings.set("pending_settings_page", value: SettingsView.Page.controllers.rawValue)
 if let id = controllerId {
 AppSettings.set("pending_settings_controller_id", value: id.uuidString)
 }
 NotificationCenter.default.post(name: .openAppSettings, object: nil)
 }

    private func triggerBatchDownload(reDownload: Bool, generateHoloMasks: Bool) {
        Task {
            guard !viewModel.displayedROMs.isEmpty else { return }

            isDownloading = true
            downloadProgress = (0, 0)
            carouselBoxArtURLs = viewModel.displayedROMs.compactMap { rom -> URL? in
                guard rom.hasBoxArt, FileManager.default.fileExists(atPath: rom.boxArtLocalPath.path) else { return nil }
                return rom.boxArtLocalPath
            }
            marqueeOffset = 0

            let needIdentify = viewModel.displayedROMs.filter { $0.needsAutomaticIdentification && !$0.isHidden }
            if !needIdentify.isEmpty {
                for rom in needIdentify {
                    guard isDownloading else { break }
                    currentDownloadGameName = rom.displayName
                    let result = await ROMIdentifierService.shared.identify(rom: rom, preferNameMatch: true)
                    if let updated = library.applyIdentificationResult(result, to: rom, persist: true, silent: true) {
                        var refreshed = updated
                        refreshed.refreshDerivedFields()
                        if let idx = viewModel.displayedROMs.firstIndex(where: { $0.id == rom.id }) {
                            viewModel.displayedROMs[idx] = refreshed
                        }
                    }
                }
            }

            guard isDownloading else { return }

            await BoxArtService.shared.batchDownloadBoxArtLibretro(
                for: viewModel.displayedROMs,
                library: library,
                reDownloadForNewRegion: reDownload,
                onItemProgress: { current, total, gameName, boxArtURL in
                    Task { @MainActor in
                        downloadProgress = (current, total)
                        currentDownloadGameName = gameName
                        if let url = boxArtURL, !carouselBoxArtURLs.contains(url) {
                            carouselBoxArtURLs.append(url)
                        }
                    }
                }
            )

            // Phase 4-style: generate holo masks for downloaded box art if requested
            if generateHoloMasks {
                let holoTargets = viewModel.displayedROMs.filter { !$0.isHidden && $0.hasBoxArt }
                let total = holoTargets.count
                var done = 0
                await MainActor.run {
                    holoGenerating = true
                    holoProgress = (0, total)
                }
                let batchSize = 20
                for i in stride(from: 0, to: total, by: batchSize) {
                    guard isDownloading else { break }
                    let batch = Array(holoTargets[i..<min(i + batchSize, total)])
                    await withTaskGroup(of: Void.self) { group in
                        for rom in batch {
                            group.addTask { [rom] in
                                let artPath = rom.boxArtLocalPath
                                guard let img = await ImageCache.shared.thumbnail(for: artPath, preferredSize: .large) else {
                                    await MainActor.run {
                                        done += 1
                                        holoProgress = (done, total)
                                    }
                                    return
                                }
                                await MainActor.run { currentDownloadGameName = rom.displayName }
                                _ = await HoloSaliencyService.shared.holoMasks(romID: rom.id.uuidString, image: img)
                                await MainActor.run {
                                    done += 1
                                    holoProgress = (done, total)
                                }
                            }
                        }
                        for await _ in group { }
                    }
                    await Task.yield()
                }
                await MainActor.run {
                    holoGenerating = false
                    holoProgress = (0, 0)
                    currentDownloadGameName = nil
                }
            }

            isDownloading = false
            currentDownloadGameName = nil
            carouselBoxArtURLs = []
            marqueeOffset = 0
            holoGenerating = false
            holoProgress = (0, 0)
        }
    }






    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var renamingROM: ROM? = nil
    @State private var renameText: String = ""
    @StateObject private var gameLauncher = GameLauncher.shared
    @ObservedObject private var gamepadNav = GamepadNavigationManager.shared

    @State private var viewMode: ViewMode = .grid
    @State private var columnCount: Int = 4
    /// Section floating pill: the system whose games currently cross the top of
    /// a grouped grid, reported by the collection view while it scrolls.
    @State private var visibleSection: LibraryVisibleSection?
    /// One-shot downward tap on the filter deck after a filter or sort change.
    @State private var deckNudge = false
@ObservedObject var prefs = SystemPreferences.shared
@State private var manualBoxArtSearchROM: ROM?
    
    
    // Delete/hide game states
    @State private var gameToDelete: ROM?
    @State private var confirmDeleteTap = false
    
    // Smooth pinch-to-zoom state
    @State private var continuousZoom: Double = AppSettings.getDouble("gridZoomLevel", defaultValue: 0.5)
    @State private var lastMagnification: Double = 1.0
    
    // Multi-select state
    @State private var selectedROMs: Set<UUID> = []
    @State private var lastSelectedIndex: Int? = nil

    // System picker
    @State private var systemPickerItem: SystemPickerItem?
    
    // Drag and drop
    @State private var draggedROMs: [ROM] = []
    // Scroll target for gamepad navigation
    @State private var gridScrollTarget: Int?
    @State private var listScrollTargetRow: Int?
    
    // Filter chips
    @State private var activeFilters: Set<String> = []
    // Sorts selected from "Other" stay in the main row for this session.
    @State private var promotedSorts: Set<LibrarySortOrder> = []
    @State private var sortOrder: LibrarySortOrder = .name
    @State private var sortAscending: Bool = false
    @State private var isLoadingConfig: Bool = false
    @State private var selectedGenres: Set<String> = []
    @State private var showGenrePicker: Bool = false
    @State private var showOtherFilters: Bool = false
    // Rows shown in the "Other" popover, frozen while it is open. A macOS
    // popover repositions its window when the content height changes, which
    // slides the rows under a still pointer. A constant list keeps every row
    // exactly where the user clicked it. nil means "not open".
    @State private var otherFrozenPills: [FilterPill]? = nil
    @State private var otherFrozenExcludedSorts: Set<LibrarySortOrder> = []
    @State private var otherFrozenBadgeCount: Int = 0
    @State private var genreClearHovered = false
    @State private var clearChipHovered = false
    @State private var showPillEditor: Bool = false
    @State private var pillWidths: [String: CGFloat] = [:]
    @ObservedObject private var filterPillPrefs = FilterPillPreferences.shared
    @State private var r3CycleIndex: Int = 0
    @ObservedObject private var notificationHistory = NotificationHistoryManager.shared
    @State private var showNotificationPopover: Bool = false
    @State private var showNotificationCenterSheet: Bool = false
    @State private var showBoxArtDownloadSheet: Bool = false
    @State private var showHelpSheet: Bool = false
    @State private var isDownloading = false
    @State private var downloadProgress: (current: Int, total: Int) = (0, 0)
    @State private var currentDownloadGameName: String? = nil
    @State private var carouselBoxArtURLs: [URL] = []
    @State private var marqueeOffset: CGFloat = 0
    @State private var holoGenerating: Bool = false
    @State private var holoProgress: (current: Int, total: Int) = (0, 0)
    private enum ViewMode: String { case grid, list, holo, tv }
    private var previousViewMode: ViewMode { get { _previousViewMode } set { _previousViewMode = newValue } }
    @State private var _previousViewMode: ViewMode = .grid

    @State private var lastSelectedFilterID: String? = nil
    @State private var scrollMonitor: Any?
    @State private var scrollDebounceTimer: Timer?
    @State private var keyMonitor: Any?

    // The smart category currently selected, if any.
    private var activeSmartCategory: GameCategory? {
        guard case .category(let id) = filter else { return nil }
        return categoryManager.categories.first { $0.id == id && $0.isSmart }
    }

    // When searching, a system view or a smart category stays active so the
    // typed search narrows inside it. Other views search the whole library.
    private var effectiveFilter: LibraryFilter {
        guard !searchText.isEmpty else { return filter }
        if filter.isSystemView { return filter }
        if activeSmartCategory != nil { return filter }
        return .all
    }

    /// ROMs scoped to the active filter (system view's merged internal IDs,
    /// or the full library for `.all`). Used for per-genre counts in the
    /// genre picker so counts reflect only the games in the current view.
    private var filterScopedROMs: [ROM] {
        switch effectiveFilter {
        case .system(let sys):
            let ids = Set(SystemDatabase.allInternalIDs(forDisplayID: sys.id))
            return library.roms.filter { ids.contains($0.systemID ?? "") }
        default:
            return library.roms
        }
    }

    // Display systems that currently have at least one ROM in the library.
    // The smart-category editors and save flow use this active list only.
    private var activeDisplaySystems: [SystemInfo] {
        return SystemDatabase.systemsForDisplay.filter { system in
            SystemDatabase.allInternalIDs(forDisplayID: system.id).contains {
                (library.romCounts[$0] ?? 0) > 0
            }
        }
    }

    private var shouldShowFilterStatus: Bool {
        !activeFilters.isEmpty || !selectedGenres.isEmpty || !searchText.isEmpty || activeSmartCategory != nil
    }

    private var activeFilterDisplayText: String {
        let filterNames: [String] = activeFilters.compactMap { rawValue -> String? in
            GameFilterOption(rawValue: rawValue)?.label
        }
        var allNames = filterNames
        if !selectedGenres.isEmpty {
            allNames.append(contentsOf: selectedGenres.sorted())
        }
        if let smart = activeSmartCategory {
            let label = smart.smartQuery.isEmpty ? smart.name : smart.smartQuery
            allNames.insert("⚡ \(label)", at: 0)
        }
        if !searchText.isEmpty {
            allNames.append("\(loc.localized("library.searchLabel")) \"\(searchText)\"")
        }
        return allNames.joined(separator: " · ")
    }
    
    private var libraryContent: some View {
        VStack(spacing: 0) {
            Color.clear
                .frame(height: 0)
            .onChange(of: continuousZoom) { _, newValue in
                guard !isLoadingConfig else { return }
                if case .category(let id) = filter {
                    saveCategoryConfig(for: id)
                } else {
                    AppSettings.setDouble("gridZoomLevel", value: newValue)
                }
            }

            libraryHeader
            
            if shouldShowFilterStatus {
                filterStatusStrip
            }

            if libraryAutomation.isActive {
                HStack(spacing: 12) {
                    BouncingProgressBar()
                        .frame(width: 240)
                    Text(libraryAutomation.statusLine)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
            }

            RAMatchProgressView()
            
            ZStack {
                Group {
                    if library.isScanning {
                        scanningOverlay
                    } else if isDownloading {
                        boxArtDownloadOverlay
                    } else if viewModel.displayedROMs.isEmpty {
                        emptyState
                    } else if viewMode == .grid {
                        gridView
                    } else if viewMode == .holo {
                        holoGridView
                    } else {
                        listView
                    }
                }
.transition(.opacity.combined(with: .scale(scale: 0.97)))
}
// Floating section pill: stays at the top-left of the content while a grouped
// grid is scrolled past the section's own header row.
.overlay(alignment: .topLeading) { floatingSectionOverlay }
.modifier(GamepadNavReceiver(
    onLaunch: { [self] in if let rom = selectedROM { Task { await launchGame(rom) } } },
    onFocusSearch: { [self] in searchFocused.wrappedValue = true },
    onNavigateUp: { [self] in handleGamepadNavUp(columnCount: (viewMode == .grid || viewMode == .holo) ? columnCount : 1, totalCount: viewModel.displayedROMs.count) },
    onNavigateDown: { [self] in handleGamepadNavDown(columnCount: (viewMode == .grid || viewMode == .holo) ? columnCount : 1, totalCount: viewModel.displayedROMs.count) },
    onNavigateLeft: { [self] in handleGamepadNavLeft() },
    onNavigateRight: { [self] in handleGamepadNavRight(totalCount: viewModel.displayedROMs.count) },
    onToggleViewMode: { [self] in 
        if viewMode == .grid {
            viewMode = .list
        } else if viewMode == .list {
            viewMode = .holo
        } else if viewMode == .holo {
            viewMode = .grid
        }
    },
    onCycleSortOrder: { [self] in handleGamepadCycleSort() },
    onShowContextMenu: { [self] in handleGamepadContextMenu() },
    onShowNotifications: { [self] in showNotificationPopover = true }
))
.highPriorityGesture(
    MagnificationGesture()
        .onChanged { value in
            let scale = value / lastMagnification
            let zoomDelta = (scale - 1.0) * 0.8
            continuousZoom = max(0, min(1, continuousZoom + zoomDelta))
            updateColumnCountFromZoom()
            lastMagnification = value
        }
        .onEnded { _ in
            withAnimation(.interpolatingSpring(stiffness: 150, damping: 20)) {
                updateColumnCountFromZoom()
            }
            lastMagnification = 1.0
        }
)
.onChange(of: viewModel.displayedROMs.count) { _, newCount in
    gamepadNav.contentItemCount = newCount
    gamepadNav.clampCurrentIndex()
}
        .onAppear {
            gamepadNav.contentItemCount = viewModel.displayedROMs.count
        }
        }
        .background {
            LibraryAtmosphere()
        }
        // Outer scope: the grid below must slide down/up when the
        // "Filtering:" status strip appears, not just resize.
        .animation(AppMotion.stateChange, value: shouldShowFilterStatus)
    }

    /// Floating section pill for grouped grids. Kept as its own view to keep
    /// the content ZStack readable.
    @ViewBuilder
    private var floatingSectionOverlay: some View {
        if let section = visibleSection, viewMode != .list {
            LibraryFloatingSectionPill(section: section)
                .padding(.leading, 18)
                .padding(.top, 10)
                .transition(.move(edge: .top).combined(with: .opacity))
                .allowsHitTesting(false)
        }
    }

    private var libraryChrome: some View {
        libraryContent
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .alert(loc.localized("library.renameGame"), isPresented: Binding(
            get: { renamingROM != nil },
            set: { if !$0 { renamingROM = nil } }
        )) {
            TextField(loc.localized("library.name"), text: $renameText)
            Button(loc.localized("library.save")) {
                if let rom = renamingROM {
                    var updated = rom
                    updated.customName = renameText.isEmpty ? nil : renameText
                    library.updateROM(updated)
                }
                renamingROM = nil
            }
            Button(loc.localized("library.cancel"), role: .cancel) {
                renamingROM = nil
            }
        }
        .sheet(item: $gameToDelete) { rom in
            DeleteConfirmationView(
                rom: rom,
                confirmDeleteTap: $confirmDeleteTap,
                onDelete: {
                    deleteGameAndROM(rom)
                    gameToDelete = nil
                },
                onHide: {
                    hideGame(rom)
                    gameToDelete = nil
                },
                onCancel: {
                    gameToDelete = nil
                }
            )
            .onDisappear {
                confirmDeleteTap = false
            }
            .gamepadDismissable { gameToDelete = nil }
        }
        .toolbar {
            // Flexible lead keeps the three clusters on the trailing edge, the
            // same side the old toolbar used.
            ToolbarSpacer(.flexible)

            // Three clusters, left to right: library, view, utility. A
            // `ToolbarSpacer` between them keeps each cluster on its own
            // plate, so the eye can separate the actions at a glance.
            ToolbarItem(placement: .primaryAction) {
                Button { pickFolder() } label: {
                    Label(loc.localized("toolbar.addROMFolder"), systemImage: "folder.badge.plus")
                        .labelStyle(.iconOnly)
                }
                .help(loc.localized("toolbar.addROMFolder"))
                .toolbarIconStyle()
            }

            ToolbarSpacer(.fixed)

            ToolbarItemGroup(placement: .primaryAction) {
                ToolbarZoomControl(zoom: $continuousZoom) {
                    if viewMode == .grid {
                        withAnimation(.interpolatingSpring(stiffness: 150, damping: 20)) {
                            updateColumnCountFromZoom()
                        }
                    }
                }

                AccentSegmentedControl(
                    selection: $viewMode,
                    options: [(ViewMode.grid, "square.grid.2x2"), (ViewMode.list, "list.bullet"), (ViewMode.holo, "sparkles"), (ViewMode.tv, "tv")],
                    accentColor: themeManager.toolbarAccentEnabled ? AppColors.brandAccent : .blue
                )
                .frame(width: 132)
                .help(loc.localized("toolbar.switchViewMode"))

                boxArtMenu
            }

            ToolbarSpacer(.fixed)

            ToolbarItemGroup(placement: .primaryAction) {
                inputDeviceMenu
                notificationButton
                helpButton
                settingsButton
            }
        }
    }

    // MARK: - Toolbar clusters
    //
    // Each cluster is one plate in the toolbar. The views live here instead of
    // inline in `.toolbar` so the three groups stay readable.

    /// Box art style, display mode and batch download. Sits in the view
    /// cluster so every card-related control is in one place.
    private var boxArtMenu: some View {
        Menu {
            Group {
                if isSystemView {
                    Section(loc.localized("toolbar.boxArtStyle")) {
                        ForEach(BoxType.allCases) { type in
                            Button {
                                if case .system(let system) = filter {
                                    prefs.setBoxType(type, for: system.id)
                                }
                            } label: {
                                HStack {
                                    Label(loc.localized(type.localizationKey), systemImage: type.iconName)
                                    if case .system(let system) = filter, prefs.boxType(for: system.id) == type {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                } else {
                    Section(loc.localized("toolbar.boxArtDisplayMode")) {
                        ForEach(BoxArtDisplayMode.allCases) { mode in
                            Button {
                                prefs.setBoxArtDisplayMode(mode)
                            } label: {
                                HStack {
                                    Label(loc.localized(mode.localizationKey), systemImage: mode.iconName)
                                    if prefs.boxArtDisplayMode() == mode {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                }
                Divider()
                Section(loc.localized("toolbar.download")) {
                    Button {
                        guard !isDownloading else { return }
                        showBoxArtDownloadSheet = true
                    } label: {
                        Label(loc.localized("toolbar.downloadAllBoxArt"), systemImage: "arrow.down.circle.fill")
                    }
                    .disabled(isDownloading)
                }
            }
            .menuIconsAlwaysVisible()
        } label: {
            Image(systemName: "photo.stack")
        }
        .help(loc.localized("toolbar.boxArtOptions"))
        .toolbarIconStyle()
    }

    /// Input device picker for the active system.
    private var inputDeviceMenu: some View {
        Menu {
            Section(loc.localized("toolbar.inputDevice")) {
                inputDeviceButtons
            }
            .menuIconsAlwaysVisible()
        } label: {
            HStack(spacing: 4) {
                let hasControllers = controllerService.connectedControllers.contains(where: { !$0.isKeyboard })
                if hasControllers {
                    Image(systemName: "keyboard")
                    Image(systemName: "gamecontroller")
                } else {
                    Image(systemName: "keyboard")
                }
            }
        }
        .help(loc.localized("toolbar.inputDevice"))
        .toolbarIconStyle()
    }

    private var notificationButton: some View {
        Button {
            showNotificationPopover.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "bell")
                if notificationHistory.unreadCount > 0 {
                    // Counted pill next to the bell, the same language as the
                    // library chips. A corner badge clipped the small toolbar icon.
                    Text(notificationHistory.unreadCount > 99 ? "99+" : "\(notificationHistory.unreadCount)")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(AppColors.textOnAccent(for: AppColors.brandAccent, colorScheme: colorScheme))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(AppColors.brandAccent))
                }
            }
        }
        .toolbarIconStyle()
        .help(loc.localized("toolbar.notifications"))
        .popover(isPresented: $showNotificationPopover, arrowEdge: .bottom) {
            NotificationPopoverView(showAll: $showNotificationCenterSheet)
                .gamepadDismissable { showNotificationPopover = false }
        }
    }

    private var helpButton: some View {
        Button {
            showHelpSheet = true
        } label: {
            Image(systemName: "questionmark.circle")
        }
        .help(loc.localized("toolbar.help"))
        .toolbarIconStyle()
        .popover(isPresented: $showHelpSheet, arrowEdge: .bottom) {
            HelpSheetView()
                .gamepadDismissable { showHelpSheet = false }
        }
    }

    private var settingsButton: some View {
        Button {
            if let mainMenu = NSApp.mainMenu {
                for item in mainMenu.items {
                    if let submenu = item.submenu {
                        for subItem in submenu.items {
                            if subItem.title == "Settings…" || subItem.title == "Preferences…" {
                                if let action = subItem.action {
                                    NSApp.sendAction(action, to: subItem.target, from: subItem)
                                }
                                return
                            }
                        }
                    }
                }
            }
            NSApp.windows.first { $0.identifier?.rawValue == "settings" }?.makeKeyAndOrderFront(nil)
        } label: {
            Label(loc.localized("app.settings"), systemImage: "gearshape")
                .labelStyle(.iconOnly)
        }
        .help(loc.localized("app.settings"))
        .toolbarIconStyle()
    }

    private var libraryObserved: some View {
        libraryChrome
    .sheet(isPresented: $showBoxArtDownloadSheet) {
        BoxArtDownloadSheet(
            isPresented: $showBoxArtDownloadSheet,
            onDownload: { reDownload, generateHoloMasks in
                triggerBatchDownload(reDownload: reDownload, generateHoloMasks: generateHoloMasks)
            }
        )
    }
    .sheet(item: $manualBoxArtSearchROM) { rom in
        BoxArtPickerView(rom: rom)
            .gamepadDismissable { manualBoxArtSearchROM = nil }
    }
    .sheet(isPresented: $showNotificationCenterSheet) {
        NotificationCenterSheetView()
            .gamepadDismissable { showNotificationCenterSheet = false }
    }
    .sheet(item: $systemPickerItem, onDismiss: { systemPickerItem = nil }) { item in
        SystemPickerView(roms: item.roms, library: library) {
            systemPickerItem = nil
        }
        .gamepadDismissable { systemPickerItem = nil }
    }
        .onAppear {
            // Recompute columns from saved zoom level
            updateColumnCountFromZoom()
            if case .category(let id) = filter {
                applyCategoryConfig(for: id)
            } else {
                applyGlobalConfig()
            }

            // Sync view model with restored sort settings
            viewModel.updateFilters(
                filter: effectiveFilter,
                searchText: searchText,
                activeFilters: activeFilters,
                sortOrder: sortOrder,
                sortAscending: sortAscending,
                selectedGenres: selectedGenres
            )

            // Contextually resolve local boxarts for the current view
            handleFilterChange(effectiveFilter)
            
            // Add notification observers for menu commands
            setupMenuNotificationObservers()
        }
        .onReceive(NotificationCenter.default.publisher(for: .addROMFolder)) { _ in
            pickFolder()
        }
        .onReceive(NotificationCenter.default.publisher(for: .viewModeChanged)) { notification in
            if let mode = notification.object as? String {
                if mode == "grid" {
                    viewMode = .grid
                } else if mode == "list" {
                    viewMode = .list
                } else if mode == "tv" {
                    viewMode = .tv
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sortChanged)) { _ in
            nudgeDeck()
            if case .category(let id) = filter,
               let cfg = loadCategoryConfig(for: id) {
                sortOrder = LibrarySortOrder(rawValue: cfg.sortOrder) ?? sortOrder
                sortAscending = cfg.sortAscending
            } else {
                let sort = LibrarySortOrder.load()
                sortOrder = sort.order
                sortAscending = sort.ascending
            }
            viewModel.updateFilters(
                filter: effectiveFilter,
                searchText: searchText,
                activeFilters: activeFilters,
                sortOrder: sortOrder,
                sortAscending: sortAscending,
                selectedGenres: selectedGenres
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: .saveSearchAsCategoryRequested)) { _ in
            saveSearchAsCategory()
        }
        .onReceive(NotificationCenter.default.publisher(for: .filterToggled)) { notification in
            if let rawValue = notification.object as? String {
                if activeFilters.contains(rawValue) {
                    activeFilters.remove(rawValue)
                } else {
                    activeFilters.insert(rawValue)
                }
                viewModel.updateFilters(
                    filter: effectiveFilter,
                    searchText: searchText,
                    activeFilters: activeFilters,
                    sortOrder: sortOrder,
                    sortAscending: sortAscending,
                    selectedGenres: selectedGenres
                )
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .zoomChanged)) { notification in
            guard let action = notification.object as? String else { return }
            withAnimation(.interpolatingSpring(stiffness: 150, damping: 20)) {
                switch action {
                case "in":
                    continuousZoom = min(1.0, continuousZoom + 0.1)
                case "out":
                    continuousZoom = max(0.0, continuousZoom - 0.1)
                case "reset":
                    continuousZoom = 0.5
                default:
                    break
                }
            }
            updateColumnCountFromZoom()
        }
        .onReceive(NotificationCenter.default.publisher(for: .languageChanged)) { _ in
            // Language changes are handled by SystemPreferences automatically via AppSettings
        }
        .onReceive(NotificationCenter.default.publisher(for: .boxArtStyleChanged)) { _ in
            // Trigger UI refresh for box art style change
        }
        .onReceive(NotificationCenter.default.publisher(for: .boxArtVisibilityChanged)) { _ in
            // Trigger UI refresh - handled by AppSettings getBool in view
        }
        .onReceive(NotificationCenter.default.publisher(for: .navigateToFilter)) { notification in
            handleNavigateToFilter(notification)
        }
        .onChange(of: filter) { oldFilter, newFilter in
            nudgeDeck()
            if case .category(let oldID) = oldFilter {
                saveCategoryConfig(for: oldID)
            }
            if case .category(let newID) = newFilter {
                applyCategoryConfig(for: newID)
            } else {
                isLoadingConfig = true
                applyGlobalConfig()
                isLoadingConfig = false
            }
            handleFilterChange(newFilter)
            viewModel.updateFilters(
                filter: newFilter,
                searchText: searchText,
                activeFilters: activeFilters,
                sortOrder: sortOrder,
                sortAscending: sortAscending,
                selectedGenres: selectedGenres
            )
        }
        .onChange(of: activeFilters) { _, _ in
            guard !isLoadingConfig else { return }
            nudgeDeck()
            if case .category(let id) = filter {
                saveCategoryConfig(for: id)
            }
        }
        .onChange(of: selectedGenres) { _, _ in
            guard !isLoadingConfig else { return }
            nudgeDeck()
            if case .category(let id) = filter {
                saveCategoryConfig(for: id)
            }
        }
        .onChange(of: searchText) { _, newValue in
            viewModel.updateFilters(
                filter: effectiveFilter,
                searchText: newValue,
                activeFilters: activeFilters,
                sortOrder: sortOrder,
                sortAscending: sortAscending,
                selectedGenres: selectedGenres
            )
        }
        .onChange(of: viewMode) { _, newMode in
            // The floating section pill belongs to one grid; a mode swap must
            // not carry the previous grid's section over.
            visibleSection = nil
            if newMode != .tv { _previousViewMode = newMode }
            // Persist the *previous* (non-TV) mode when entering TV mode so
            // exiting TV restores grid/list/holo instead of falling back to grid.
            guard !isLoadingConfig else {
                gamepadNav.columnCount = newMode == .list ? 1 : columnCount
                if newMode == .tv {
                    TVModeSettingsManager.shared.enter()
                    let restore = previousViewMode
                    DispatchQueue.main.async { viewMode = restore }
                }
                return
            }
            if case .category(let id) = filter {
                saveCategoryConfig(for: id)
            } else {
                AppSettings.set("gridViewMode", value: newMode == .tv ? _previousViewMode.rawValue : newMode.rawValue)
            }
            gamepadNav.columnCount = newMode == .list ? 1 : columnCount
            if newMode == .tv {
                TVModeSettingsManager.shared.enter()
                let restore = previousViewMode
                DispatchQueue.main.async { viewMode = restore }
            }
        }
    }

    var body: some View {
        libraryObserved
        .onDisappear {
            // Save zoom level persistently (backup)
            AppSettings.setDouble("gridZoomLevel", value: continuousZoom)
        }
        // Refresh grid when box art is updated from elsewhere (e.g., game info page)
        // We do NOT clear the entire ImageCache or trigger full-grid reloads.
        // Each GameCardView's .task(id: rom.id) will automatically reload
        // when its specific hasBoxArt changes.
        // MARK: - Keyboard Shortcuts
        // Cmd+F focuses search field
        .background {
            Button("") { searchFocused.wrappedValue = true }
                .keyboardShortcut(KeyEquivalent("f"), modifiers: .command)
                .hidden()
        }
        // Note: Delete key handling via onKeyPress requires macOS 14+
        // For macOS 13, users can use context menu or confirm delete action
    }

    // Whether the current filter is a system view (used to enable/disable box art style).
    private var isSystemView: Bool {
        if case .system = filter { return true }
        return false
    }

    private func updateColumnCount(width: CGFloat) {
        let cardWidth: CGFloat = 80 + (continuousZoom * 200)
        let spacing: CGFloat = max(6, 16 - (continuousZoom * 8))
        let availableWidth = width - (gridPadding.leading + gridPadding.trailing)
        let computedColumns = max(1, min(8, Int((availableWidth + spacing) / (cardWidth + spacing))))
        columnCount = computedColumns
        gamepadNav.columnCount = computedColumns
    }
    
    private func setupMenuNotificationObservers() {
        // Observers added via onReceive modifiers above
    }
    
    private func restoreFilter(from id: String) -> LibraryFilter? {
        if id == "all" { return .all }
        if id == "favorites" { return .favorites }
        if id == "recent" { return .recent }
        if id == "lastAdded" { return .lastAdded }
        if id == "playHistory" { return .recent } // Play History shows all games sorted by last played
        if id == "hidden" { return .hidden }
        if id == "mameNonGames" { return .mameNonGames }
        if id.hasPrefix("category-") {
            let catID = String(id.dropFirst("category-".count))
            return .category(catID)
        }
        if id.hasPrefix("system-") {
            let sysID = String(id.dropFirst("system-".count))
            if let system = SystemDatabase.system(forID: sysID) {
                return .system(system)
            }
        }
        return nil
    }
    
    private var gridView: some View {
        GridCollectionViewRepresentable(
            roms: $viewModel.displayedROMs,
            romsVersion: viewModel.displayedROMsVersion,
            selection: $selectedROMs,
            primarySelection: Binding(
                get: { selectedROM },
                set: { selectedROM = $0 }
            ),
            groupedBySystem: sortOrder.isSystemSort,
            zoomLevel: continuousZoom,
            filter: filter,
            raEnabled: raService.isEnabled,
            gridPadding: gridPadding,
            boxArtVersion: boxArtService.boxArtUpdated,
            onDoubleClick: { rom in
                Task { await launchGame(rom) }
            },
            onTap: { [self] rom, index in
                handleTap(on: rom, at: index)
            },
            contextMenuProvider: { [self] rom in contextMenu(for: rom) },
            library: library,
            categoryManager: categoryManager,
            onVisibleSectionChange: { section in
                setVisibleSection(section)
            }
        )
        .onChange(of: gamepadNav.contentIndex) { _, newIndex in
            guard gamepadNav.activeZone == .content else { return }
            gridScrollTarget = newIndex
        }
        .onChange(of: gridScrollTarget) { _, newIndex in
            guard newIndex != nil else { return }
            gridScrollTarget = nil
        }
    }
    
    private var holoGridView: some View {
        HoloGridCollectionViewRepresentable(
            roms: $viewModel.displayedROMs,
            romsVersion: viewModel.displayedROMsVersion,
            selection: $selectedROMs,
            primarySelection: Binding(
                get: { selectedROM },
                set: { selectedROM = $0 }
            ),
            groupedBySystem: sortOrder.isSystemSort,
            zoomLevel: continuousZoom,
            filter: filter,
            raEnabled: raService.isEnabled,
            gridPadding: gridPadding,
            boxArtVersion: boxArtService.boxArtUpdated,
            onDoubleClick: { rom in
                Task { await launchGame(rom) }
            },
            onTap: { [self] rom, index in
                handleTap(on: rom, at: index)
            },
            contextMenuProvider: { [self] rom in contextMenu(for: rom) },
            library: library,
            categoryManager: categoryManager,
            onVisibleSectionChange: { section in
                setVisibleSection(section)
            }
        )
        .onChange(of: gamepadNav.contentIndex) { _, newIndex in
            guard gamepadNav.activeZone == .content else { return }
            gridScrollTarget = newIndex
        }
        .onChange(of: gridScrollTarget) { _, newIndex in
            guard newIndex != nil else { return }
            gridScrollTarget = nil
        }
    }
    
    // MARK: - Gamepad Navigation Handlers

    private func handleGamepadNavUp(columnCount: Int, totalCount: Int) {
        guard gamepadNav.activeZone == .content else { return }
        if gamepadNav.contentIndex >= columnCount {
            gamepadNav.contentIndex -= columnCount
        }
    }

    private func handleGamepadNavDown(columnCount: Int, totalCount: Int) {
        guard gamepadNav.activeZone == .content else { return }
        let newIndex = gamepadNav.contentIndex + columnCount
        guard newIndex < totalCount else { return }
        gamepadNav.contentIndex = newIndex
    }

    private func handleGamepadNavLeft() {
        guard gamepadNav.activeZone == .content else { return }
        if gamepadNav.contentIndex > 0 {
            gamepadNav.contentIndex -= 1
        }
    }

    private func handleGamepadNavRight(totalCount: Int) {
        guard gamepadNav.activeZone == .content else { return }
        if gamepadNav.contentIndex < totalCount - 1 {
            gamepadNav.contentIndex += 1
        }
    }

    private func handleGamepadCycleSort() {
        let genres = GenreManager.shared.getAllDisplayGenres(from: library.roms)

        // System sorts only apply to collections that can span multiple
        // systems; skip them while a single system is in view.
        let systemSortSteps: [GamepadCycleStep] = filter.isSystemView ? [] : [
            GamepadCycleStep(sortOrder: .systemName, sortAscending: false, filter: nil, genre: nil),
            GamepadCycleStep(sortOrder: .systemAge, sortAscending: false, filter: nil, genre: nil),
        ]

        let allSteps: [GamepadCycleStep] = [
            GamepadCycleStep(sortOrder: .name, sortAscending: false, filter: nil, genre: nil),
            GamepadCycleStep(sortOrder: .lastPlayed, sortAscending: false, filter: nil, genre: nil),
            GamepadCycleStep(sortOrder: .lastAdded, sortAscending: false, filter: nil, genre: nil),
            GamepadCycleStep(sortOrder: .playtime, sortAscending: false, filter: nil, genre: nil),
            GamepadCycleStep(sortOrder: .timeToBeat, sortAscending: false, filter: nil, genre: nil),
        ] + systemSortSteps + [
            GamepadCycleStep(sortOrder: .name, sortAscending: false, filter: .noBoxArt, genre: nil),
            GamepadCycleStep(sortOrder: .name, sortAscending: false, filter: .neverPlayed, genre: nil),
            GamepadCycleStep(sortOrder: .name, sortAscending: false, filter: .unscanned, genre: nil),
            GamepadCycleStep(sortOrder: .name, sortAscending: false, filter: .multiplayer, genre: nil),
        ] + genres.map { GamepadCycleStep(sortOrder: .name, sortAscending: false, filter: nil, genre: $0) }

        let currentStep = GamepadCycleStep(
            sortOrder: sortOrder,
            sortAscending: sortAscending,
            filter: activeFilters.compactMap { GameFilterOption(rawValue: $0) }.first,
            genre: selectedGenres.count == 1 ? selectedGenres.first : nil
        )

        let currentIdx: Int = allSteps.firstIndex(of: currentStep) ?? 0
        let next = (currentIdx + 1) % allSteps.count
        r3CycleIndex = next
        applyCycleStep(allSteps[next])
    }

    private func applyCycleStep(_ step: GamepadCycleStep) {
        sortOrder = step.sortOrder
        sortAscending = step.sortAscending
        activeFilters.removeAll()
        if let f = step.filter { activeFilters.insert(f.rawValue) }
        selectedGenres.removeAll()
        if let g = step.genre { selectedGenres.insert(g) }

        if case .category(let id) = filter {
            saveCategoryConfig(for: id)
        } else {
            AppSettings.setString(LibrarySortOrder.orderKey, value: sortOrder.rawValue)
            AppSettings.setBool(LibrarySortOrder.ascendingKey, value: sortAscending)
        }
        viewModel.updateFilters(
            filter: filter,
            searchText: searchText,
            activeFilters: activeFilters,
            sortOrder: sortOrder,
            sortAscending: sortAscending,
            selectedGenres: selectedGenres
        )
    }

    private func handleGamepadContextMenu() {
        if gamepadNav.activeZone == .sidebar {
            NotificationCenter.default.post(name: .gamepadSidebarContextMenu, object: nil)
        } else if gamepadNav.activeZone == .content {
            handleGamepadContentContextMenu()
        }
    }

    private func handleGamepadContentContextMenu() {
        guard gamepadNav.contentIndex >= 0,
              gamepadNav.contentIndex < viewModel.displayedROMs.count else { return }
        let rom = viewModel.displayedROMs[gamepadNav.contentIndex]
        selectedROM = rom
        let targetIDs = Array(selectedROMs.union([rom.id]))
        let targetIDsSet = Set(targetIDs)
        var items: [GamepadContextMenuItem] = [
            .init(title: loc.localized("contextMenu.seeGameInfo")) { [self] in openWindow(id: "game-info", value: rom.id) },
            .init(title: loc.localized("contextMenu.launchGame")) { [self] in Task { await launchGame(rom) } },
            .separator
        ]
        for category in categoryManager.categories {
            let isInCategory = categoryManager.contains(rom, categoryID: category.id)
            if isInCategory {
                items.append(.init(title: "✓ \(category.name)") { [self] in
                    categoryManager.removeRomsFromCategory([rom], categoryID: category.id)
                })
            } else {
                items.append(.init(title: category.name) { [self] in
                    categoryManager.addRomsToCategory([rom], categoryID: category.id)
                })
            }
        }
        let targetROMs = targetIDsSet.compactMap { library.rom(withID: $0) }
        let categoriesForTargetGames = categoryManager.categories(containingAnyOf: targetROMs)
        if !categoriesForTargetGames.isEmpty {
            items.append(.init(title: loc.localized("contextMenu.removeFromAllCategories")) { [self] in
                for category in categoriesForTargetGames {
                    categoryManager.removeRomsFromCategory(targetROMs, categoryID: category.id)
                }
            })
        }
        items.append(.separator)
        items.append(.init(title: loc.localized("contextMenu.moveToSystem")) { [self] in
            systemPickerItem = SystemPickerItem(roms: targetROMs)
        })
        items.append(.separator)
        let favTitle = rom.isFavorite ? loc.localized("contextMenu.removeFromFavorites") : loc.localized("contextMenu.addToFavorites")
        items.append(.init(title: favTitle) { [self] in
            var updated = rom
            updated.isFavorite.toggle()
            library.updateROM(updated)
        })
        items.append(.init(title: loc.localized("contextMenu.renameGame")) { [self] in
            renameText = rom.customName ?? rom.metadata?.title ?? rom.name
            renamingROM = rom
        })
        items.append(.init(title: loc.localized("contextMenu.getBoxArt")) { manualBoxArtSearchROM = rom })
        items.append(.init(title: loc.localized("contextMenu.revealInFinder")) { NSWorkspace.shared.selectFile(rom.path.path, inFileViewerRootedAtPath: "") })
        items.append(.separator)
        if rom.isHidden {
            items.append(.init(title: loc.localized("contextMenu.unhideGame")) { [self] in unhideGame(rom) })
        } else {
            items.append(.init(title: loc.localized("contextMenu.hideGame")) { [self] in hideGame(rom) })
            items.append(.init(title: loc.localized("contextMenu.deleteGame"), isDestructive: true) { showDeleteSheet(for: rom) })
        }
        GamepadContextMenuState.shared.show(items)
    }

    // MARK: - Zoom Calculations
    
    // The scale factor applied to the entire grid content
    private var gridScale: CGFloat {
        // Base scale starts at 0.7 and goes up to 1.3
        0.7 + (continuousZoom * 0.6)
    }
    
    // Dynamic spacing between grid items based on zoom
    private var gridSpacing: CGFloat {
        // Less spacing when zoomed in (cards are bigger)
        12 + ((1.0 - continuousZoom) * 12)
    }
    
    // Horizontal padding adjusts with zoom to prevent edge clipping
    private var horizontalPadding: CGFloat {
        20 + ((1.0 - continuousZoom) * 12)
    }
    
    // Combined grid padding
    private var gridPadding: EdgeInsets {
        EdgeInsets(top: 12, leading: horizontalPadding, bottom: 12, trailing: horizontalPadding)
    }
    
    private func handleTap(on rom: ROM, at index: Int) {
        let modifiers = NSEvent.modifierFlags
        
        if modifiers.contains(.command) {
            if selectedROMs.contains(rom.id) {
                selectedROMs.remove(rom.id)
                if selectedROMs.isEmpty {
                    selectedROM = nil
                }
            } else {
                selectedROMs.insert(rom.id)
                selectedROM = rom
            }
            lastSelectedIndex = index
        } else if modifiers.contains(.shift), let lastIndex = lastSelectedIndex {
            let range = min(lastIndex, index)...max(lastIndex, index)
            let rangeIDs = range.compactMap { i in
                i < viewModel.displayedROMs.count ? viewModel.displayedROMs[i].id : nil
            }
            selectedROMs.formUnion(rangeIDs)
            selectedROM = rom
        } else {
            selectedROMs.removeAll()
            selectedROM = rom
            lastSelectedIndex = index
        }
    }

    private var listView: some View {
        // Created once per body evaluation. Rows are hosted in an
        // NSTableView (see ListTableView.swift), so nothing here runs per
        // row — O(visible) row configuration, like the grid/holo views.
        let rowActions = GameListRowView.Actions(
            onLaunch: { rom in Task { await launchGame(rom) } },
            onTap: { rom, index in handleListTap(on: rom, at: index) },
            onContextMenu: { rom in contextMenu(for: rom) },
            dragItemsFor: { rom, isSelected in
                guard isSelected else { return [rom] }
                var dragIDs = selectedROMs
                if let singleSelection = selectedROM {
                    dragIDs.insert(singleSelection.id)
                }
                return viewModel.displayedROMs.filter { dragIDs.contains($0.id) }
            },
            onDragStarted: { items in
                draggedROMs = items
                dragState.startDrag(gameIDs: items.map { $0.id })
            }
        )
        return ListTableViewRepresentable(
            roms: $viewModel.displayedROMs,
            romsVersion: viewModel.displayedROMsVersion,
            selection: $selectedROMs,
            primarySelection: Binding(
                get: { selectedROM },
                set: { selectedROM = $0 }
            ),
            groupedBySystem: sortOrder.isSystemSort,
            zoomLevel: zoomLevel,
            // Under a system sort the section header already names the
            // system — the per-row system label is redundant.
            showSystemLabel: !filter.isSystemView && !sortOrder.isSystemSort,
            raEnabled: raService.isEnabled,
            boxArtVersion: boxArtService.boxArtUpdated,
            lastSelectedIndex: lastSelectedIndex,
            actions: rowActions,
            library: library,
            categoryManager: categoryManager,
            scrollTargetRow: $listScrollTargetRow
        )
        .background(Color.clear)
        .onAppear {
            gamepadNav.columnCount = 1
            gamepadNav.contentItemCount = viewModel.displayedROMs.count
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { event in
                ScrollActivity.isScrolling = true
                scrollDebounceTimer?.invalidate()
                scrollDebounceTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { _ in
                    // The timer is scheduled on the main run loop, so this
                    // closure always runs on the main actor.
                    MainActor.assumeIsolated { ScrollActivity.isScrolling = false }
                }
                return event
            }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                if (event.keyCode == 36 || event.keyCode == 76),
                   !searchFocused.wrappedValue,
                   let rom = selectedROM {
                    Task { await launchGame(rom) }
                }
                return event
            }
        }
        .onDisappear {
            if let monitor = scrollMonitor {
                NSEvent.removeMonitor(monitor)
            }
            if let monitor = keyMonitor {
                NSEvent.removeMonitor(monitor)
            }
            scrollDebounceTimer?.invalidate()
        }
        .onChange(of: gamepadNav.contentIndex) { _, newIndex in
            guard gamepadNav.activeZone == .content, viewMode == .list else { return }
            guard newIndex >= 0, newIndex < viewModel.displayedROMs.count else { return }
            selectedROM = viewModel.displayedROMs[newIndex]
            listScrollTargetRow = newIndex
        }
        .onChange(of: viewModel.displayedROMs.count) { _, newCount in
            gamepadNav.contentItemCount = newCount
            gamepadNav.clampCurrentIndex()
        }
    }

    // Defers menu-tree construction out of row-content evaluation. SwiftUI
    // invokes `.contextMenu`'s builder (and `Menu.init` flattens its content)
    // eagerly on every row re-eval — during wheel scrolling that rebuilt the
    // full ~20-item menu per visible row per frame. Wrapping the builder in
    // this struct stores only a cheap closure; the tree is materialized in
    // `body`, when the menu content is actually resolved.
    struct LazyContextMenuContent: View {
        let build: () -> AnyView
        var body: some View {
            build()
        }
    }

    private func handleListTap(on rom: ROM, at index: Int) {
        let modifiers = NSEvent.modifierFlags
        
        if modifiers.contains(.command) {
            if selectedROMs.contains(rom.id) {
                selectedROMs.remove(rom.id)
                if selectedROMs.isEmpty {
                    selectedROM = nil
                }
            } else {
                selectedROMs.insert(rom.id)
                selectedROM = rom
            }
            lastSelectedIndex = index
        } else if modifiers.contains(.shift), let lastIndex = lastSelectedIndex {
            let range = min(lastIndex, index)...max(lastIndex, index)
            let rangeIDs = range.compactMap { i in
                i < viewModel.displayedROMs.count ? viewModel.displayedROMs[i].id : nil
            }
            selectedROMs.formUnion(rangeIDs)
            selectedROM = rom
        } else {
            selectedROMs.removeAll()
            selectedROM = rom
            lastSelectedIndex = index
        }
    }

    private var zoomLevel: Double {
        continuousZoom
    }
    
    private func updateColumnCountFromZoom() {
        let cardWidth: CGFloat = 80 + (continuousZoom * 200)
        let spacing: CGFloat = max(6, 16 - (continuousZoom * 8))
        let cols = max(1, min(8, Int((800 + spacing) / (cardWidth + spacing))))
        columnCount = cols
        gamepadNav.columnCount = cols
    }

    @State private var scanningMessageIndex = 0
    
    private var scanningMessages: [String] {[
            loc.localized("library.scanningLibrary"),
            loc.localized("library.identifyingGames"),
            loc.localized("library.buildingShelf"),
            loc.localized("library.fetchingBoxArt"),
            loc.localized("library.organizingByPlatform"),
            loc.localized("library.almostReady")
        ]
    }
    
    private var scanningOverlay: some View {
        VStack(spacing: 20) {
            ZStack {
                // CRT monitor frame
                RoundedRectangle(cornerRadius: 14)
                    .stroke(AppColors.brandAccent.opacity(0.3), lineWidth: 2)
                    .frame(width: 72, height: 72)

                // Warm glow
                RoundedRectangle(cornerRadius: 14)
                    .fill(AppColors.brandAccent.opacity(0.08))
                    .frame(width: 72, height: 72)

                // Animated pulse ring
                Circle()
                    .stroke(AppColors.brandAccent.opacity(0.3), lineWidth: 2)
                    .frame(width: 60, height: 60)
                    .scaleEffect(1.0 + library.scanProgress * 0.5)
                    .opacity(1.0 - library.scanProgress * 0.8)

                // Controller icon with warm glow
                Image(systemName: "arcade.stick")
                    .font(.system(size: 28))
                    .foregroundStyle(AppGradients.accent)
                    .shadow(color: AppColors.brandAccent.opacity(0.4), radius: 6)
            }
            .modifier(ScanningPulseAnimation())

            BouncingProgressBar()
                .frame(width: 320)

            Group {
                Text(library.roms.count > 0
                     ? "\(scanningMessages[scanningMessageIndex]) (\(library.roms.count))"
                     : scanningMessages[scanningMessageIndex])
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                    .contentTransition(.numericText())
            }
            .font(.body)
            .onReceive(Timer.publish(every: 3, on: .main, in: .common).autoconnect()) { _ in
                if library.isScanning {
                    withAnimation(.easeInOut(duration: 0.45)) {
                        scanningMessageIndex = (scanningMessageIndex + 1) % scanningMessages.count
                    }
                }
            }

            Button(role: .cancel) {
                library.stopScan()
            } label: {
                Label("Stop", systemImage: "stop.fill")
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
.clipped()
    }

    @State private var boxArtDownloadMessageIndex = 0

    private var boxArtDownloadMessages: [String] {[
        loc.localized("library.boxArtDownloading"),
        loc.localized("library.boxArtFetchingCovers"),
        loc.localized("library.boxArtMatchingRegion"),
        loc.localized("library.boxArtAlmostDone")
    ]}

    private var boxArtDownloadProgress: Double {
        guard downloadProgress.total > 0 else { return 0 }
        return Double(downloadProgress.current) / Double(downloadProgress.total)
    }

    private var boxArtDownloadOverlay: some View {
        VStack(spacing: 20) {
            HStack(spacing: 8) {
                Image(systemName: holoGenerating ? "wand.and.stars" : "arrow.down.circle")
                    .foregroundStyle(AppColors.brandAccent)
                Text(holoGenerating
                     ? loc.localized("library.boxArtPhaseHolo")
                     : loc.localized("library.boxArtPhaseDownload"))
                    .font(.headline)
                    .foregroundStyle(AppColors.textPrimary(colorScheme))
            }
            .contentTransition(.numericText())

            if carouselBoxArtURLs.isEmpty {
                ZStack {
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(AppColors.brandAccent.opacity(0.3), lineWidth: 2)
                        .frame(width: 72, height: 72)

                    RoundedRectangle(cornerRadius: 14)
                        .fill(AppColors.brandAccent.opacity(0.08))
                        .frame(width: 72, height: 72)

                    Circle()
                        .stroke(AppColors.brandAccent.opacity(0.3), lineWidth: 2)
                        .frame(width: 60, height: 60)
                        .scaleEffect(1.0 + boxArtDownloadProgress * 0.3)
                        .opacity(1.0 - boxArtDownloadProgress * 0.6)

                    Image(systemName: "photo.artframe")
                        .font(.system(size: 28))
                        .foregroundStyle(AppGradients.accent)
                        .shadow(color: AppColors.brandAccent.opacity(0.4), radius: 6)
                }
                .modifier(ScanningPulseAnimation())
            } else {
                BoxArtMarquee(urls: carouselBoxArtURLs, offset: $marqueeOffset)
                    .frame(height: 180)
                    .padding(.horizontal, -20)
                    .mask(
                        HStack(spacing: 0) {
                            LinearGradient(colors: [.clear, .white], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 60)
                            Rectangle().fill(Color.white)
                            LinearGradient(colors: [.white, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 60)
                        }
                    )
            }

            if holoGenerating {
                // Phase 2: holo mask generation
                if holoProgress.total > 0 {
                    ProgressView(value: Double(holoProgress.current), total: Double(holoProgress.total))
                        .progressViewStyle(.linear)
                        .tint(AppColors.brandAccent)
                        .frame(width: 280)

                    Text("\(holoProgress.current)/\(holoProgress.total)")
                        .font(.caption)
                        .foregroundStyle(AppColors.textSecondary(colorScheme))
                        .contentTransition(.numericText())
                } else {
                    BouncingProgressBar()
                        .frame(width: 280)
                }

                Group {
                    Text(loc.localized("library.boxArtGeneratingHolo"))
                        .foregroundColor(AppColors.textSecondary(colorScheme))
                        .contentTransition(.numericText())
                }
                .font(.body)
            } else {
                if downloadProgress.total > 0 {
                    ProgressView(value: boxArtDownloadProgress)
                        .progressViewStyle(.linear)
                        .tint(AppColors.brandAccent)
                        .frame(width: 280)

                    Text("\(downloadProgress.current)/\(downloadProgress.total)")
                        .font(.caption)
                        .foregroundStyle(AppColors.textSecondary(colorScheme))
                        .contentTransition(.numericText())
                } else {
                    BouncingProgressBar()
                        .frame(width: 280)
                }

                Group {
                    Text(boxArtDownloadMessages[boxArtDownloadMessageIndex])
                        .foregroundColor(AppColors.textSecondary(colorScheme))
                        .contentTransition(.numericText())
                }
                .font(.body)
                .onReceive(Timer.publish(every: 3, on: .main, in: .common).autoconnect()) { _ in
                    if isDownloading {
                        withAnimation(.easeInOut(duration: 0.45)) {
                            boxArtDownloadMessageIndex = (boxArtDownloadMessageIndex + 1) % boxArtDownloadMessages.count
                        }
                    }
                }
            }

            if let gameName = currentDownloadGameName {
                Text(verbatim: gameName)
                    .font(.caption)
                    .foregroundStyle(AppColors.textTertiary(colorScheme))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 280)
                    .contentTransition(.numericText())
                    .id(gameName)
            }

            Button(role: .cancel) {
                isDownloading = false
                currentDownloadGameName = nil
                carouselBoxArtURLs = []
                marqueeOffset = 0
                holoGenerating = false
                holoProgress = (0, 0)
            } label: {
                Label("Stop", systemImage: "stop.fill")
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    @State private var emptyStateAppeared = false
    
    private var emptyState: some View {
        ScrollView {
            VStack(spacing: 16) {
                EmptyStateIllustration()
                    .scaleEffect(emptyStateAppeared ? 1 : 0.8)
                    .offset(y: emptyStateAppeared ? 0 : 10)
                    .onAppear {
                        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                            emptyStateAppeared = true
                        } else {
                            withAnimation(.interpolatingSpring(stiffness: 170, damping: 20).delay(0.05)) {
                                emptyStateAppeared = true
                            }
                        }
                    }
                    .modifier(EmptyStateFloatAnimation())
                Text(emptyStateTitle)
                    .font(AppTypography.title2)
                    .foregroundColor(AppColors.textPrimary(colorScheme))
                    .opacity(emptyStateAppeared ? 1 : 0)
                    .offset(y: emptyStateAppeared ? 0 : 8)
                Text(emptyStateDescription)
                    .font(AppTypography.body)
                    .foregroundColor(AppColors.textSecondary(colorScheme))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
                    .opacity(emptyStateAppeared ? 1 : 0)
                    .offset(y: emptyStateAppeared ? 0 : 8)
                emptyStateActions
                    .opacity(emptyStateAppeared ? 1 : 0)
                    .offset(y: emptyStateAppeared ? 0 : 8)
            }
            .padding()
        }
        .frame(maxHeight: .infinity)
        .background(AppDecorativeGradients.warmGlow)
        .clipped()
        .sheet(item: $manualBoxArtSearchROM) { rom in
            BoxArtPickerView(rom: rom)
                .gamepadDismissable { manualBoxArtSearchROM = nil }
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.35).delay(0.1)) {
                emptyStateAppeared = true
            }
        }
    }

    /// One clear next step per empty-state flavour. A dead end is the one place
    /// a library should never leave the player: search and filter dead ends get
    /// a reset, an empty system gets a way back to the full shelf.
    @ViewBuilder
    private var emptyStateActions: some View {
        let hasSearch = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasFilters = !activeFilters.isEmpty || !selectedGenres.isEmpty

        HStack(spacing: 8) {
            if hasSearch {
                Button {
                    searchText = ""
                } label: {
                    Label(loc.localized("library.clearSearch"), systemImage: "xmark.circle")
                }
                .buttonStyle(.borderedProminent)
                .tint(AppColors.brandAccentSecondary)

                if hasFilters {
                    Button {
                        clearEmptyStateFilters()
                    } label: {
                        Label(loc.localized("library.clearFilters"), systemImage: "line.3.horizontal.decrease.circle")
                    }
                    .buttonStyle(.bordered)
                }
            } else if hasFilters {
                Button {
                    clearEmptyStateFilters()
                } label: {
                    Label(loc.localized("library.clearFilters"), systemImage: "line.3.horizontal.decrease.circle")
                }
                .buttonStyle(.borderedProminent)
                .tint(AppColors.brandAccentSecondary)
            } else if library.roms.isEmpty {
                Button {
                    pickFolder()
                } label: {
                    Label(loc.localized("library.addRomFolder"), systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .tint(AppColors.brandAccentSecondary)
            } else if filter.id != LibraryFilter.all.id {
                Button {
                    filter = .all
                } label: {
                    Label(loc.localized("app.allGames"), systemImage: "square.grid.2x2")
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func clearEmptyStateFilters() {
        activeFilters.removeAll()
        selectedGenres.removeAll()
        viewModel.updateFilters(
            filter: effectiveFilter,
            searchText: searchText,
            activeFilters: activeFilters,
            sortOrder: sortOrder,
            sortAscending: sortAscending,
            selectedGenres: selectedGenres
        )
    }

    /// The grids report the section under the viewport top on every scroll.
    /// Fade the floating pill in and out instead of popping it.
    private func setVisibleSection(_ section: LibraryVisibleSection?) {
        guard section != visibleSection else { return }
        if reduceMotion {
            visibleSection = section
        } else {
            withAnimation(.easeOut(duration: 0.18)) {
                visibleSection = section
            }
        }
    }

    /// A short downward tap on the control deck confirms a filter or sort
    /// change. The grid swaps in one frame, so the deck carries the
    /// acknowledgement.
    private func nudgeDeck() {
        guard !reduceMotion else { return }
        deckNudge = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 90_000_000)
            deckNudge = false
        }
    }
    
    private var currentSystem: SystemInfo? {
        if case .system(let system) = filter { return system }
        return nil
    }

    private var emptyStateIcon: String {
        if let system = currentSystem {
            return system.iconName
        } else if !activeFilters.isEmpty && searchText.isEmpty {
            return "line.3.horizontal.decrease.circle"
        } else if !searchText.isEmpty {
            return "magnifyingglass"
        } else if library.roms.isEmpty {
            return "tray"
        } else {
            return "tray"
        }
    }

    private var emptyStateTitle: String {
        if let system = currentSystem {
            let name = system.sidebarDisplayName
            if !searchText.isEmpty {
                return loc.localized("library.nothingMatchingInSystem")
                    .replacingOccurrences(of: "{0}", with: name)
                    .replacingOccurrences(of: "{1}", with: searchText)
            }
            return loc.localized("library.noGamesInSystem").replacingOccurrences(of: "{0}", with: name)
        } else if !activeFilters.isEmpty && searchText.isEmpty {
            return loc.localized("library.noGamesMatchFilters")
        } else if !searchText.isEmpty {
            return loc.localized("library.nothingMatching").replacingOccurrences(of: "{0}", with: searchText)
        } else if library.roms.isEmpty {
            return loc.localized("library.gamingShelfEmpty")
        } else {
            return loc.localized("library.nothingHere")
        }
    }

    private var emptyStateDescription: String {
        if currentSystem != nil {
            return loc.localized("library.tryOtherSystems")
        } else if !activeFilters.isEmpty && searchText.isEmpty {
            return loc.localized("library.tryLooseningFilters")
        } else if !searchText.isEmpty {
            return loc.localized("library.tryDifferentSearch")
        } else if library.roms.isEmpty {
            return loc.localized("library.addFolderDescription")
        } else {
            return loc.localized("library.tryDifferentCategory")
        }
    }
    
    // Opens a folder picker to add ROM folders to the library.
    // This empty-state CTA gives users a direct path to value when no games exist.
    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.message = loc.localized("library.selectFolders")
        panel.prompt = loc.localized("library.addFolders")
        if panel.runModal() == .OK {
            for url in panel.urls {
                library.addLibraryFolder(url: url)
            }
        }
    }

    private func contextMenu(for rom: ROM) -> AnyView {
        let targetIDs = Array(selectedROMs.union([rom.id]))
        let targetIDsSet = Set(targetIDs)
        // O(selection) lookups via the library index — was a full-ROMs filter.
        let menuTargetROMs = targetIDsSet.compactMap { library.rom(withID: $0) }
        // The engine scans lightweight metadata; it only runs when the menu opens.
        let similarGames = SimilarGamesEngine.recommendations(for: rom, in: library.roms, limit: 5)

        return AnyView(
            Group {
                if let smart = activeSmartCategory,
                   categoryManager.contains(rom, categoryID: smart.id) {
                    Button {
                        categoryManager.removeRomsFromCategory(menuTargetROMs, categoryID: smart.id)
                    } label: {
                        Label(loc.localized("contextMenu.removeFromSmart"), systemImage: "bolt.slash.fill")
                    }

                    Divider()
                }

                Button {
                    openWindow(id: "game-info", value: rom.id)
                } label: {
                    Label(loc.localized("contextMenu.seeGameInfo"), systemImage: "info.circle")
                }

                Button {
                    Task {
                        await launchGame(rom)
                    }
                } label: {
                    Label(loc.localized("contextMenu.launchGame"), systemImage: "play.fill")
                }

                if !similarGames.isEmpty {
                    Menu {
                        ForEach(similarGames) { match in
                            Button {
                                openWindow(id: "game-info", value: match.rom.id)
                            } label: {
                                Label(
                                    match.rom.displayName,
                                    systemImage: SystemDatabase.system(forID: match.rom.systemID ?? "")?.iconName ?? "gamecontroller"
                                )
                            }
                        }
                    } label: {
                        Label(loc.localized("contextMenu.similarGames"), systemImage: "sparkles")
                    }
                }

                Button {
                    renameText = rom.customName ?? rom.metadata?.title ?? rom.name
                    renamingROM = rom
                } label: {
                    Label(loc.localized("contextMenu.renameGame"), systemImage: "pencil")
                }

                if NewGamesPolicy.isNew(rom) {
                    Button {
                        library.markNewSeen(rom)
                    } label: {
                        Label(loc.localized("contextMenu.markAsSeen"), systemImage: "checkmark.circle")
                    }
                }

                Divider()

                Menu {
                    Group {
                    Button {
                        createCategoryTargetROMs = menuTargetROMs
                        showCreateCategorySheet = true
                    } label: {
                        Label(loc.localized("contextMenu.newCategory"), systemImage: "plus.circle")
                    }

                    if !categoryManager.categories.isEmpty {
                        Divider()
                    }

                    ForEach(categoryManager.categories) { category in
                        categoryToggleMenu(category, rom: rom, targets: menuTargetROMs)
                    }

                    let categoriesForTargetGames = categoryManager.categories(containingAnyOf: menuTargetROMs)
                    if !categoriesForTargetGames.isEmpty {
                        Divider()
                        Button(role: .destructive) {
                            for category in categoriesForTargetGames {
                                categoryManager.removeRomsFromCategory(menuTargetROMs, categoryID: category.id)
                            }
                        } label: {
                            Label(loc.localized("contextMenu.removeFromAllCategories"), systemImage: "folder.badge.minus")
                        }
                    }
                    }
                    .menuIconsAlwaysVisible()
                } label: {
                    Label(loc.localized("contextMenu.categories"), systemImage: "folder.badge.plus")
                }

                // One-click action for the category used most recently this
                // session, so adding to it does not need the submenu.
                if let recent = categoryManager.lastUsedCategory {
                    let isInRecent = categoryManager.contains(rom, categoryID: recent.id)
                    Button {
                        if isInRecent {
                            categoryManager.removeRomsFromCategory(menuTargetROMs, categoryID: recent.id)
                        } else {
                            categoryManager.addRomsToCategory(menuTargetROMs, categoryID: recent.id)
                        }
                    } label: {
                        Label {
                            Text(isInRecent
                                 ? String(format: loc.localized("contextMenu.removeFromCategory"), recent.name)
                                 : String(format: loc.localized("contextMenu.addToCategory"), recent.name))
                        } icon: {
                            Image(nsImage: GameCategoryMenuImage.image(for: recent))
                        }
                    }
                }

                    Divider()
                    Button {
                        systemPickerItem = SystemPickerItem(roms: menuTargetROMs)
                    } label: {
                        Label(loc.localized("contextMenu.moveToSystem"), systemImage: "arrow.triangle.swap")
                    }
                    
                    Divider()
                    Button {
                    var updated = rom
                    updated.isFavorite.toggle()
                    library.updateROM(updated)
                } label: {
                    Label(
                        rom.isFavorite ? loc.localized("contextMenu.removeFromFavorites") : loc.localized("contextMenu.addToFavorites"),
                        systemImage: rom.isFavorite ? "star.slash" : "star"
                    )
                }
                Divider()
                Button {
                    manualBoxArtSearchROM = rom
                } label: {
                    Label(loc.localized("contextMenu.getBoxArt"), systemImage: "photo")
                }
                Button {
                    NSWorkspace.shared.selectFile(rom.path.path, inFileViewerRootedAtPath: "")
                } label: {
                    Label(loc.localized("contextMenu.revealInFinder"), systemImage: "folder")
                }

                Divider()
                if rom.isHidden {
                    Button {
                        unhideGame(rom)
                    } label: {
                        Label(loc.localized("contextMenu.unhideGame"), systemImage: "eye")
                    }
                } else {
                    Button {
                        hideGame(rom)
                    } label: {
                        Label(loc.localized("contextMenu.hideGame"), systemImage: "eye.slash")
                    }
                    Button(role: .destructive) {
                        showDeleteSheet(for: rom)
                    } label: {
                        Label(loc.localized("contextMenu.deleteGame"), systemImage: "trash")
                    }
                }
            }
            .menuIconsAlwaysVisible()
        )
    }

    // One category row in the game context menu. A Toggle so macOS draws its
    // own checkmark for membership; the icon is a colorized NSImage because
    // menus drop SwiftUI tinting (see GameCategoryMenuImage).
    @ViewBuilder
    private func categoryToggleMenu(_ category: GameCategory, rom: ROM, targets: [ROM]) -> some View {
        Toggle(isOn: Binding(
            get: { categoryManager.contains(rom, categoryID: category.id) },
            set: { isOn in
                if isOn {
                    categoryManager.addRomsToCategory(targets, categoryID: category.id)
                } else {
                    categoryManager.removeRomsFromCategory(targets, categoryID: category.id)
                }
            }
        )) {
            Label {
                Text(category.name)
            } icon: {
                Image(nsImage: GameCategoryMenuImage.image(for: category))
            }
        }
    }

    // MARK: - Delete/Hide Game Actions

    private func showDeleteSheet(for rom: ROM) {
        gameToDelete = rom
    }

    private func hideGame(_ rom: ROM) {
        var updated = rom
        updated.isHidden = true
        library.updateROM(updated)

        NotificationHistoryManager.shared.post(
            icon: "eye.slash",
            title: loc.localized("pill.gameHidden"),
            subtitle: rom.displayName,
            autoDismissDelay: 5,
            actionLabel: loc.localized("pill.undo"),
            actionType: "undoHide",
            actionPayload: ROMActionPayload(romID: rom.id)
        )
    }

    private func unhideGame(_ rom: ROM) {
        var updated = rom
        updated.isHidden = false
        library.updateROM(updated)
    }

    private func deleteGameAndROM(_ rom: ROM) {
        if let innerPath = rom.innerROMPath,
           ArchiveExtractor.archiveExtensions.contains(rom.path.pathExtension.lowercased()) {
            deleteROMInArchive(rom, innerPath: innerPath)
        } else {
            deleteRegularFile(rom)
        }
    }

    private func deleteRegularFile(_ rom: ROM) {
        var trashURL: URL?
        var referencedTrashPairs: [(original: URL, trash: URL)] = []

        let containerExts: Set<String> = ["cue", "m3u", "gdi", "ccd", "toc", "mds"]
        let isContainer = containerExts.contains(rom.path.pathExtension.lowercased())
        let referencedFiles = isContainer ? ROMIdentifier.getReferencedFiles(in: rom.path) : []

        do {
            var resultingURL: NSURL?
            try FileManager.default.trashItem(at: rom.path, resultingItemURL: &resultingURL)
            trashURL = resultingURL as? URL
            LoggerService.info(category: "LibraryGridView", "ROM file moved to trash: \(rom.path.lastPathComponent)")
        } catch {
            LoggerService.warning(category: "LibraryGridView", "Failed to move ROM to trash: \(error.localizedDescription). Removing from library anyway.")
        }

        for refURL in referencedFiles {
            guard FileManager.default.fileExists(atPath: refURL.path) else { continue }
            do {
                var refResult: NSURL?
                try FileManager.default.trashItem(at: refURL, resultingItemURL: &refResult)
                if let trashRefURL = refResult as URL? {
                    referencedTrashPairs.append((refURL, trashRefURL))
                    LoggerService.info(category: "LibraryGridView", "Referenced file moved to trash: \(refURL.lastPathComponent)")
                }
            } catch {
                LoggerService.warning(category: "LibraryGridView", "Failed to trash referenced file \(refURL.lastPathComponent): \(error.localizedDescription)")
            }
        }

        removeROMFromLibrary(rom)

        let romJSON = (try? JSONEncoder().encode(rom)).flatMap { String(data: $0, encoding: .utf8) } ?? ""

        NotificationHistoryManager.shared.post(
            icon: "trash",
            title: loc.localized("pill.gameTrashed"),
            subtitle: rom.displayName,
            autoDismissDelay: 5,
            actionLabel: loc.localized("pill.undo"),
            actionType: "undoTrash",
            actionPayload: TrashActionPayload(
                romID: rom.id,
                originalPath: rom.path.path,
                romJSON: romJSON,
                referencedOriginalPaths: referencedTrashPairs.map(\.original.path)
            )
        )

        if let trashURL = trashURL {
            AppSettings.set("pendingTrashRestore_\(rom.id.uuidString)", value: trashURL.path)
        }
        for (index, pair) in referencedTrashPairs.enumerated() {
            AppSettings.set("pendingTrashRestore_\(rom.id.uuidString)_ref_\(index)", value: pair.trash.path)
        }
    }

    private func deleteROMInArchive(_ rom: ROM, innerPath: String) {
        let otherLibraryROMs = library.roms.filter {
            $0.path.path == rom.path.path && $0.id != rom.id
        }

        if otherLibraryROMs.isEmpty {
            // Cases 1 & 2: No other library games in this archive — trash the whole archive
            deleteRegularFile(rom)
        } else {
            // Case 3: Other library ROMs share this archive — only remove the inner file
            do {
                try ArchiveExtractor.removeItem(fromZipAt: rom.path, itemPath: innerPath)
                removeSingleROMFromLibrary(rom)
                ArchiveExtractor.shared.removeCacheFor(archiveURL: rom.path)
                LoggerService.info(category: "LibraryGridView", "Removed '\(innerPath)' from archive: \(rom.path.lastPathComponent)")
            } catch {
                LoggerService.error(category: "LibraryGridView", "Failed to remove file from archive: \(error.localizedDescription)")
                return
            }

            NotificationHistoryManager.shared.post(
                icon: "trash",
                title: loc.localized("pill.gameTrashed"),
                subtitle: rom.displayName,
                autoDismissDelay: 5
            )
        }
    }

    private func removeROMFromLibrary(_ rom: ROM) {
        library.roms.removeAll { $0.id == rom.id }
        LibraryMetadataStore.shared.deleteMetadata(for: rom)
        let repo = ROMRepository(context: SwiftDataContainer.shared.mainContext)
        repo.deleteROMsByPath([rom.path.path])
        library.updateCounts()

        if selectedROM?.id == rom.id {
            selectedROM = nil
        }
    }

    private func removeSingleROMFromLibrary(_ rom: ROM) {
        library.roms.removeAll { $0.id == rom.id }
        LibraryMetadataStore.shared.deleteMetadata(for: rom)
        let repo = ROMRepository(context: SwiftDataContainer.shared.mainContext)
        repo.deleteROMs(ids: [rom.id])
        library.updateCounts()

        if selectedROM?.id == rom.id {
            selectedROM = nil
        }
    }

    // MARK: - Search & Filters

    // MARK: - Collection Hero

    private var heroTitle: String {
        switch filter {
        case .all: return loc.localized("app.allGames")
        case .favorites: return loc.localized("app.favorites")
        case .recent: return loc.localized("app.recent")
        case .lastAdded: return loc.localized("app.lastAdded")
        case .hidden: return loc.localized("app.hiddenGames")
        case .mameNonGames: return loc.localized("app.hiddenMAMEFiles")
        case .retroAchievements: return loc.localized("library.retroAchievements")
        case .system(let system): return system.sidebarDisplayName
        case .category(let id):
            return categoryManager.categories.first(where: { $0.id == id })?.name
                ?? loc.localized("app.category")
        }
    }

    private var heroIcon: String {
        switch filter {
        case .all: return "square.grid.2x2.fill"
        case .favorites: return "heart.fill"
        case .recent, .lastAdded: return "clock.fill"
        case .hidden: return "eye.slash"
        case .mameNonGames: return "doc.badge.gearshape"
        case .retroAchievements: return "trophy.fill"
        case .system(let system): return system.iconName
        case .category(let id):
            return categoryManager.categories.first(where: { $0.id == id })?.iconName
                ?? "folder.fill"
        }
    }

    /// Live counts and the recent shelf for the hero band. One O(n) pass over
    /// the visible games; called from the view body, so it must stay
    /// allocation-light. The shelf keeps only the newest few played games
    /// (insertion into a 4-slot array), never sorting the whole collection.
    private var heroStats: (games: Int, systems: Int, withArt: Int, favorites: Int, recent: [ROM]) {
        let roms = viewModel.displayedROMs
        var systemIDs = Set<String>()
        var withArt = 0
        var favorites = 0
        var recent: [ROM] = []
        for rom in roms {
            if let systemID = rom.systemID { systemIDs.insert(systemID) }
            if rom.hasBoxArt { withArt += 1 }
            if rom.isFavorite { favorites += 1 }
            if let played = rom.lastPlayed {
                let slot = recent.firstIndex { ($0.lastPlayed ?? .distantPast) < played } ?? recent.endIndex
                recent.insert(rom, at: slot)
                if recent.count > 4 { recent.removeLast() }
            }
        }
        if recent.isEmpty {
            // Nothing played yet: lean on the first art in the collection so
            // the hero still shows the shelf is where games will land.
            recent = Array(roms.lazy.filter { $0.hasBoxArt }.prefix(4))
        }
        return (roms.count, systemIDs.count, withArt, favorites, recent)
    }

    /// Tag above the hero title. Systems lead with the manufacturer (a real
    /// descriptor), collections with what kind of collection they are.
    private var heroEyebrow: String {
        if let system = currentSystem {
            let maker = system.manufacturer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !maker.isEmpty, maker != "Unknown", maker != "Various" { return maker }
            return loc.localized("shell.eyebrow.system")
        }
        switch filter {
        case .all: return loc.localized("shell.eyebrow.library")
        case .favorites: return loc.localized("shell.eyebrow.collection")
        case .recent, .lastAdded: return loc.localized("shell.eyebrow.recent")
        case .category: return loc.localized("shell.eyebrow.category")
        case .retroAchievements: return loc.localized("shell.eyebrow.achievements")
        case .hidden, .mameNonGames: return loc.localized("shell.eyebrow.archive")
        case .system: return loc.localized("shell.eyebrow.system")
        }
    }

    private var libraryHeader: some View {
        VStack(spacing: 0) {
            if prefs.showLibraryHero {
                let stats = heroStats
                LibraryCollectionHero(
                    title: heroTitle,
                    system: currentSystem,
                    icon: heroIcon,
                    eyebrow: heroEyebrow,
                    games: stats.games,
                    systems: stats.systems,
                    withArt: stats.withArt,
                    favorites: stats.favorites,
                    recent: stats.recent,
                    onLaunch: { rom in Task { await launchGame(rom) } }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            filterDeck
        }
        .background {
            LinearGradient(
                colors: [
                    AppColors.brandAccent.opacity(colorScheme == .dark ? 0.06 : 0.05),
                    Color.clear
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(AppColors.divider(colorScheme))
                .frame(height: 1)
        }
        .animation(reduceMotion ? nil : AppMotion.stateChange, value: prefs.showLibraryHero)
    }

    // Rounded control deck that hosts the filter pills.
    private var filterDeck: some View {
        filterChips
            .padding(.vertical, 4)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                AppColors.cardBackground(colorScheme),
                                AppColors.cardBackground(colorScheme).opacity(0.82)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(AppColors.cardBorder(colorScheme), lineWidth: 1)
                    }
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.06),
                        radius: 10,
                        y: 3
                    )
            }
            .overlay(alignment: .top) {
                // Fine catch-light along the deck's top edge.
                LinearGradient(
                    colors: [.clear, .white.opacity(colorScheme == .dark ? 0.07 : 0.45), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(height: 1)
                .padding(.horizontal, 18)
                .padding(.top, 1)
            }
            .padding(.horizontal, 14)
            .padding(.top, 2)
            .padding(.bottom, 10)
            .offset(y: deckNudge ? 2 : 0)
            .animation(.spring(response: 0.26, dampingFraction: 0.6), value: deckNudge)
    }

    // Width-aware chip bar. Sort chips lead, then the user-configured filter
    // pills. When the bar is too narrow, the tail of the list is pushed into
    // the "Other" popover automatically — no horizontal scroll.
    private var filterChips: some View {
        GeometryReader { geo in
            filterChipsContent(barWidth: geo.size.width)
        }
        .frame(height: 38)
    }

    private func filterChipsContent(barWidth: CGFloat) -> some View {
        let prefs = filterPillPrefs
        // Candidate pill list in the user's configured order, skipping
        // disabled pills and sort pills that make no sense in a system view.
        let candidates: [FilterPill] = prefs.order.filter { pill in
            if let order = pill.sortOrder {
                if order == sortOrder { return true }
                if filter.isSystemView && order.isSystemSort { return false }
            }
            return !prefs.disabled.contains(pill)
        }
        // Active filters and pills selected from "Other" always stay in the
        // main row. Last Added is measured and rendered separately because it
        // normally lives only in the popover.
        let lastAddedPill = FilterPill.sort(.lastAdded)
        var requiredPills = candidates.filter { pill in
            switch pill {
            case .filter(let option):
                return activeFilters.contains(option.rawValue)
            case .sort(let order):
                return promotedSorts.contains(order)
            }
        }
        if promotedSorts.contains(.lastAdded) {
            requiredPills.append(lastAddedPill)
        }
        let visiblePills = computeVisiblePills(
            candidates: candidates,
            requiredPills: requiredPills,
            barWidth: barWidth
        )
        let visiblePillSet = Set(visiblePills)
        // "Other" only hosts pills that don't fit. Disabled pills are removed
        // from the bar entirely (user choice, editable via Edit…).
        let hiddenPills: [FilterPill] = candidates.filter { !visiblePillSet.contains($0) }

        // While the "Other" popover is open its rows are frozen. The popover
        // window re-centers (and can flip) when its content height changes, so
        // appending the pill that the main row pushed out would move the list
        // under the pointer and leave the hover highlight on a neighbour. The
        // pushed-out pill joins this list on the next open, in its configured
        // place; meanwhile the row the user clicked stays put and can be
        // toggled without moving the mouse.
        let isOtherFrozen = otherFrozenPills != nil
        let popoverPills: [FilterPill] = otherFrozenPills ?? hiddenPills
        let popoverExcludedSorts: Set<LibrarySortOrder> = isOtherFrozen
            ? otherFrozenExcludedSorts
            : (promotedSorts.contains(.lastAdded) ? [.lastAdded] : [])

        let otherActiveFilterCount = hiddenPills.reduce(0) { acc, pill in
            guard case .filter(let opt) = pill else { return acc }
            return acc + (activeFilters.contains(opt.rawValue) ? 1 : 0)
        }
        let otherActiveSortCount = hiddenPills.reduce(0) { acc, pill in
            guard case .sort(let ord) = pill else { return acc }
            return acc + (sortOrder == ord ? 1 : 0)
        }
        let otherSortActive = sortOrder == .lastAdded
            && !visiblePillSet.contains(lastAddedPill)
        let otherBadgeCount = otherActiveFilterCount + otherActiveSortCount
            + (otherSortActive ? 1 : 0)
        // Keep the chip itself stable while its popover is open: a changing
        // badge would move the popover anchor under the pointer.
        let shownOtherBadgeCount = isOtherFrozen ? otherFrozenBadgeCount : otherBadgeCount

        let commitSort: (LibrarySortOrder, Bool) -> Void = { order, asc in
            if order == .name || !promotedSorts.contains(order) {
                promotedSorts.removeAll()
            }
            applySort(order: order, ascending: asc)
        }
        let commitPromotedSort: (LibrarySortOrder, Bool) -> Void = { order, asc in
            promotedSorts.removeAll()
            if order != .name {
                promotedSorts.insert(order)
            }
            commitSort(order, asc)
        }

        // Hidden measurement row: laid out at ideal size inside a background
        // so it can never affect the bar's (or window's) width. Every pill in
        // the configured order is measured, even if currently hidden.
        let measurementRow = HStack(spacing: 6) {
            ForEach(prefs.order) { pill in
                pillView(pill, commitSort: commitSort)
                    .background(widthReporter(id: pill.rawValue))
            }
            SortRow(
                order: .lastAdded,
                currentOrder: $sortOrder,
                ascending: $sortAscending,
                style: .chips,
                keyboardShortcut: nil,
                onCommit: commitSort
            )
            .background(widthReporter(id: lastAddedPill.rawValue))
            // Fixed (always-visible) elements measured as a group. Measure
            // "Other" with a representative badge so its width is stable and
            // never feeds back into the visible-count calc.
            otherChip(badgeCount: 99)
                .background(widthReporter(id: "other"))
            genreChip
                .background(widthReporter(id: "genre"))
            if shouldShowClearFilterButton {
                Button {
                    clearFilterChips()
                } label: {
                    clearButtonLabel
                }
                .background(widthReporter(id: "clear"))
            }
        }
        .fixedSize()
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)

        return HStack(spacing: 6) {
            ForEach(visiblePills) { pill in
                pillView(pill, commitSort: commitSort)
                    .contextMenu { editPillsMenu.menuIconsAlwaysVisible() }
            }

            // Other button.
            otherChip(badgeCount: shownOtherBadgeCount)
            .popover(isPresented: $showOtherFilters) {
                OtherFiltersPopover(
                    pills: popoverPills,
                    activeFilters: $activeFilters,
                    onToggle: { option in
                        toggleFilter(option)
                    },
                    sortOrder: $sortOrder,
                    sortAscending: $sortAscending,
                    excludedSortOrders: popoverExcludedSorts,
                    onCommit: commitPromotedSort
                )
                .gamepadDismissable { showOtherFilters = false }
            }
            .contextMenu { editPillsMenu.menuIconsAlwaysVisible() }

            // Genre filter chip.
            genreChip
            .popover(isPresented: $showGenrePicker) {
                GenrePickerView(
                    selectedGenres: $selectedGenres,
                    allGenres: GenreManager.shared.getAllDisplayGenres(from: library.roms),
                    roms: filterScopedROMs,
                    genreGrouping: GenreManager.shared.genreGrouping,
                    onChange: {
                        viewModel.updateFilters(
                            filter: effectiveFilter,
                            searchText: searchText,
                            activeFilters: activeFilters,
                            sortOrder: sortOrder,
                            sortAscending: sortAscending,
                            selectedGenres: selectedGenres
                        )
                    },
                    onClose: { showGenrePicker = false }
                )
                .gamepadDismissable { showGenrePicker = false }
            }

            if shouldShowClearFilterButton {
                Button {
                    clearFilterChips()
                } label: {
                    clearButtonLabel
                }
                .buttonStyle(.plain)
                .onHover { clearChipHovered = $0 }
                .animation(.interpolatingSpring(stiffness: 320, damping: 20), value: clearChipHovered)
                .padding(.leading, 2)
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(alignment: .leading) { measurementRow }
        .onPreferenceChange(PillWidthKey.self) { pillWidths = $0 }
        .onChange(of: showOtherFilters) { _, isOpen in
            if isOpen {
                otherFrozenPills = hiddenPills
                otherFrozenExcludedSorts = promotedSorts.contains(.lastAdded) ? [.lastAdded] : []
                otherFrozenBadgeCount = otherBadgeCount
            } else {
                otherFrozenPills = nil
                otherFrozenExcludedSorts = []
                otherFrozenBadgeCount = 0
            }
        }
        .sheet(isPresented: $showPillEditor) {
            FilterPillSettingsSheet()
        }
    }

    // MARK: - Filter chips helpers

    private func computeVisiblePills(
        candidates: [FilterPill],
        requiredPills: [FilterPill],
        barWidth: CGFloat
    ) -> [FilterPill] {
        guard barWidth > 0, !pillWidths.isEmpty else { return [] }
        let otherW = pillWidths["other"] ?? 0
        let genreW = pillWidths["genre"] ?? 0
        let clearShown = shouldShowClearFilterButton
        let clearW = clearShown ? (pillWidths["clear"] ?? 0) : 0
        let spacing: CGFloat = 6
        // Gaps inside the always-visible group + the gap joining it to the
        // candidate group.
        var fixedGaps: CGFloat = 0
        if clearShown { fixedGaps += spacing } // genre -> clear
        fixedGaps += spacing // other -> genre
        let fixedCost = otherW + genreW + clearW + fixedGaps
        let horizontalPadding: CGFloat = 32
        let joinGap: CGFloat = (candidates.isEmpty && requiredPills.isEmpty) ? 0 : spacing
        let available = barWidth - fixedCost - horizontalPadding - joinGap

        // Required pills stay in the main row. Reserve their width before
        // optional pills so an item selected from "Other" can move an optional
        // pill back into the popover instead of hiding the selected item.
        let requiredWidth = requiredPills.reduce(CGFloat.zero) { total, pill in
            total + (pillWidths[pill.rawValue] ?? 0)
        }
        let requiredGaps = requiredPills.count > 1 ? CGFloat(requiredPills.count - 1) * spacing : 0
        let optionalBudget = max(0, available - requiredWidth - requiredGaps)

        var selectedOptionalPills = Set<FilterPill>()
        var optionalCost: CGFloat = 0
        for pill in candidates where !requiredPills.contains(pill) {
            let width = pillWidths[pill.rawValue] ?? 0
            // The first optional pill has no leading gap when there are no
            // required pills. Every other optional pill adds one gap.
            let gap = selectedOptionalPills.isEmpty && requiredPills.isEmpty ? 0 : spacing
            let cost = width + gap
            if optionalCost + cost <= optionalBudget {
                selectedOptionalPills.insert(pill)
                optionalCost += cost
            } else {
                break
            }
        }

        var visiblePills = candidates.filter {
            requiredPills.contains($0) || selectedOptionalPills.contains($0)
        }
        visiblePills.append(contentsOf: requiredPills.filter { !candidates.contains($0) })
        return visiblePills
    }

    @ViewBuilder
    private func pillView(_ pill: FilterPill, commitSort: @escaping (LibrarySortOrder, Bool) -> Void) -> some View {
        switch pill {
        case .sort(let order):
            SortRow(
                order: order,
                currentOrder: $sortOrder,
                ascending: $sortAscending,
                style: .chips,
                keyboardShortcut: nil,
                onCommit: commitSort
            )
        case .filter(let option):
            FilterChipView(
                option: option,
                isActive: activeFilters.contains(option.rawValue),
                action: { toggleFilter(option) }
            )
        }
    }

    @ViewBuilder
    private var editPillsMenu: some View {
        Button {
            showPillEditor = true
        } label: {
            Label(loc.localized("library.editPills"), systemImage: "pencil")
        }
    }

    private func widthReporter(id: String) -> some View {
        GeometryReader { geo in
            Color.clear
                .preference(key: PillWidthKey.self, value: [id: geo.size.width])
        }
    }

    // Label builders shared between the measurement row and the visible row.
    // Both go through `LibraryChip`, so a chip measures the same as it draws.
    private func otherChip(badgeCount: Int) -> LibraryChip {
        LibraryChip(
            icon: badgeCount > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
            title: loc.localized("library.otherFilters"),
            count: badgeCount,
            isActive: badgeCount > 0,
            action: { showOtherFilters.toggle() }
        )
    }

    private var genreChip: LibraryChip {
        let singleGenre = selectedGenres.count == 1 ? selectedGenres.first : nil
        return LibraryChip(
            icon: selectedGenres.isEmpty ? "tag" : "tag.fill",
            title: singleGenre ?? loc.localized("library.genre"),
            count: selectedGenres.count,
            isActive: !selectedGenres.isEmpty,
            action: { showGenrePicker.toggle() }
        )
    }

    private var shouldShowClearFilterButton: Bool {
        !activeFilters.isEmpty || !selectedGenres.isEmpty || promotedSorts.contains(sortOrder)
    }

    private func clearFilterChips() {
        let shouldResetSort = promotedSorts.contains(sortOrder)

        activeFilters.removeAll()
        selectedGenres.removeAll()
        promotedSorts.removeAll()

        if shouldResetSort {
            sortOrder = .name
            sortAscending = false
            applySort(order: .name, ascending: false)
        }

        viewModel.updateFilters(
            filter: effectiveFilter,
            searchText: searchText,
            activeFilters: activeFilters,
            sortOrder: sortOrder,
            sortAscending: sortAscending,
            selectedGenres: selectedGenres
        )
    }

    private func applySort(order: LibrarySortOrder, ascending: Bool) {
        if case .category(let id) = filter {
            saveCategoryConfig(for: id)
        } else {
            AppSettings.setString(LibrarySortOrder.orderKey, value: order.rawValue)
            AppSettings.setBool(LibrarySortOrder.ascendingKey, value: ascending)
        }
        NotificationCenter.default.post(name: .sortChanged, object: nil)
    }

    private var clearButtonLabel: some View {
        HStack(spacing: 3) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .medium))
            Text(loc.localized("library.clearFilters"))
                .font(.system(size: 10, weight: .medium))
        }
        .foregroundColor(AppColors.textOnAccent(colorScheme))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minHeight: 30)
        .background(AppColors.brandAccent)
        .clipShape(Capsule())
        .shadow(color: AppColors.brandAccent.opacity(clearChipHovered ? 0.35 : 0), radius: clearChipHovered ? 5 : 0, y: 1)
        .scaleEffect(clearChipHovered ? 1.05 : 1.0)
    }

    private var filterStatusStrip: some View {
        HStack(spacing: 6) {
            if selectedGenres.isEmpty {
                Image(systemName: "line.3.horizontal.decrease.circle.fill")
                    .font(.caption)
            } else {
                Button(action: clearGenreFilter) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(genreClearHovered ? AppColors.brandAccent : AppColors.textSecondaryNeutral(colorScheme))
                }
                .buttonStyle(.plain)
                .onHover { genreClearHovered = $0 }
                .animation(reduceMotion ? nil : AppMotion.feedback, value: genreClearHovered)
                .help(loc.localized("library.clearGenreFilter"))
                .accessibilityLabel(loc.localized("library.clearGenreFilter"))
            }
            Text(loc.localized("library.filtering"))
                .font(.caption)
                .layoutPriority(1)
            Text(activeFilterDisplayText)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 6)

            if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                SaveSearchButton(query: searchText, style: .chip) {
                    saveSearchAsCategory()
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            Text("\(viewModel.displayedROMs.count) game\(viewModel.displayedROMs.count == 1 ? "" : "s")")
                .font(.caption)
                .fixedSize()
        }
        .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
        .padding(.horizontal, 16)
        .padding(.vertical, 5)
        .background(AppColors.cardBackgroundSubtle(colorScheme))
        .transition(.move(edge: .top).combined(with: .opacity))
        .animation(AppMotion.stateChange, value: searchText.isEmpty)
    }

    private func handleNavigateToFilter(_ notification: Notification) {
        guard let filterID = notification.object as? String,
              let newFilter = restoreFilter(from: filterID) else { return }
        filter = newFilter
    }

    private func saveSearchAsCategory() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }

        let enabledSystemIDs: [String]
        let enabledDisplayCount: Int
        if case .system(let system) = filter {
            enabledSystemIDs = SystemDatabase.allInternalIDs(forDisplayID: system.id)
            enabledDisplayCount = 1
        } else {
            enabledSystemIDs = activeDisplaySystems.flatMap {
                SystemDatabase.allInternalIDs(forDisplayID: $0.id)
            }
            enabledDisplayCount = activeDisplaySystems.count
        }
        let allActiveIDs = activeDisplaySystems.flatMap {
            SystemDatabase.allInternalIDs(forDisplayID: $0.id)
        }
        let disabledSystemIDs = allActiveIDs.filter { !enabledSystemIDs.contains($0) }

        let category = categoryManager.addSmartCategory(
            name: GameCategory.autoName(fromQuery: query),
            query: query,
            disabledSystemIDs: disabledSystemIDs,
            enabledSystemIDs: enabledSystemIDs,
            followsNewSystems: enabledDisplayCount > 1,
            activeFilters: activeFilters.sorted(),
            genres: selectedGenres.sorted(),
            colorHex: AppColors.brandAccent.hex ?? "FFCC00"
        )

        activeFilters.removeAll()
        selectedGenres.removeAll()
        searchText = ""
        filter = .category(category.id)
    }
    
    private func clearGenreFilter() {
        guard !selectedGenres.isEmpty else { return }
        selectedGenres.removeAll()
        viewModel.updateFilters(
            filter: effectiveFilter,
            searchText: searchText,
            activeFilters: activeFilters,
            sortOrder: sortOrder,
            sortAscending: sortAscending,
            selectedGenres: selectedGenres
        )
    }

    private func toggleFilter(_ option: GameFilterOption) {
        if activeFilters.contains(option.rawValue) {
            activeFilters.remove(option.rawValue)
        } else {
            activeFilters.insert(option.rawValue)
        }

        viewModel.updateFilters(
            filter: filter,
            searchText: searchText,
            activeFilters: activeFilters,
            sortOrder: sortOrder,
            sortAscending: sortAscending,
            selectedGenres: selectedGenres
        )
    }


@MainActor
    private func launchGame(_ rom: ROM) async {
        guard let sysID = rom.systemID,
              let system = SystemDatabase.system(forID: sysID) else { return }

        // Use centralized helper to resolve core ID (eliminates code duplication)
        let cid = coreManager.resolveCoreID(for: rom, system: system)

        if !coreManager.isInstalled(coreID: cid) {
            coreManager.requestCoreDownload(for: cid, systemID: sysID, romID: rom.id, slotToLoad: nil)
            return
        }

        await gameLauncher.launchGame(
            rom: library.roms.first { $0.id == rom.id } ?? rom,
            coreID: cid,
            library: library
        )
    }

    private func saveCategoryConfig(for id: String) {
        let cfg = CategoryViewConfig(
            sortOrder: sortOrder.rawValue,
            sortAscending: sortAscending,
            viewMode: viewMode.rawValue,
            zoom: continuousZoom,
            activeFilters: Array(activeFilters),
            selectedGenres: Array(selectedGenres)
        )
        CategoryViewConfigStore.save(cfg, for: id)
    }

    private func loadCategoryConfig(for id: String) -> CategoryViewConfig? {
        CategoryViewConfigStore.load(for: id)
    }

    private func applyGlobalConfig() {
        let sort = LibrarySortOrder.load()
        sortOrder = sort.order
        sortAscending = sort.ascending
        if let savedMode = AppSettings.getString("gridViewMode"),
           let parsed = ViewMode(rawValue: savedMode),
           parsed != .tv {
            viewMode = parsed
        }
        continuousZoom = AppSettings.getDouble("gridZoomLevel", defaultValue: 0.5)
    }

    private func applyCategoryConfig(for id: String) {
        isLoadingConfig = true
        if let cfg = loadCategoryConfig(for: id) {
            sortOrder = LibrarySortOrder(rawValue: cfg.sortOrder) ?? sortOrder
            sortAscending = cfg.sortAscending
            if let vm = ViewMode(rawValue: cfg.viewMode), vm != .tv { viewMode = vm }
            continuousZoom = cfg.zoom
            activeFilters = Set(cfg.activeFilters)
            selectedGenres = Set(cfg.selectedGenres)
        } else {
            applyGlobalConfig()
        }
        isLoadingConfig = false
    }

    private func handleFilterChange(_ filter: LibraryFilter) {
        // Only run for specific categories or systems so we don't scan 4000 items at once
        if case .system = filter {
            let missingArt = viewModel.displayedROMs.filter { !$0.hasBoxArt }
            guard !missingArt.isEmpty else { return }

            // Capture the filter id we *just* switched to. If the user switches again
            // before the background lookup completes, we'll discard the result — both
            // because those ROMs are no longer visible AND because the write-back to
            // library.roms would otherwise re-publish on $roms and re-trigger a
            // filter storm during navigation.
            let targetFilterID = viewModel.currentFilterID
            let service = BoxArtService.shared
            Task.detached(priority: .background) {
                let resolved = service.resolveLocalBoxArtBatch(for: missingArt)
                guard !resolved.isEmpty else { return }

                // Hop back to MainActor briefly just to read currentFilterID; if the
                // user has already moved on, drop the work without touching anything.
                let stillRelevant = await MainActor.run { viewModel.currentFilterID == targetFilterID }
                guard stillRelevant else { return }

                // We deliberately avoid `library.saveROMsToDatabase` here: this runs
                // mid-navigation and forces a full FetchDescriptor over the entire
                // library plus per-ROM XML writes on MainActor. The next time we land
                // on this system, the in-memory `roms` are already correct (because
                // we still update them in-memory below); persistence coalesces on
                // the next regular save path (e.g. ROMLibrary finalizers, scanners,
                // or settings persistence).
                await MainActor.run {
                    for rom in resolved {
                        library.updateROM(rom, persist: false, silent: true)
                    }
                }
            }
        }
    }

    // MARK: - RetroAchievements Match Progress

/// The progress bar of the RetroAchievements library match.
///
/// The view observes the progress object by itself. The library grid must not
/// read the progress values. A change of the progress redraws the whole
/// library window. That took 25 seconds for one library match.
private struct RAMatchProgressView: View {
    @ObservedObject private var progress = RAMatchProgress.shared
    @ObservedObject private var loc = LocalizationManager.shared

    var body: some View {
        if progress.isMatchingAll {
            HStack(spacing: 12) {
                BouncingProgressBar()
                    .frame(width: 240)
                if progress.isImportingRACache {
                    let format = loc.localized("retroAchievements.importingCacheProgress")
                    Text(format
                        .replacingOccurrences(of: "{0}", with: "\(progress.importRACacheStep)")
                        .replacingOccurrences(of: "{1}", with: "\(progress.importRACacheTotal)"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    let format = loc.localized("retroAchievements.matchedOfTotal")
                    Text(format
                        .replacingOccurrences(of: "{0}", with: "\(progress.matchedAllCount)")
                        .replacingOccurrences(of: "{1}", with: "\(progress.matchedAllTotal)"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
        }
    }
}

// MARK: - Empty State Illustration

private struct EmptyStateIllustration: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            // TV/monitor body
            RoundedRectangle(cornerRadius: 12)
                .fill(
                    colorScheme == .dark
                        ? Color.black.opacity(0.4)
                        : AppColors.brandAccent.opacity(0.06)
                )
                .frame(width: 80, height: 64)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(AppColors.brandAccent.opacity(0.3), lineWidth: 1.5)
                )

            // Warm glow behind
            RoundedRectangle(cornerRadius: 12)
                .fill(AppColors.brandAccent.opacity(0.06))
                .frame(width: 80, height: 64)
                .blur(radius: 8)

            // Screen area
            RoundedRectangle(cornerRadius: 6)
                .fill(
                    colorScheme == .dark
                        ? Color.black.opacity(0.6)
                        : Color.white.opacity(0.5)
                )
                .frame(width: 60, height: 44)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent.opacity(0.15), lineWidth: 1)
                )

            // Game controller icon
            Image(systemName: "gamecontroller")
                .font(.system(size: 20))
                .foregroundStyle(AppGradients.accent)

            // Scanline overlay
            AppRetroEffects.scanlineOverlay(opacity: 0.04)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .frame(width: 60, height: 44)
        }
        .frame(width: 80, height: 64)
    }
}

// MARK: - Box Art Marquee Carousel

private struct BoxArtMarquee: View {
    let urls: [URL]
    @Binding var offset: CGFloat
    @State private var slots: [(url: URL?, vi: Int)] = (0..<6).map { (url: nil, vi: $0) }
    @State private var images: [URL: NSImage] = [:]
    @State private var timer: Timer?
    @State private var appeared = false

    private let itemWidth: CGFloat = 150
    private let spacing: CGFloat = 14
    private let stride: CGFloat = 164
    private let speed: CGFloat = 1.4
    private let slotCount = 6
    private let visibleSlots = 3

    private let leftKillX: CGFloat = -320

    private var viewportWidth: CGFloat { CGFloat(visibleSlots - 1) * stride + itemWidth }

    var body: some View {
        ZStack(alignment: .leading) {
            ForEach(0..<slotCount, id: \.self) { i in
                slotView(at: i)
            }
        }
        .frame(width: viewportWidth, height: 180)
        .clipped()
        .onAppear {
            if slots[0].url == nil { seedSlots() }
            loadVisibleImages()
            if !appeared {
                appeared = true
                timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { _ in
                    DispatchQueue.main.async { tick() }
                }
            }
        }
        .onDisappear {
            timer?.invalidate()
            timer = nil
            appeared = false
            slots = (0..<6).map { (url: nil, vi: $0) }
        }
    }

    @ViewBuilder
    private func slotView(at i: Int) -> some View {
        if i < slots.count {
            let xPos = CGFloat(slots[i].vi) * stride - offset
            if let url = slots[i].url, let nsImage = images[url] {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: itemWidth, height: 180)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .shadow(color: .black.opacity(0.3), radius: 6, y: 3)
                    .offset(x: xPos)
            } else {
                Color.clear
                    .frame(width: itemWidth, height: 180)
                    .offset(x: xPos)
            }
        }
    }

    private func loadVisibleImages() {
        for slot in slots {
            guard let url = slot.url, images[url] == nil else { continue }
            Task {
                if let img = await ImageCache.shared.thumbnail(for: url, preferredSize: .tiny) {
                    images[url] = img
                }
            }
        }
    }

    private func seedSlots() {
        slots = []
        var seen = Set<Int>()
        for i in 0..<slotCount {
            let url: URL? = urls.isEmpty ? nil : {
                guard urls.count > seen.count else { return nil }
                var idx: Int
                repeat { idx = Int.random(in: 0..<urls.count) } while seen.contains(idx)
                seen.insert(idx)
                return urls[idx]
            }()
            slots.append((url: url, vi: i))
        }
        loadVisibleImages()
    }

    private func tick() {
        offset += speed
        for i in 0..<slotCount {
            let xPos = CGFloat(slots[i].vi) * stride - offset
            if xPos < leftKillX {
                let maxVI = slots.map(\.vi).max() ?? 0
                slots[i].vi = maxVI + 1
                slots[i].url = pickRandom()
                if let url = slots[i].url, images[url] == nil {
                    Task {
                        if let img = await ImageCache.shared.thumbnail(for: url, preferredSize: .tiny) {
                            images[url] = img
                        }
                    }
                }
            }
        }
    }

    private func pickRandom() -> URL? {
        guard !urls.isEmpty else { return nil }
        return urls[Int.random(in: 0..<urls.count)]
    }
}

// MARK: - Scanning Scan Line

private struct ScanningScanLine: View {
    @State private var scanOffset: CGFloat = -0.3

    var body: some View {
        GeometryReader { geo in
            RoundedRectangle(cornerRadius: 1)
                .fill(AppGradients.warmAccent.opacity(0.5))
                .frame(width: geo.size.width * 0.5, height: 2)
                .offset(x: geo.size.width * scanOffset)
                .shadow(color: AppColors.brandAccent.opacity(0.4), radius: 4)
                .onAppear {
                    withAnimation(
                        Animation.easeInOut(duration: 2).repeatForever(autoreverses: true)
                    ) {
    scanOffset = 0.3
                }
            }
        }
    }
}

// MARK: - Delete Confirmation View

private struct DeleteConfirmationView: View {
    let rom: ROM
    @Binding var confirmDeleteTap: Bool
    let onDelete: () -> Void
    let onHide: () -> Void
    let onCancel: () -> Void

    @ObservedObject private var loc = LocalizationManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var boxArtImage: NSImage?
    @State private var deleteShakeTick = 0

    init(rom: ROM, confirmDeleteTap: Binding<Bool>, onDelete: @escaping () -> Void, onHide: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.rom = rom
        self._confirmDeleteTap = confirmDeleteTap
        self.onDelete = onDelete
        self.onHide = onHide
        self.onCancel = onCancel
        // Pre-paint from the memory cache only. This path must not decode the
        // original box art on the main thread. A cache miss returns nil and the
        // async load below fills the image.
        let initialImage: NSImage? = rom.hasBoxArt
            ? ImageCache.shared.thumbnailSync(for: rom.boxArtLocalPath, preferredSize: .medium)
            : nil
        _boxArtImage = State(initialValue: initialImage)
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if let img = boxArtImage {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(height: 180)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(placeholderGradient)
                        .frame(height: 120)
                        .overlay(
                            Image(systemName: systemIcon)
                                .font(.system(size: 36))
                                .foregroundColor(.white.opacity(0.7))
                        )
                }
            }
            .padding(.horizontal, 40)
            .padding(.top, 24)
            .padding(.bottom, 16)

            Text(rom.displayName)
                .font(.title3.weight(.semibold))
                .foregroundColor(AppColors.textPrimary(colorScheme))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            if let sysID = rom.systemID, sysID != "unknown" {
                Text(sysID.uppercased())
                    .font(.caption.weight(.medium))
                    .foregroundColor(AppColors.textMuted(colorScheme))
                    .padding(.top, 2)
            }

            Text(explanation)
                .font(.subheadline)
                .foregroundColor(AppColors.textSecondary(colorScheme))
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .padding(.horizontal, 32)
                .padding(.top, 12)

            Spacer(minLength: 16)

            VStack(spacing: 8) {
                Button(role: .destructive) {
                    if confirmDeleteTap {
                        onDelete()
                    } else {
                        confirmDeleteTap = true
                        deleteShakeTick += 1
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: confirmDeleteTap ? "exclamationmark.triangle.fill" : "trash")
                            .contentTransition(.symbolEffect(.replace))
                        Text(confirmDeleteTap ? loc.localized("settings.confirmDelete") : loc.localized("contextMenu.deleteGame"))
                    }
                        .font(.body.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(confirmDeleteTap ? .red : AppColors.brandAccent)
                .controlSize(.large)
                .scaleEffect(confirmDeleteTap ? 1.04 : 1.0)
                .animation(.spring(response: 0.28, dampingFraction: 0.45), value: confirmDeleteTap)
                .keyframeAnimator(initialValue: CGFloat(0), trigger: deleteShakeTick) { content, value in
                    content.offset(x: value)
                } keyframes: { _ in
                    KeyframeTrack {
                        CubicKeyframe(-10, duration: 0.06)
                        CubicKeyframe(8, duration: 0.08)
                        CubicKeyframe(-5, duration: 0.08)
                        CubicKeyframe(3, duration: 0.07)
                        CubicKeyframe(0, duration: 0.07)
                    }
                }

                Button {
                    onHide()
                } label: {
                    Text(loc.localized("library.hideFromLibrary"))
                        .font(.body.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                Button(role: .cancel) {
                    onCancel()
                } label: {
                    Text(loc.localized("library.cancel"))
                        .font(.body.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 24)
        }
        .frame(width: 320)
        .background(AppColors.windowBackground(colorScheme, tinted: false))
        .onAppear {
            // Sync fast path in init already painted on a cache hit.
            guard boxArtImage == nil else { return }
            var artPath = rom.boxArtLocalPath
            if !FileManager.default.fileExists(atPath: artPath.path) {
                if let resolved = BoxArtService.shared.resolveLocalBoxArt(for: rom) {
                    artPath = resolved
                }
            }
            if FileManager.default.fileExists(atPath: artPath.path) {
                // Off-main decode via ImageCache (uses the .medium thumbnail if
                // already generated, otherwise downsamples on a detached task).
                Task { @MainActor in
                    boxArtImage = await ImageCache.shared.thumbnail(for: artPath, preferredSize: .medium)
                }
            }
        }
        .onDisappear {
            confirmDeleteTap = false
        }
    }

    private var explanation: String {
        if rom.innerROMPath != nil {
            return loc.localized("settings.deleteExplanationArchive")
        }
        return loc.localized("settings.deleteExplanationFile")
    }

    private var systemIcon: String {
        SystemDatabase.system(forID: rom.systemID ?? "")?.iconName ?? "gamecontroller"
    }

    private var placeholderGradient: LinearGradient {
        let hash = abs((rom.systemID ?? "x").hashValue)
        let palettes: [(Color, Color)] = [
            (Color(hue: 0.08, saturation: 0.55, brightness: 0.75), Color(hue: 0.06, saturation: 0.40, brightness: 0.55)),
            (Color(hue: 0.04, saturation: 0.50, brightness: 0.70), Color(hue: 0.03, saturation: 0.35, brightness: 0.50)),
            (Color(hue: 0.12, saturation: 0.50, brightness: 0.80), Color(hue: 0.10, saturation: 0.35, brightness: 0.60)),
        ]
        let colors = palettes[hash % palettes.count]
        return LinearGradient(colors: [colors.0, colors.1], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
}

private struct GamepadNavReceiver: ViewModifier {
    var onLaunch: () -> Void
    var onFocusSearch: () -> Void
    var onNavigateUp: () -> Void
    var onNavigateDown: () -> Void
    var onNavigateLeft: () -> Void
    var onNavigateRight: () -> Void
    var onToggleViewMode: () -> Void
    var onCycleSortOrder: () -> Void
    var onShowContextMenu: (() -> Void)?
    var onShowNotifications: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .gamepadLaunchGame)) { _ in onLaunch() }
            .onReceive(NotificationCenter.default.publisher(for: .gamepadFocusSearch)) { _ in onFocusSearch() }
            .onReceive(NotificationCenter.default.publisher(for: .gamepadNavigateUp)) { _ in onNavigateUp() }
            .onReceive(NotificationCenter.default.publisher(for: .gamepadNavigateDown)) { _ in onNavigateDown() }
            .onReceive(NotificationCenter.default.publisher(for: .gamepadNavigateLeft)) { _ in onNavigateLeft() }
            .onReceive(NotificationCenter.default.publisher(for: .gamepadNavigateRight)) { _ in onNavigateRight() }
            .onReceive(NotificationCenter.default.publisher(for: .gamepadToggleViewMode)) { _ in onToggleViewMode() }
              .onReceive(NotificationCenter.default.publisher(for: .gamepadCycleSortOrder)) { _ in onCycleSortOrder() }
              .onReceive(NotificationCenter.default.publisher(for: .gamepadShowContextMenu)) { _ in onShowContextMenu?() }
              .onReceive(NotificationCenter.default.publisher(for: .gamepadShowNotifications)) { _ in onShowNotifications?() }
      }
}

// MARK: - Filter chip bar preference keys

private struct PillWidthKey: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { _, new in new }
    }
}
