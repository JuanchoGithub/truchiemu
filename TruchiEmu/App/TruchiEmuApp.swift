import SwiftUI
import AppKit
import UserNotifications
import HaishinKit
import RTMPHaishinKit

// MARK: - Notification Names for Menu Commands

extension Notification.Name {
    static let addROMFolder = Notification.Name("addROMFolder")
    static let newGamepadConnected = Notification.Name("newGamepadConnected")
    static let viewModeChanged = Notification.Name("viewModeChanged")
    static let boxArtVisibilityChanged = Notification.Name("boxArtVisibilityChanged")
    static let boxArtStyleChanged = Notification.Name("boxArtStyleChanged")
    static let navigateToFilter = Notification.Name("navigateToFilter")
    static let sortChanged = Notification.Name("sortChanged")
    static let filterToggled = Notification.Name("filterToggled")
    static let libraryFilterChanged = Notification.Name("libraryFilterChanged")
    static let saveSearchAsCategoryRequested = Notification.Name("saveSearchAsCategoryRequested")
    static let languageChanged = Notification.Name("languageChanged")
    static let zoomChanged = Notification.Name("zoomChanged")
    static let openAppSettings = Notification.Name("openAppSettings")
    static let openSettingsWindow = Notification.Name("openSettingsWindow")
    static let closeAppSettings = Notification.Name("closeAppSettings")
    static let gameLoaded = Notification.Name("gameLoaded")
    static let screenshotTaken = Notification.Name("screenshotTaken")
    static let checkForUpdatesFromMenu = Notification.Name("checkForUpdatesFromMenu")
    static let showWhatsNewFromMenu = Notification.Name("showWhatsNewFromMenu")
static let showChangelogFromMenu = Notification.Name("showChangelogFromMenu")
	static let openHelpWindow = Notification.Name("openHelpWindow")
	static let openGameAchievements = Notification.Name("openGameAchievements")
	static let navigateToAchievements = Notification.Name("navigateToAchievements")
    static let resetMoveListOverlayPosition = Notification.Name("resetMoveListOverlayPosition")
	static let hiddenGamesCategoryChanged = Notification.Name("hiddenGamesCategoryChanged")
    static let libraryROMsRemoved = Notification.Name("libraryROMsRemoved")
    static let libraryDisplayedROMsDidChange = Notification.Name("libraryDisplayedROMsDidChange")
    static let clipSaved = Notification.Name("clipSaved")
    static let recordingSaved = Notification.Name("recordingSaved")
    static let recordingFailed = Notification.Name("recordingFailed")
    static let firstSaveCelebrated = Notification.Name("firstSaveCelebrated")
    static let exitAppUpdateMode = Notification.Name("exitAppUpdateMode")
  }

@main
struct TruchiEmuApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @ObservedObject private var loc = LocalizationManager.shared

    // SwiftData container manages all persistence.
    // The container handles one-time migration on first launch.
    private let libraryInstance: ROMLibrary
    init() {
        let lib = ROMLibrary()
        lib.initializeIfNeeded()
        _library = StateObject(wrappedValue: lib)
        libraryInstance = lib
        _ = SwiftDataContainer.shared
        _ = LoggerService.shared
        _ = ThemeManager.shared
        _ = SaveDirectoryManager.shared
        _ = NewGamepadPresenter.shared
        NewGamepadPresenter.shared.start()
        // File work must not block the first frame. Runs on the next runloop
        // turn, after the window is already on screen.
        DispatchQueue.main.async {
            CoreOverrideService.shared.syncBundledOverridesToAppSupport()
            BoxArtThumbnailService.shared.migrateOldThumbnailCache()
            _ = GamingIconService.shared // unpacks bundled game icons once, off the first frame
        }
        
        // Optional slang preset audit, env-gated: run with
        //   TRUCHI_SLANG_AUDIT=1 /Applications/TruchiEmu.app/Contents/MacOS/TruchiEmu
        // Writes a per-preset PNG + report.md under
        // ~/Library/Application Support/TruchiEmu/SlangAudit/.
        // Dead code path when the env var is unset.
        SlangAuditRunner.runIfNeeded()

        // Optional library filter-switch perf audit, env-gated: run with
        //   TRUCHI_LIST_PERF_AUDIT=1 TRUCHI_LIST_PERF_MODE=list \
        //     /path/to/TruchiEmu.app/Contents/MacOS/TruchiEmu
        // Prints per-switch latency and writes report.md under
        // ~/Library/Application Support/TruchiEmu/ListPerfAudit/.
        // Dead code path when the env var is unset.
        ListPerfAuditRunner.runIfNeeded(library: lib)

        // Optional library scroll perf audit, env-gated: run with
        //   TRUCHI_SCROLL_PERF_AUDIT=1 TRUCHI_SCROLL_PERF_MODE=grid|holo \
        //     TRUCHI_SCROLL_PERF_DISPLAY=fillBlurred|cropSquare \
        //     /path/to/TruchiEmu.app/Contents/MacOS/TruchiEmu
        // Drives scripted scroll bursts over the real library, prints per-burst
        // main-thread busy time / effective FPS / cell-recycling counters, and
        // writes report.md under
        // ~/Library/Application Support/TruchiEmu/ScrollPerfAudit/.
        // Dead code path when the env var is unset.
        ScrollPerfAuditRunner.runIfNeeded(library: lib)

        // Optional sidebar scroll perf audit, env-gated: run with
        //   TRUCHI_SIDEBAR_SCROLL_AUDIT=1 \
        //     /path/to/TruchiEmu.app/Contents/MacOS/TruchiEmu
        // Drives scripted scroll bursts over the real system sidebar, prints
        // per-burst main-thread busy time / effective FPS / row-build counters,
        // and writes report.md under
        // ~/Library/Application Support/TruchiEmu/SidebarScrollPerfAudit/.
        // Dead code path when the env var is unset.
        SidebarScrollPerfAuditRunner.runIfNeeded(library: lib)

        // MAME dictionary loading is deferred to background tasks in ContentWithPrepopulationView
        // 1. Connect the Bridge to your existing LoggerService
LibretroBridgeSwift.registerCoreLogger { message, level in
// Filter out PPSSPP's excessive frame-by-frame FBO logs
if message.contains("[Core-DGB]") { return }
let category = "LibretroCore"
switch level {
case 0: // INFO
LoggerService.info(category: category, message)
case 1: // WARN
LoggerService.info(category: category, message)
case 2: // ERROR
LoggerService.error(category: category, message)
default:
#if LOG_DEBUG
LoggerService.debug(category: category, message)
#endif
}
}
    }
    
    // Library loads before first render: kicking the async fetch+merge off
    // in init lets the display-cache rows publish while SwiftUI assembles
    // the scene, so the first render pass already carries data instead of
    // rendering an empty library and re-rendering when ROMs arrive.
    @StateObject private var library: ROMLibrary
    @StateObject private var categoryManager = CategoryManager()
    @StateObject private var coreManager = CoreManager.shared
    @StateObject private var controllerService = ControllerService.shared
    @StateObject private var mameVerification = MAMEVerificationService.shared
    @State private var systemDatabase = SystemDatabaseWrapper.shared
    @State private var sortOrder: LibrarySortOrder = LibrarySortOrder.load().order
    @State private var sortAscending: Bool = LibrarySortOrder.load().ascending
    /// Mirrors the library's current filter (posted by ContentView on every
    /// filter change) so the app-level Sort menu can hide the system sorts
    /// while a single-system view is active.
    @State private var libraryFilterIsSystemView = false
    @State private var currentCategoryID: String? = nil
    
    // NOTE: NSApp is NOT available in init() for @main App structs.
    // Activation policy is set in AppDelegate.applicationWillFinishLaunching instead.
    // This prevents crashes when NSApp is accessed during initialization.
    
    private var isCLILaunch: Bool {
        ProcessInfo.processInfo.arguments.contains("--launch")
    }
    
    // Systems that have games in the library
    private var systemsWithGames: [SystemInfo] {
        let ids = Set(library.roms.compactMap { $0.systemID })
        return systemDatabase.systemsForDisplay.filter { system in
            let internalIDs = systemDatabase.allInternalIDs(forDisplayID: system.id)
            return internalIDs.contains { ids.contains($0) }
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    
  // MARK: - MAME Verification

  private func openHelpWindow() {
    NotificationCenter.default.post(name: .openHelpWindow, object: nil)
  }

  private func startMAMEVerificationIfNeeded() {
    // Only start verification for MAME system ROMs
    // Check if there are pending verifications
        Task { @MainActor in
            MAMEVerificationService.shared.updatePendingCount()
            if MAMEVerificationService.shared.pendingCount > 0 {
                // Get the model context from SwiftDataContainer
                let modelContext = SwiftDataContainer.shared.container.mainContext
                MAMEVerificationService.shared.startVerification(modelContext: modelContext)
            }
        }
    }

    private func registerNotificationActionHandlers() {
        let historyManager = NotificationHistoryManager.shared
        historyManager.library = library

        historyManager.registerActionHandler(type: "undoHide") { entry in
            guard let payload = entry.decodePayload(ROMActionPayload.self),
                  let lib = historyManager.library else { return false }
            if let index = lib.roms.firstIndex(where: { $0.id == payload.romID }) {
                lib.roms[index].isHidden = false
                lib.updateROM(lib.roms[index])
                return true
            }
            return false
        }

        historyManager.registerActionHandler(type: "undoTrash") { entry in
            guard let payload = entry.decodePayload(TrashActionPayload.self),
                  let lib = historyManager.library else { return false }
            let originalURL = URL(fileURLWithPath: payload.originalPath)
            var restored = false

            if let trashPath = AppSettings.getString("pendingTrashRestore_\(payload.romID.uuidString)") {
                let trashURL = URL(fileURLWithPath: trashPath)
                do {
                    let destination = originalURL
                    if !FileManager.default.fileExists(atPath: destination.deletingLastPathComponent().path) {
                        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    }
                    if FileManager.default.fileExists(atPath: trashURL.path) {
                        try FileManager.default.moveItem(at: trashURL, to: destination)
                        restored = true
                        LoggerService.info(category: "NotificationHistory", "ROM restored from trash: \(originalURL.lastPathComponent)")
                    }
                } catch {
                    LoggerService.warning(category: "NotificationHistory", "Failed to restore ROM from trash: \(error.localizedDescription)")
                }
                AppSettings.remove("pendingTrashRestore_\(payload.romID.uuidString)")
            }

            if restored {
                for (index, originalPath) in payload.referencedOriginalPaths.enumerated() {
                    let key = "pendingTrashRestore_\(payload.romID.uuidString)_ref_\(index)"
                    guard let trashPath = AppSettings.getString(key) else { continue }
                    let trashURL = URL(fileURLWithPath: trashPath)
                    let destination = URL(fileURLWithPath: originalPath)
                    if FileManager.default.fileExists(atPath: trashURL.path) {
                        if !FileManager.default.fileExists(atPath: destination.deletingLastPathComponent().path) {
                            try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                        }
                        try? FileManager.default.moveItem(at: trashURL, to: destination)
                        LoggerService.info(category: "NotificationHistory", "Referenced file restored from trash: \(destination.lastPathComponent)")
                    }
                    AppSettings.remove(key)
                }

                if let romData = payload.romJSON.data(using: .utf8),
                   let rom = try? JSONDecoder().decode(ROM.self, from: romData) {
                    lib.roms.append(rom)
                    LibraryMetadataStore.shared.persist(rom: rom)
                    LibraryMetadataStore.shared.flushDirtyToSwiftData()
                    let repo = ROMRepository(context: SwiftDataContainer.shared.mainContext)
                    repo.saveROM(rom)
                    lib.updateCounts()
                    return true
                }
            }
            return false
        }

        historyManager.registerActionHandler(type: "undoSaveDelete") { entry in
            guard let payload = entry.decodePayload(SaveDeleteActionPayload.self) else { return false }
            var restored = false
            for pair in payload.filePairs where pair.count == 2 {
                let originalPath = pair[0]
                let undoPath = pair[1]
                let undoURL = URL(fileURLWithPath: undoPath)
                let originalURL = URL(fileURLWithPath: originalPath)
                if FileManager.default.fileExists(atPath: undoURL.path) {
                    try? FileManager.default.moveItem(at: undoURL, to: originalURL)
                    restored = true
                }
            }
            return restored
        }

        historyManager.registerActionHandler(type: "undoSystemChange") { entry in
            guard let payload = entry.decodePayload(SystemChangePayload.self),
                  let lib = historyManager.library else { return false }
            for change in payload.entries {
                if let idx = lib.roms.firstIndex(where: { $0.id == change.romID }) {
                    lib.roms[idx].systemID = change.oldSystemID
                    lib.updateROM(lib.roms[idx])
                }
            }
            return true
        }

        historyManager.registerActionHandler(type: "viewUpdate") { entry in
            AppSettings.set("settings_selectedTab", value: "about")
            NotificationCenter.default.post(name: .openAppSettings, object: nil)
            return true
        }

        historyManager.registerActionHandler(type: "openURL") { entry in
            guard let payload = entry.decodePayload(OpenURLActionPayload.self),
                  let url = URL(string: payload.url) else { return false }
            NSWorkspace.shared.open(url)
            return true
        }

        StandaloneGameWindowController.registerScreenshotHistoryHandler()
        StandaloneGameWindowController.registerRecordingHistoryHandler()
    }
    
var body: some Scene {
    WindowGroup(id: "main-library") {
      ContentWithPrepopulationView()
        .appearanceColorScheme()
        .tint(AppColors.brandAccentSecondary)
        .menuIconsAlwaysVisible()
        .environmentObject(library)
        .environmentObject(categoryManager)
        .environmentObject(coreManager)
        .environmentObject(controllerService)
        .environmentObject(LibraryAutomationCoordinator.shared)
        .environmentObject(mameVerification)
        .environmentObject(TVModeSettingsManager.shared)
        .environment(systemDatabase)
        .onAppear {
          startMAMEVerificationIfNeeded()
          registerNotificationActionHandlers()
        }
        .onDisappear {
          // Pause verification when leaving the app
          MAMEVerificationService.shared.pause()
        }
        .onReceive(NotificationCenter.default.publisher(for: .sortChanged)) { _ in
            if let catID = currentCategoryID,
               let cfg = CategoryViewConfigStore.load(for: catID) {
                sortOrder = LibrarySortOrder(rawValue: cfg.sortOrder) ?? .name
                sortAscending = cfg.sortAscending
            } else {
                let sort = LibrarySortOrder.load()
                sortOrder = sort.order
                sortAscending = sort.ascending
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .libraryFilterChanged)) { notification in
            let filterID = (notification.object as? String) ?? ""
            libraryFilterIsSystemView = filterID.hasPrefix("system-")
            currentCategoryID = filterID.hasPrefix("category-") ? String(filterID.dropFirst("category-".count)) : nil
        }
    }
    .windowStyle(.hiddenTitleBar)
    .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            SidebarCommands()
            if !isCLILaunch {
            CommandGroup(replacing: .newItem) {}

            CommandGroup(replacing: .appInfo) {
                Button(loc.localized("about.title")) {
                    AppSettings.set("settings_selectedTab", value: "about")
                    NotificationCenter.default.post(name: .openAppSettings, object: nil)
                }
            }

            CommandGroup(before: .appTermination) {
                Group {
                Divider()

                Button(loc.localized("update.checkForUpdates"), systemImage: "arrow.down.circle") {
                    AppSettings.set("settings_selectedTab", value: "about")
                    NotificationCenter.default.post(name: .openAppSettings, object: nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        NotificationCenter.default.post(name: .checkForUpdatesFromMenu, object: nil)
                    }
                }

                Button(loc.localized("update.whatsNew"), systemImage: "sparkles") {
                    AppSettings.set("settings_selectedTab", value: "about")
                    NotificationCenter.default.post(name: .openAppSettings, object: nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        NotificationCenter.default.post(name: .showWhatsNewFromMenu, object: nil)
                    }
                }

                Button(loc.localized("update.changelog"), systemImage: "scroll") {
                    AppSettings.set("settings_selectedTab", value: "about")
                    NotificationCenter.default.post(name: .openAppSettings, object: nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        NotificationCenter.default.post(name: .showChangelogFromMenu, object: nil)
                    }
                }
                }
                .menuIconsAlwaysVisible()
            }

                // Add to the default View menu (macOS provides Zoom, Enter Full Screen)
                CommandGroup(after: .toolbar) {
                    Group {
                    Divider()
                    
                    // View Mode
                    Section(loc.localized("app.viewMode")) {
                        Button(loc.localized("app.grid"), systemImage: "square.grid.2x2") {
                            AppSettings.set("gridViewMode", value: "grid")
                            NotificationCenter.default.post(name: .viewModeChanged, object: "grid")
                        }
                        .keyboardShortcut("1", modifiers: .command)

                        Button(loc.localized("app.list"), systemImage: "list.bullet") {
                            AppSettings.set("gridViewMode", value: "list")
                            NotificationCenter.default.post(name: .viewModeChanged, object: "list")
                        }
                        .keyboardShortcut("2", modifiers: .command)

                        Button(loc.localized("tvMode.title"), systemImage: "tv") {
                            TVModeSettingsManager.shared.toggle()
                        }
                        .keyboardShortcut("t", modifiers: [.command, .shift])
                    }
                    
                    Divider()
                    
                    // Box Art
                    Menu {
                        Group {
                        Button(loc.localized(AppSettings.getBool("showBoxArt", defaultValue: true) ? "app.hideBoxArt" : "app.showBoxArt"), systemImage: AppSettings.getBool("showBoxArt", defaultValue: true) ? "eye" : "eye.slash") {
                            let current = AppSettings.getBool("showBoxArt", defaultValue: true)
                            AppSettings.setBool("showBoxArt", value: !current)
                            NotificationCenter.default.post(name: .boxArtVisibilityChanged, object: nil)
                        }
                        .keyboardShortcut("B", modifiers: .command)

                        Divider()

                        ForEach(BoxType.allCases) { type in
                            Button(loc.localized(type.localizationKey), systemImage: type.iconName) {
                                AppSettings.set("defaultBoxType", value: type.rawValue)
                                NotificationCenter.default.post(name: .boxArtStyleChanged, object: nil)
                            }
                        }
                        }
                        .menuIconsAlwaysVisible()
                    } label: {
                        Label(loc.localized("app.boxArt"), systemImage: "photo.stack")
                    }
                    
                    Divider()
                    
                    // Sort
                    Menu {
                        Group {
                        LibrarySortPicker(
                            currentOrder: $sortOrder,
                            ascending: $sortAscending,
                            style: .menu,
                            keyboardShortcuts: [
                                .lastPlayed: KeyboardShortcut("P", modifiers: [.command, .shift]),
                                .lastAdded: KeyboardShortcut("A", modifiers: [.command, .shift])
                            ],
                            includeSystemSorts: !libraryFilterIsSystemView,
                            onCommit: { order, asc in
                                if let catID = currentCategoryID {
                                    CategoryViewConfigStore.mergeSort(for: catID, order: order, ascending: asc)
                                } else {
                                    AppSettings.setString(LibrarySortOrder.orderKey, value: order.rawValue)
                                    AppSettings.setBool(LibrarySortOrder.ascendingKey, value: asc)
                                }
                                NotificationCenter.default.post(name: .sortChanged, object: nil)
                            }
                        )

                        let newCount = library.roms.filter { NewGamesPolicy.isNew($0) }.count
                        if newCount > 0 {
                            Divider()
                            Button(String(format: loc.localized("sort.markAllSeen"), newCount), systemImage: "checkmark.circle") {
                                library.markAllNewSeen()
                            }
                        }
                        }
                        .menuIconsAlwaysVisible()
                    } label: {
                        Label(loc.localized("app.sortBy"), systemImage: "arrow.up.arrow.down")
                    }
                    
                    Divider()
                    
                    // Filters
                    Menu {
                        Group {
                        ForEach(GameFilterOption.allCases) { option in
                            Button(option.label, systemImage: option.icon) {
                                NotificationCenter.default.post(name: .filterToggled, object: option.rawValue)
                            }
                        }
                        }
                        .menuIconsAlwaysVisible()
                    } label: {
                        Label(loc.localized("app.filters"), systemImage: "line.3.horizontal.decrease.circle")
                    }
                    
                    Divider()
                    
                    Menu {
                        Group {
                        ForEach(loc.availableLanguages, id: \.self) { lang in
                            Button(languageDisplayName(for: lang), systemImage: "globe") {
                                loc.setLanguage(lang)
                                NotificationCenter.default.post(name: .languageChanged, object: nil)
                            }
                        }
                        }
                        .menuIconsAlwaysVisible()
                    } label: {
                        Label(loc.localized("app.language"), systemImage: "globe")
                    }
                    }
                    .menuIconsAlwaysVisible()
                }

                CommandGroup(replacing: .help) {
                    Group {
        Button(loc.localized("help.menu.documentation"), systemImage: "book") {
          if let url = URL(string: HelpContent.docsBaseURL) { NSWorkspace.shared.open(url) }
        }
        Button(loc.localized("help.menu.gettingStarted"), systemImage: "figure.walk") {
          if let url = URL(string: "\(HelpContent.docsBaseURL)/getting-started.html") { NSWorkspace.shared.open(url) }
        }
        Button(loc.localized("help.menu.troubleshooting"), systemImage: "wrench.and.screwdriver") {
          if let url = URL(string: "\(HelpContent.docsBaseURL)/troubleshooting.html") { NSWorkspace.shared.open(url) }
        }
        Button(loc.localized("help.menu.supportedSystems"), systemImage: "gamecontroller") {
          if let url = URL(string: "\(HelpContent.docsBaseURL)/systems.html") { NSWorkspace.shared.open(url) }
        }

        Divider()

        Button(loc.localized("help.menu.keyboardShortcuts"), systemImage: "keyboard") {
          openHelpWindow()
        }
        .keyboardShortcut("/", modifiers: .command)

        Divider()

        Button(loc.localized("help.menu.github"), systemImage: "chevron.left.forwardslash.chevron.right") {
          if let url = URL(string: "https://github.com/JuanchoGithub/truchiemu") { NSWorkspace.shared.open(url) }
        }
        }
        .menuIconsAlwaysVisible()
      }

      // Library Menu (rename to something unique to avoid conflict with macOS default)
                CommandMenu(loc.localized("app.games")) {
                    Group {
                    Button(loc.localized("app.addROMFolder"), systemImage: "folder.badge.plus") {
                        NotificationCenter.default.post(name: .addROMFolder, object: nil)
                    }
                    .keyboardShortcut("O", modifiers: [.command, .shift])

                    Button(loc.localized("app.rescanLibrary"), systemImage: "arrow.clockwise") {
                        Task { await library.fullRescan() }
                    }
                    .keyboardShortcut("R", modifiers: [.command, .shift])
                    .disabled(library.romFolderURL == nil || library.isScanning)

                    Divider()

                    // Navigation section
                    Section(loc.localized("app.library")) {
                        Button(loc.localized("app.allGames"), systemImage: "rectangle.stack") {
                            NotificationCenter.default.post(name: .navigateToFilter, object: "all")
                        }

                        Button(loc.localized("app.favorites"), systemImage: "star.fill") {
                            NotificationCenter.default.post(name: .navigateToFilter, object: "favorites")
                        }

                        Button(loc.localized("app.recent"), systemImage: "clock") {
                            NotificationCenter.default.post(name: .navigateToFilter, object: "recent")
                        }

                        Divider()

                        Button(loc.localized("app.playHistory"), systemImage: "clock.arrow.circlepath") {
                            NotificationCenter.default.post(name: .navigateToFilter, object: "playHistory")
                        }
                        .keyboardShortcut("H", modifiers: [.command, .shift])
                    }

                    Divider()

                    // Systems submenu - only show systems that have games
                    Menu {
                        Group {
                        let ids = Set(library.roms.compactMap { $0.systemID })
                        let displaySystems = SystemDatabase.systemsForDisplay.filter { system in
                            let internalIDs = SystemDatabase.allInternalIDs(forDisplayID: system.id)
                            return internalIDs.contains { ids.contains($0) }
                        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

                        ForEach(displaySystems) { system in
                            Button(system.name, systemImage: system.iconName) {
                                NotificationCenter.default.post(name: .navigateToFilter, object: "system-\(system.id)")
                            }
                        }
                        }
                        .menuIconsAlwaysVisible()
                    } label: {
                        Label(loc.localized("app.systems"), systemImage: "gamecontroller")
                    }

                    Divider()

                    // Settings submenu
                    Menu {
        Group {
        Button(loc.localized("app.controllers"), systemImage: "gamecontroller") {
                AppSettings.set("settings_selectedTab", value: "controllers")
                NotificationCenter.default.post(name: .openAppSettings, object: nil)
            }

            Button(loc.localized("app.boxArtSettings"), systemImage: "photo.on.rectangle.angled") {
                AppSettings.set("settings_selectedTab", value: "boxArt")
                NotificationCenter.default.post(name: .openAppSettings, object: nil)
            }

            Button(loc.localized("app.cheats"), systemImage: "wand.and.stars") {
                AppSettings.set("settings_selectedTab", value: "cheats")
                NotificationCenter.default.post(name: .openAppSettings, object: nil)
            }

            Button(loc.localized("app.bezels"), systemImage: "rectangle.inset.filled") {
                AppSettings.set("settings_selectedTab", value: "bezels")
                NotificationCenter.default.post(name: .openAppSettings, object: nil)
            }

            Divider()

            Button(loc.localized("app.cores"), systemImage: "cpu") {
                AppSettings.set("settings_selectedTab", value: "perSystem")
                NotificationCenter.default.post(name: .openAppSettings, object: nil)
            }

        }
        .menuIconsAlwaysVisible()
            } label: {
                Label(loc.localized("app.settings"), systemImage: "gearshape")
            }
                    }
                    .menuIconsAlwaysVisible()
                }
            }
        }
        
    WindowGroup(id: "game-info", for: UUID.self) { $romID in
        GameInfoWindow(romID: romID ?? UUID())
            .appearanceColorScheme()
            .tint(AppColors.brandAccentSecondary)
            .menuIconsAlwaysVisible()
            .environmentObject(library)
            .environmentObject(categoryManager)
            .environmentObject(coreManager)
            .environmentObject(controllerService)
            .environment(systemDatabase)
    }

  WindowGroup(id: "core-options", for: CoreOptionsContext.self) { $context in
      if let context = context {
        CoreOptionsView(coreID: context.coreID, systemID: context.systemID, gameFilename: context.gameFilename)
          .appearanceColorScheme()
          .tint(AppColors.brandAccentSecondary)
          .environmentObject(library)
          .environmentObject(categoryManager)
          .environmentObject(coreManager)
          .environmentObject(controllerService)
          .environment(systemDatabase)
          .gamepadDismissable { NSApp.keyWindow?.close() }
      }
    }

  WindowGroup(id: "help") {
    HelpWindowView()
      .appearanceColorScheme()
      .tint(AppColors.brandAccentSecondary)
      .gamepadDismissable { NSApp.keyWindow?.close() }
  }

  Settings {
        SettingsView()
            .appearanceColorScheme()
            .tint(AppColors.brandAccentSecondary)
            .menuIconsAlwaysVisible()
            .environmentObject(library)
            .environmentObject(categoryManager)
            .environmentObject(coreManager)
            .environmentObject(controllerService)
            .environment(systemDatabase)
    }
    .windowResizability(.contentMinSize)
    }
}

// MARK: - Language Display Name Helper
private func languageDisplayName(for lang: String) -> String {
    switch lang.lowercased() {
    case "en": return "English"
    case "es": return "Español"
    case "pt": return "Português"
    default: return lang.uppercased()
    }
}

// Wrapper view that runs first-run DAT pre-population before showing content.
// MAME dictionary loading is deferred to lazy/on-demand loading.
// Checks the prepopulation flag synchronously to avoid showing the loading view
// on subsequent launches.
struct ContentWithPrepopulationView: View {
  @State private var isPrepopulated: Bool
  @State private var isRunningPrepopulation = false
  @State private var showInstallDrag = false
  @State private var showAppUpdateMode: Bool = false
  @State private var recoveryReport: AppUpdateService.UpdateHealthReport?
  @ObservedObject private var loc = LocalizationManager.shared
  @ObservedObject private var updateService = AppUpdateService.shared
  @EnvironmentObject var library: ROMLibrary
  @Environment(\.openWindow) private var openWindow
    
    init() {
        // If SwiftDataContainer init encountered a schema-migration failure this
        // launch, present App Update Mode as the very first thing the user sees.
        _showAppUpdateMode = State(initialValue: SwiftDataContainer.shared.launchSchemaError != nil)

        if !AppSettings.getBool("installDrag_version_migration_done", defaultValue: false) {
            if AppSettings.getBool("installDragSkipped", defaultValue: false) {
                AppSettings.markVersionCompleted("installDragSkipped_version")
            }
            AppSettings.remove("installDragSkipped")
            AppSettings.setBool("installDrag_version_migration_done", value: true)
        }

        // Check synchronously so we skip the loading view on subsequent launches
        _isPrepopulated = State(initialValue: AppSettings.getBool("dat_prepopulation_done_v1", defaultValue: false))
        _showInstallDrag = State(initialValue: InstallDragView.shouldShow())
    }
    
    // Whether we need to show the loading view (true first-run DAT import only)
    private var needsLoading: Bool {
        !isPrepopulated
    }

    private var showsRecoverySheet: Binding<Bool> {
        Binding(get: { recoveryReport != nil }, set: { if !$0 { recoveryReport = nil } })
    }
    
    var body: some View {
        Group {
            // App Update Mode preempts every other startup view. Triggered when
            // SwiftDataContainer could not open the on-disk store this launch.
            // Once dismissed via .exitAppUpdateMode, we fall through to the
            // remaining startup paths (limited mode).
            if showAppUpdateMode {
                AppUpdateModeView()
                    .onReceive(NotificationCenter.default.publisher(for: .exitAppUpdateMode)) { _ in
                        showAppUpdateMode = false
                    }
            } else if showInstallDrag {
                InstallDragView()
                    .onReceive(NotificationCenter.default.publisher(for: .installDragCompleted)) { _ in
                        showInstallDrag = false
                    }
            } else if needsLoading {
                ProgressView(loc.localized("app.initializingDatabase"))
                    .frame(width: 200)
                    .task {
                        await performInitialization()
                    }
            } else {
                // The library shows at once. Update, recovery, and core-info
                // checks run deferred in the background task below and present
                // as sheets, so they never block the first frame.
                ContentView()
                    .environmentObject(library)
                    .sheet(isPresented: showsRecoverySheet) {
                        if let recovery = recoveryReport {
                            RecoveryPromptView(report: recovery) {
                                recoveryReport = nil
                            }
                        }
                    }
                    .sheet(item: $updateService.pendingStartupUpdate) { update in
                        UpdateWizardView(release: update) {
                            updateService.pendingStartupUpdate = nil
                        }
                    }
            }
        }
        .task {
            await runDeferredStartupChecks()
        }
	.onReceive(NotificationCenter.default.publisher(for: .openHelpWindow)) { _ in
			openWindow(id: "help")
		}
		.onReceive(NotificationCenter.default.publisher(for: .openGameAchievements)) { notification in
			if let raGameId = notification.userInfo?["raGameId"] as? Int,
			   let rom = library.roms.first(where: { $0.raGameId == raGameId }) {
				openWindow(id: "game-info", value: rom.id)
				DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
					NotificationCenter.default.post(name: .navigateToAchievements, object: nil, userInfo: ["raGameId": raGameId])
				}
			}
		}
  }

  private func performInitialization() async {
        // DAT pre-population only (true first-run gate). Everything else that
        // used to block here now runs in runDeferredStartupChecks() after the
        // first frame is on screen.
        if !isPrepopulated {
            isRunningPrepopulation = true
            _ = await DATPrepopulationService.ensureDATsArePopulated()
            isRunningPrepopulation = false
            isPrepopulated = true
        }
    }

    /// Post-first-frame checks: update health (/Applications scan),
    /// core-info refresh, and the update check. Deferred so slow disk or
    /// network never delays the working library.
    private func runDeferredStartupChecks() async {
        // Let the first frame paint before any of this runs.
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        guard !Task.isCancelled else { return }

        // /Applications scan off the main thread; presentation back on it.
        let health = await Task.detached(priority: .utility) {
            AppUpdateService.detectUpdateHealthSnapshot()
        }.value
        if AppUpdateService.shared.shouldShowRecovery(for: health) {
            recoveryReport = health
        }

        if await LibretroInfoManager.shouldRefreshInfo() {
            LoggerService.info(category: "App", "Core info is missing or stale. Refreshing in background...")
            await LibretroInfoManager.shared.refreshCoreInfo()
        }

        // Check for core updates on startup (respects 24-hour interval)
        if CoreManager.shared.shouldCheckCoreUpdates {
            await CoreManager.shared.checkForCoreUpdates()
            let outdated = CoreManager.shared.coresNeedingUpdate
            if !outdated.isEmpty {
                let names = outdated.prefix(3).map { $0.displayName }.joined(separator: ", ")
                let more = outdated.count > 3 ? " and \(outdated.count - 3) more" : ""
                NotificationService.shared.sendNotification(
                    title: LocalizationManager.shared.localized("coreUpdates.availableTitle"),
                    body: String(format: LocalizationManager.shared.localized("coreUpdates.availableBody"), names + more)
                )
            }
        }

        guard AppUpdateService.shared.shouldAutoCheck() else { return }
        if let release = await AppUpdateService.shared.checkForUpdates() {
            updateService.pendingStartupUpdate = release
        }
    }
}

class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    // Track if this instance was launched via CLI
    private var isCLILaunch: Bool {
        ProcessInfo.processInfo.arguments.contains("--launch")
    }
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Set the delegate for notification center to handle foreground notifications
        UNUserNotificationCenter.current().delegate = self

        // Register HaishinKit's RTMP session factory so SessionBuilderFactory
        // can build RTMPSession instances from rtmp:// / rtmps:// URLs. Also
        // route HaishinKit's internal LBLogger output through LoggerService
        // so VideoToolbox/socket/codec warnings are surfaced to our log file.
        Task {
            await SessionBuilderFactory.shared.register(RTMPSessionFactory())
            HaishinKitLogger.installAppender()
        }

        // Warm BoxArtService on the main thread. It is a @MainActor singleton
        // whose init touches AppSettings (which asserts main-actor isolation).
        // If its first access happens from a background scan queue, the lazy
        // dispatch_once init would run off-main and crash. Eagerly touching
        // .shared here guarantees the init fires on the main actor.
        _ = BoxArtService.shared

        // Everything below is deferred past the first frame. None of it is
        // needed to paint the working library.
        DispatchQueue.main.async {
            // Start SDL2 input subsystem for game controller support
            SDLInputManager.shared.start()

            // Set up RetroAchievementsService with SwiftData context
            RetroAchievementsService.shared.setModelContext(SwiftDataContainer.shared.container.mainContext)

            // Auto-request notification authorization on first launch so that
            // background events (RA match/mismatch, hash errors, etc.) actually surface.
            // The system only shows the prompt when authorization is .notDetermined,
            // so this is a no-op for users who already accepted or declined.
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                guard settings.authorizationStatus == .notDetermined else { return }
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
            }

            ArchiveExtractor.shared.cleanExpiredCache()

            // Install the LaunchBox snapshot that ships inside the app. The
            // file is small. The app sends no request. The app never downloads
            // the full database without the user's action.
            LaunchBoxSnapshotService.shared.installBundledSnapshotIfNeeded()

            // Delete app-trash entries older than the 30-day retention window.
            Task { await TrashBinService.shared.purgeExpired() }
        }

        let args = ProcessInfo.processInfo.arguments
        if args.contains("--launch") {
            LoggerService.info(category: "App", "CLI launch detected - will terminate when last window closes")
            // Ensure we're still in accessory mode (no dock icon)
            NSApp.setActivationPolicy(.accessory)
        } else {
            LoggerService.info(category: "App", "Normal launch - app ready")
        }
        
    // Close any game-info windows that may have slipped through restoration.
    // This runs after windows are created to catch any that were already restored.
    DispatchQueue.main.async {
      self.closeRestoredGameInfoWindows()
      self.closeDuplicateMainWindows()
    }

    // Guard against duplicate main windows appearing after launch (e.g. from
    // notification clicks, manual window creation, or macOS restoration).
    NotificationCenter.default.addObserver(
        forName: NSWindow.didBecomeKeyNotification,
        object: nil,
        queue: .main
    ) { [weak self] _ in
        self?.closeDuplicateMainWindows()
    }

        // Setup periodic log maintenance timer (every 12 hours)
        Timer.scheduledTimer(withTimeInterval: 12 * 60 * 60, repeats: true) { _ in
            #if LOG_DEBUG
            LoggerService.debug(category: "App", "Running periodic log maintenance")
            #endif
            LogManager.shared.cleanupOldRotatedLogs()
            LogManager.shared.quickTrimLog()
        }
  }

	// MARK: - UNUserNotificationCenterDelegate

	func userNotificationCenter(_ center: UNUserNotificationCenter,
								willPresent notification: UNNotification,
								withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
		completionHandler([.banner, .sound])
	}

	func userNotificationCenter(_ center: UNUserNotificationCenter,
								didReceive response: UNNotificationResponse,
								withCompletionHandler completionHandler: @escaping () -> Void) {
		let userInfo = response.notification.request.content.userInfo
		if let raGameId = userInfo["raGameId"] as? Int, raGameId > 0 {
			NotificationCenter.default.post(name: .openGameAchievements, object: nil, userInfo: ["raGameId": raGameId])
			completionHandler()
			return
		}

		// Notifications with no deep-link action (e.g. core updates) must bring the
		// existing main window forward. Otherwise macOS opens a duplicate window and
		// the user ends up with 2 windows.
		DispatchQueue.main.async {
			NSApp.activate(ignoringOtherApps: true)
			if let mainWindow = NSApp.windows.first(where: { self.isMainLibraryWindow($0) }) {
				mainWindow.makeKeyAndOrderFront(nil)
			}
		}

		completionHandler()
	}

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return isCLILaunch
    }

    func applicationWillTerminate(_ notification: Notification) {
        SDLInputManager.shared.stop()
        XPCConnectionManager.shared.forceKillServiceForAppExit()
    }
    
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Apply saved appearance mode before SwiftUI renders any views
        ThemeManager.shared.applySavedAppearance()

        // Set activation policy BEFORE any windows are created
        if ProcessInfo.processInfo.arguments.contains("--launch") {
            NSApp.setActivationPolicy(.accessory)
        }
        
        // Prevent the game-info window from being restored on launch.
        // macOS saves window state in NSQuitAlwaysKeepsWindows UserDefaults key.
        // By removing the game-info window ID from the saved state, we prevent restoration.
        clearGameInfoWindowState()
    }
    
    // Remove any saved state for the game-info window to prevent restoration on launch.
    // Called during applicationWillFinishLaunching to clear UserDefaults before macOS restores windows.
    private func clearGameInfoWindowState() {
        // macOS stores window frame info under keys like "NSWindow Frame game-info:UUID"
        let defaults = UserDefaults.standard
        let keysToRemove = defaults.dictionaryRepresentation().keys.filter {
            $0.hasPrefix("NSWindow Frame ") && ($0.contains("game-info") || $0.contains("GameInfoWindow"))
        }
        for key in keysToRemove {
            defaults.removeObject(forKey: key)
        }
        
        // NSQuitAlwaysKeepsWindows: boolean flags for each window to quit-and-restore behavior
        if let quitInfo = defaults.dictionary(forKey: "NSQuitAlwaysKeepsWindows") as? [String: Bool] {
            var mutableQuitInfo = quitInfo
            let keysToClear = mutableQuitInfo.keys.filter {
                $0.contains("game-info") || $0.contains("GameInfoWindow")
            }
            for key in keysToClear {
                mutableQuitInfo.removeValue(forKey: key)
            }
            defaults.set(mutableQuitInfo, forKey: "NSQuitAlwaysKeepsWindows")
        }
    }
    
    // Close any game-info windows that were restored despite UserDefaults cleanup.
    private func closeRestoredGameInfoWindows() {
        let gameInfoWindows = NSApp.windows.filter { window in
            // Match by restoration class name or by checking if it's a game-info window
            let className = String(describing: type(of: window))
            return className.contains("game") || className.contains("GameInfo") ||
                   window.representedURL?.lastPathComponent == "game-info"
        }
        for window in gameInfoWindows {
            window.close()
        }
    }

    // SwiftUI adds a suffix to WindowGroup identifiers ("main-library-AppWindow-1").
    private func isMainLibraryWindow(_ window: NSWindow) -> Bool {
        guard let id = window.identifier?.rawValue else { return false }
        return id == "main-library" || id.hasPrefix("main-library-")
    }

    // Close every main-library window except one, so the user never ends up
    // with two (or more) main windows open at the same time. Keeps the key
    // window (the one the user is interacting with) and closes the rest.
    private func closeDuplicateMainWindows() {
        let mainWindows = NSApp.windows.filter { isMainLibraryWindow($0) }
        guard mainWindows.count > 1 else { return }
        let keyWindow = NSApp.keyWindow
        for window in mainWindows where window !== keyWindow {
            LoggerService.info(category: "App", "Closing duplicate main window")
            window.close()
        }
    }
    
}