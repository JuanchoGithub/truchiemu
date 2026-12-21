import Foundation
import SwiftUI
import Combine

/// Debug-only flight diagnostics. All call sites are unconditional; in
/// Release every method compiles to an inlined no-op, so there is zero cost
/// and zero behavior change outside Debug builds.
enum TVPerfTrace {
#if DEBUG
    private static var buffer: [String] = []
    private static let start = CFAbsoluteTimeGetCurrent()

    static func log(_ message: String) {
        let t = (CFAbsoluteTimeGetCurrent() - start) * 1000
        buffer.append(String(format: "[%10.1fms] %@", t, message))
        if buffer.count >= 400 { flush() }
    }

    /// Appends buffered lines to /tmp/tvperf.log (off the hot path: file I/O
    /// only happens here, never inside measured regions).
    static func flush() {
        guard !buffer.isEmpty else { return }
        let text = buffer.joined(separator: "\n") + "\n"
        buffer.removeAll(keepingCapacity: true)
        guard let data = text.data(using: .utf8) else { return }
        let path = "/tmp/tvperf.log"
        if FileManager.default.fileExists(atPath: path),
           let handle = try? FileHandle(forWritingTo: URL(fileURLWithPath: path)) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: URL(fileURLWithPath: path), options: [])
        }
    }

    /// Runs `work`, logging only when it exceeds `thresholdMs`. Keeps the log
    /// to slow outliers instead of every call.
    @discardableResult
    static func time<T>(_ label: String, thresholdMs: Double = 3, _ work: () -> T) -> T {
        let t0 = CFAbsoluteTimeGetCurrent()
        let result = work()
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        if ms >= thresholdMs {
            log(String(format: "%@ %.1fms", label, ms))
        }
        return result
    }
#else
    static func log(_: String) {}
    static func flush() {}
    @discardableResult
    static func time<T>(_: String, thresholdMs _: Double = 3, _ work: () -> T) -> T { work() }
#endif
}

@MainActor
final class TVModeViewModel: ObservableObject {
    @Published var row1Entries: [TVModeEntry] = []
    @Published var selectedEntryIndex: Int = 0
    @Published var games: [ROM] = []
    /// Temporary game list produced by TV Mode search. `nil` means that the
    /// normal row-1 collection is active.
    @Published private(set) var searchResults: [ROM]? = nil
    @Published var selectedGameIndex: Int = 0
    @Published var page: Page = .row1
    @Published var theme: TVModeSettings.Theme

    /// Sort mode applied to the games row. Mirrors `LibrarySortOrder` in the
    /// main library but as a single source-of-truth state for the L3 rotate
    /// action to cycle through. Reset by pressing L3+R3.
    @Published var sortMode: SortMode = .alphabetical

    /// Latest animated move per row, read by `CurvedRowLayout`. See `RowMove`.
    @Published var entryMove = RowMove()
    /// Same for the games row (`selectGameByOffset`, `shiftDetailGame`).
    @Published var gameMove = RowMove()

    /// Pending unit steps per row for fast moves (L1/R1, L2/R2). Drained one
    /// slot per tick by the stepper below.
    private var entryPending = 0
    private var gamePending = 0
    private var stepperRunning = false
    /// Page sound armed by a fast move (±5/±10). Played once at the flight's
    /// first step that actually moves the selection, so a flight clamped at a
    /// rail end stays silent. Cleared when the flight drains.
    private var entryFlightSound: TVModeSoundPlayer.Sound?
    private var gameFlightSound: TVModeSoundPlayer.Sound?
    /// Set when game steps run while on the detail page. Hero art refreshes
    /// once at drain instead of strobing through every intermediate game.
    private var detailHeroStale = false
    /// Memoized per-filter ROM counts for row 1. `count(for:)` runs per tile
    /// per render (11+ tiles × full library scan each); without this, every
    /// flight step re-scanned the whole library on the main thread. Cleared
    /// in `rebuildEntries()`, which already runs on every input change
    /// (roms, rom counts, RA state, systems).
    private var countCache: [String: Int] = [:]

    /// Games-row position per row-1 entry, keyed by `TVModeEntry.id`. Each
    /// system/category keeps its own selected game: leaving one entry and
    /// coming back resumes where the user was, and an entry visited for the
    /// first time starts at its first game instead of inheriting (or clamping
    /// onto) the neighbour's index. Without this, moving the games row and then
    /// switching entries dragged that offset into the new entry, which read as
    /// the new category having "moved left" by itself.
    private var rememberedGameByEntry: [String: UUID] = [:]
    /// `TVModeEntry.id` the current `games` array belongs to. Deferred row-1
    /// flights keep the old list in place, so this is what the outgoing entry's
    /// position is saved under when the list is finally replaced.
    private var gamesEntryID: String?

    /// True while the games row is fading in after a deferred refresh.
    /// Driven by `pulseGamesFade()`, read by `TVModeView` row 2.
    @Published var gamesDimmed = false
    /// Set when systems-row flight steps skipped their games refresh.
    /// `finishStepping` (or `flushEntryFlight`) applies it once at the end.
    private var entryGamesStale = false

    /// Brief HUD overlay shown after `cycleSortMode()` / `resetSortMode()`.
    /// `nil` when no overlay is on screen.
    @Published var sortHudLabel: String? = nil

    enum SortMode: String, CaseIterable {
        case alphabetical
        case lastPlayed
        case lastAdded
        case playtime
        case timeToBeat

        var localizationKey: String {
            switch self {
            case .alphabetical: return "tvMode.sortHUD.alphabetical"
            case .lastPlayed:    return "app.lastPlayed"
            case .lastAdded:     return "app.lastAdded"
            case .playtime:      return "app.sortByPlaytime"
            case .timeToBeat:    return "app.sortByTimeToBeat"
            }
        }
    }

    enum Page: Equatable {
        case row1      // systems row focused
        case row2      // games row focused
        case detail    // page 2: game detail
    }

    @Published private(set) var loadingDetailROM: ROM? = nil
    @Published private(set) var downloadedDetailROM: ROM? = nil

    /// Most recently-modified save slot for the currently focused game on
    /// the detail page. Used to surface a "Continue" affordance in TV-mode
    /// (mirrors the desktop `GameDetailView.mostRecentSaveSlot`/Continue
    /// button flow) and to feed `slotToLoad` into `launchSelected` when the
    /// user presses A on a game that has a save.
    @Published private(set) var mostRecentSaveSlot: SlotInfo? = nil

    private let library: ROMLibrary
    private let systemDatabase: SystemDatabaseWrapper
    private let categoryManager: CategoryManager
    private let saveStateManager = SaveStateManager()
    private let prefs = SystemPreferences.shared
    private let raService = RetroAchievementsService.shared
    private var cancellables = Set<AnyCancellable>()

    /// LibraryFilter id (e.g. "system-snes") the user was on in the main
    /// window when TV-mode was opened. Drives the initial selectedEntryIndex
    /// so TV-mode opens at the same system/filter the main window was on
    /// instead of always jumping to "All Games".
    private var initialEntryID: String?

    /// True (on cold start, where `initialEntryID` is nil) until the persisted
    /// `tvMode_lastFilter`/`tvMode_lastROM` have been successfully restored.
    /// The restore can't always complete in `init` — on a cold start the ROM
    /// library (and thus the system entries it drives) may not be loaded yet,
    /// so a persisted system filter isn't findable. This flag keeps the restore
    /// pending until the entries rebuild after the library loads.
    private var pendingColdStartRestore = false

    init(library: ROMLibrary, systemDatabase: SystemDatabaseWrapper, categoryManager: CategoryManager, initialEntryID: String? = nil) {
        self.library = library
        self.systemDatabase = systemDatabase
        self.categoryManager = categoryManager
        self.initialEntryID = initialEntryID
        self.theme = TVModeSettings.theme
        rebuildEntries()
        // Pick the same row-1 entry the main window was on, then load its
        // games and seed the selected game off the persisted ROM id.
        // `initialEntryID` (from current main window) takes priority over the
        // cross-session saved value, so opening TV-mode immediately syncs
        // the filter from the main window position.
        if let initialEntryID,
           let idx = row1Entries.firstIndex(where: { $0.id == initialEntryID }) {
            selectedEntryIndex = idx
        } else if let raw = AppSettings.getString("tvMode_lastFilter"),
                  let idx = row1Entries.firstIndex(where: { $0.id == raw }) {
            selectedEntryIndex = idx
        } else {
            // Cold start: defer the persisted-filter restore until the library
            // loads and the entries rebuild (see restoreColdStartSelectionIfNeeded).
            pendingColdStartRestore = initialEntryID == nil
        }
        recomputeGames()
        // Restore the same game the main window was on. We check both the
        // cross-session setting and the live main window reference, preferring
        // main.
        if let mainROM = AppSettings.getString("tvMode_entryROM"), let uuid = UUID(uuidString: mainROM),
           let idx = games.firstIndex(where: { $0.id == uuid }) {
            selectedGameIndex = idx
        } else if let saved = AppSettings.getString("tvMode_lastROM"), let uuid = UUID(uuidString: saved),
                  let idx = games.firstIndex(where: { $0.id == uuid }) {
            selectedGameIndex = idx
        }
        observeChanges()
        restoreColdStartSelectionIfNeeded()
        // Snapshot the initial selection so an immediate exit (without any
        // user nav) still has a valid filter+ROM pair to restore. On a cold
        // start whose persisted restore is still pending (library not loaded),
        // `selectedFilterID` is nil — writing it here would clobber the
        // persisted `tvMode_lastFilter` before the deferred restore reads it.
        // The restore calls `syncStateForMainWindow()` itself once it lands.
        if !pendingColdStartRestore {
            syncStateForMainWindow()
        }
    }

    func reloadSettings() {
        theme = TVModeSettings.theme
        rebuildEntries()
        recomputeGames()
    }

    // MARK: - Entries

    var selectedEntry: TVModeEntry? {
        guard row1Entries.indices.contains(selectedEntryIndex) else { return nil }
        return row1Entries[selectedEntryIndex]
    }

    /// Games shown by the hero panel and the curved row. Search temporarily
    /// replaces the normal collection with its matching games.
    var displayedGames: [ROM] {
        searchResults ?? games
    }

    var selectedGame: ROM? {
        let games = displayedGames
        guard games.indices.contains(selectedGameIndex) else { return nil }
        return games[selectedGameIndex]
    }

    /// Identifier of the currently selected row-1 entry (the system or smart
    /// filter TV-mode is showing). Mirrors `LibraryFilter.id` so the value is
    /// interchangeable with ContentView's `selectedFilter.id` — used to keep
    /// the two surfaces in sync (see `syncStateForMainWindow()`).
    var selectedFilterID: String? {
        selectedEntry?.filter.id
    }

    /// UUID string of the currently selected game. May differ from the
    /// equivalent position in the main view because filters and sort orders
    /// can change between modes — readers look up the ROM directly.
    var selectedRomID: String? {
        selectedGame?.id.uuidString
    }

    func selectEntryByOffset(_ delta: Int) {
        guard !row1Entries.isEmpty else { return }
        if abs(delta) == 1 {
            if unitStepEntry(delta, duration: 0.22) {
                TVModeSoundPlayer.shared.play(.moveSystem)
            }
        } else {
            TVPerfTrace.log("flight-entry delta=\(delta)")
            entryFlightSound = abs(delta) >= 10 ? .page10 : .page5
            entryPending += delta
            startStepper()
        }
    }

    func selectGameByOffset(_ delta: Int) {
        guard !displayedGames.isEmpty else { return }
        if abs(delta) == 1 {
            if unitStepGame(delta, duration: 0.22, deferHero: false) {
                TVModeSoundPlayer.shared.play(.moveGame)
            }
        } else {
            TVPerfTrace.log("flight-game delta=\(delta)")
            gameFlightSound = abs(delta) >= 10 ? .page10 : .page5
            gamePending += delta
            startStepper()
        }
    }

    /// One single-slot step on the systems row. The only place
    /// `selectedEntryIndex` moves for animated navigation. When `deferGames`
    /// is set (fast-move flight steps), the games list refresh waits for the
    /// drain instead of churning through every intermediate system.
    /// Returns whether the selection actually moved (rail ends clamp).
    @discardableResult
    private func unitStepEntry(_ dir: Int, duration: Double, linear: Bool = false, deferGames: Bool = false) -> Bool {
        guard !row1Entries.isEmpty else { return false }
        let count = row1Entries.count
        // The systems rail is a vertical list, not a carousel: clamp at the
        // ends instead of wrapping. Wrapping made the rail slide the whole
        // list from the last system back to the first, which reads as a glitch
        // in a vertical layout.
        let newIndex = min(max(selectedEntryIndex + dir, 0), count - 1)
        guard newIndex != selectedEntryIndex else { return false }
        clearSearchResults()
        let stepAnimation: Animation = linear ? .linear(duration: duration) : .easeOut(duration: duration)
        withAnimation(stepAnimation) {
            entryMove = RowMove(delta: dir, seq: entryMove.seq + 1, duration: duration, linear: linear)
            selectedEntryIndex = newIndex
            if deferGames {
                entryGamesStale = true
            } else {
                recomputeGames()
                selectedGameIndex = games.isEmpty ? 0 : min(selectedGameIndex, games.count - 1)
                if entryPending == 0 { syncStateForMainWindow() }
            }
        }
        return true
    }

    /// One single-slot step on the games row. When `deferHero` is set (fast
    /// moves on the detail page), the hero art refresh waits for the drain
    /// instead of strobing through every intermediate game.
    /// Returns whether the selection actually moved.
    @discardableResult
    private func unitStepGame(_ dir: Int, duration: Double, linear: Bool = false, deferHero: Bool) -> Bool {
        let games = displayedGames
        guard !games.isEmpty else { return false }
        let count = games.count
        let newIndex = (((selectedGameIndex + dir) % count) + count) % count
        guard newIndex != selectedGameIndex else { return false }
        if deferHero && page == .detail { detailHeroStale = true }

        if page == .detail {
            // The row sits behind the hero there, blurred by `18 * scale` and
            // dimmed to 25%, so its slide is invisible. Animating it anyway
            // re-rasterizes that full-screen blur on every frame of the slide
            // (and keeps doing it across chained fast-move steps), which is
            // what made stepping between games on the detail page feel slow.
            // Leave `seq` untouched so `CurvedRowLayout` snaps to the new slot.
            gameMove.delta = dir
            selectedGameIndex = newIndex
            if gamePending == 0 { syncStateForMainWindow() }
            return true
        }

        let stepAnimation: Animation = linear ? .linear(duration: duration) : .easeOut(duration: duration)
        withAnimation(stepAnimation) {
            gameMove = RowMove(delta: dir, seq: gameMove.seq + 1, duration: duration, linear: linear)
            selectedGameIndex = newIndex
            if gamePending == 0 { syncStateForMainWindow() }
        }
        return true
    }

    // MARK: - Fast-move stepper

    /// Fast moves (L1/R1 = ±5, L2/R2 = ±10) run as a rapid chain of unit
    /// steps, one slot per ~60ms tick, instead of one N-slot transaction.
    /// Each step re-runs the row body at an intermediate slot, so every icon
    /// passing through center grows big and shrinks leaving it (carousel).
    /// New presses simply add to the pending counters, so mashing stays
    /// smooth and opposite presses cancel out instead of queuing stale jumps.
    private func startStepper() {
        guard !stepperRunning else { return }
        stepperRunning = true
        Task { @MainActor [weak self] in
            while let self, self.entryPending != 0 || self.gamePending != 0 {
                self.consumeStepTick()
                try? await Task.sleep(nanoseconds: 60_000_000)
            }
            self?.finishStepping()
        }
    }

    private func consumeStepTick() {
        TVPerfTrace.log("tick e=\(entryPending) g=\(gamePending)")
        if entryPending != 0 {
            let dir = entryPending > 0 ? 1 : -1
            entryPending -= dir
            // 0.12s animation on a 60ms tick: consecutive steps always
            // overlap, so velocity never drops to zero between steps. A
            // shorter duration left dead gaps on slower ticks (staccato).
            let moved = unitStepEntry(dir, duration: 0.12, linear: true, deferGames: true)
            if moved, let sound = entryFlightSound {
                entryFlightSound = nil
                TVModeSoundPlayer.shared.play(sound)
            }
        }
        if gamePending != 0 {
            let dir = gamePending > 0 ? 1 : -1
            gamePending -= dir
            let moved = unitStepGame(dir, duration: 0.12, linear: true, deferHero: true)
            if moved, let sound = gameFlightSound {
                gameFlightSound = nil
                TVModeSoundPlayer.shared.play(sound)
            }
        }
    }

    private func finishStepping() {
        stepperRunning = false
        // A flight that never moved (clamped at a rail end) stays silent.
        entryFlightSound = nil
        gameFlightSound = nil
        TVPerfTrace.log("drain")
        TVPerfTrace.flush()
        if detailHeroStale {
            detailHeroStale = false
            if page == .detail, let rom = selectedGame {
                loadingDetailROM = rom
                downloadedDetailROM = rom
                refreshMostRecentSaveSlot(for: rom)
            }
        }
        if entryGamesStale {
            entryGamesStale = false
            recomputeGames()
            selectedGameIndex = games.isEmpty ? 0 : min(selectedGameIndex, games.count - 1)
            pulseGamesFade()
        }
        syncStateForMainWindow()
        // Lost-wakeup guard: a move enqueued after the loop's last check
        // would otherwise sit unstarted (all MainActor-serial, safe).
        if entryPending != 0 || gamePending != 0 { startStepper() }
    }

    /// Fades the games row in for the final system of a flight. The content
    /// swap and the dim land in one transaction (old content crossfades out),
    /// then the async flip fades the new content in over 0.25s.
    private func pulseGamesFade() {
        gamesDimmed = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 50_000_000)
            self?.gamesDimmed = false
        }
    }

    /// Applies a still-deferred games refresh immediately. Used when leaving
    /// the systems row mid-flight (Down) so row 2 never shows a stale system.
    private func flushEntryFlight(fade: Bool) {
        guard entryPending != 0 || entryGamesStale else { return }
        entryPending = 0
        entryGamesStale = false
        recomputeGames()
        selectedGameIndex = games.isEmpty ? 0 : min(selectedGameIndex, games.count - 1)
        if fade { pulseGamesFade() }
    }

    func moveDownFromRow1() {
        flushEntryFlight(fade: true)
        let games = displayedGames
        if games.isEmpty { return }
        page = .row2
        TVModeSoundPlayer.shared.play(.select)
        if !games.indices.contains(selectedGameIndex) { selectedGameIndex = 0 }
        syncStateForMainWindow()
    }

    func enterDetail() {
        guard let rom = selectedGame else { return }
        loadingDetailROM = rom
        downloadedDetailROM = rom
        page = .detail
        TVModeSoundPlayer.shared.play(.select)
        refreshMostRecentSaveSlot(for: rom)
    }

    /// Move to a neighbouring game while already on the detail page. Updates
    /// the hero ROM so the next frame reflects the newly-selected game. Art
    /// (boxart/title/snaps) is downloaded by the detail view's own `loadArt`
    /// (keyed off `rom.id`), not here — see `TVModeGameDetailView`.
    func shiftDetailGame(by delta: Int) {
        let games = displayedGames
        guard page == .detail, !games.isEmpty else { return }
        if abs(delta) == 1 {
            let count = games.count
            let newIndex = (((selectedGameIndex + delta) % count) + count) % count
            guard newIndex != selectedGameIndex,
                  games.indices.contains(newIndex) else { return }
            let rom = games[newIndex]
            if unitStepGame(delta, duration: 0.22, deferHero: false) {
                TVModeSoundPlayer.shared.play(.moveGame)
            }
            loadingDetailROM = rom
            downloadedDetailROM = rom
            refreshMostRecentSaveSlot(for: rom)
        } else {
            // Fast sweep: steps drain one slot per tick; the hero art
            // refreshes once at the drain (see `finishStepping`).
            TVPerfTrace.log("flight-detail delta=\(delta)")
            gamePending += delta
            startStepper()
        }
    }

    /// Replaces the displayed game list with search results. The normal
    /// row-1 collection stays unchanged and can be restored later.
    func setSearchResults(_ results: [ROM], selectedIndex: Int? = nil) {
        let selectedID = selectedGame?.id
        searchResults = results

        if let selectedIndex, results.indices.contains(selectedIndex) {
            self.selectedGameIndex = selectedIndex
        } else if let selectedID, let index = results.firstIndex(where: { $0.id == selectedID }) {
            selectedGameIndex = index
        } else {
            selectedGameIndex = 0
        }
    }

    /// Restores the normal row-1 collection after search.
    func clearSearchResults() {
        let selectedID = selectedGame?.id
        searchResults = nil
        if let selectedID, let index = games.firstIndex(where: { $0.id == selectedID }) {
            selectedGameIndex = index
        } else {
            selectedGameIndex = games.isEmpty ? 0 : min(selectedGameIndex, games.count - 1)
        }
    }

    /// Selects a game from the current collection and opens its detail page.
    /// TV Mode search uses this path when the user chooses a result.
    func focusGame(_ rom: ROM) {
        let games = displayedGames
        guard let index = games.firstIndex(where: { $0.id == rom.id }) else { return }
        selectedGameIndex = index
        loadingDetailROM = rom
        downloadedDetailROM = rom
        page = .detail
        TVModeSoundPlayer.shared.play(.select)
        refreshMostRecentSaveSlot(for: rom)
        syncStateForMainWindow()
    }

    func exitDetail() {
        page = .row2
        TVModeSoundPlayer.shared.play(.cancel)
        downloadedDetailROM = nil
        loadingDetailROM = nil
        mostRecentSaveSlot = nil
    }

    func exitRow2() {
        page = .row1
        TVModeSoundPlayer.shared.play(.cancel)
    }

    // MARK: - Launch

    /// Launches the currently selected game forcing fullscreen.
    ///
    /// Mirrors `LibraryGridView.launchGame`: resolves the core via the
    /// centralized `CoreManager.resolveCoreID` helper (which honors the user's
    /// per-system preferred core, e.g. picodrive over the SMS default
    /// genesis_plus_gx) and requests a core download when the resolved core
    /// isn't installed yet. Without this, TV-mode silently ignored the
    /// preferred-core setting and bypassed the core-download sheet, so the
    /// runner hit "Core dylib not found" for systems whose default core wasn't
    /// on disk — even when an alternative core the user had installed could
    /// have run the game.
    ///
    /// Auto-fullscreen is set globally on TV-mode entry (handled by
    /// `TVModeSettingsManager.enter()`), so we don't toggle it here ourselves.
    /// The controller's `init` reads the global at construction time, ensuring
    /// both direct launches and post-core-download launches go fullscreen.
    ///
    /// - Parameters:
    ///   - slotToLoad: Optional save slot to load on start. `nil` launches the
    ///     game fresh (or honors the global `saveState_autoLoadOnStart`
    ///     setting, which the runner window handles on its own). Passing a slot
    ///     mirrors the desktop "Continue" button so TV-mode users can resume
    ///     previous play without having to dig into the save-state picker.
    ///   - progressiveVersion: Optional progressive slot version to load. Only
    ///     used together with `slotToLoad` — `SaveStateManager` walks the
    ///     progressive versions to find the newest one and surfaces it via
    ///     `mostRecentSaveSlot`, so the caller can pass that version straight
    ///     through to `GameLauncher` for an exact restore.
    ///   - disableAutoLoad: When `true`, the runner's `effectiveShouldAutoLoad`
    ///     gate returns `false` for this launch only — used by the "Y — Play
    ///     from start" affordance to skip auto-load even when the user has
    ///     `saveState_autoLoadOnStart` enabled. Default `false` keeps every
    ///     other caller's behaviour unchanged.
    func launchSelected(slotToLoad: Int? = nil, progressiveVersion: Int? = nil, disableAutoLoad: Bool = false) async {
        // Confirm blip for every launch path (A on the rail, A/Y on the
        // detail page). Plays before the guards so a press that only opens
        // the core-download sheet still gets its feedback.
        TVModeSoundPlayer.shared.play(.select)
        guard let rom = (page == .detail ? downloadedDetailROM : selectedGame) ?? selectedGame else { return }
        guard let systemID = rom.systemID,
              let system = SystemDatabase.system(forID: systemID) else { return }

        let coreManager = CoreManager.shared
        let coreID = coreManager.resolveCoreID(for: rom, system: system)
        guard !coreID.isEmpty else { return }

        if !coreManager.isInstalled(coreID: coreID) {
            coreManager.requestCoreDownload(
                for: coreID,
                systemID: systemID,
                romID: rom.id,
                slotToLoad: slotToLoad
            )
            return
        }

        await GameLauncher.shared.launchGame(
            rom: rom,
            coreID: coreID,
            slotToLoad: slotToLoad,
            progressiveVersion: progressiveVersion,
            disableAutoLoadOnStart: disableAutoLoad,
            library: library
        )
    }

    // MARK: - Internal

    /// Primary action on the games rail (A). Resolves the most recent save
    /// slot first so the button behaves like the detail page's Continue when a
    /// save exists, without forcing the user through the detail page.
    func launchFromRail() async {
        guard page != .detail, let rom = selectedGame else { return }
        refreshMostRecentSaveSlot(for: rom)
        let slot = mostRecentSaveSlot
        await launchSelected(slotToLoad: slot?.id, progressiveVersion: slot?.progressiveVersion)
    }

    private func observeChanges() {
        library.$roms
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildEntries()
                self?.recomputeGames()
                self?.restoreColdStartSelectionIfNeeded()
            }
            .store(in: &cancellables)

        library.$romCounts
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildEntries()
                self?.recomputeGames()
                self?.restoreColdStartSelectionIfNeeded()
            }
            .store(in: &cancellables)

        raService.$isEnabled
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.rebuildEntries() }
            .store(in: &cancellables)

        categoryManager.$categories
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildEntries()
                self?.recomputeGames()
            }
            .store(in: &cancellables)
    }

    /// Retries the persisted cold-start filter+ROM restore once the library
    /// has loaded and the system entries exist. No-op once it has applied.
    private func restoreColdStartSelectionIfNeeded() {
        guard pendingColdStartRestore else { return }
        guard let raw = AppSettings.getString("tvMode_lastFilter"),
              let idx = row1Entries.firstIndex(where: { $0.id == raw }) else { return }
        selectedEntryIndex = idx
        recomputeGames()
        if let saved = AppSettings.getString("tvMode_lastROM"),
           let uuid = UUID(uuidString: saved),
           let gIdx = games.firstIndex(where: { $0.id == uuid }) {
            selectedGameIndex = gIdx
        }
        pendingColdStartRestore = false
        syncStateForMainWindow()
    }

    /// Called from the View's `.onChange(of: systemDatabase.systems)` because
    /// `@Observable` classes don't expose Combine publishers for property
    /// changes.
    func handleExternalSystemsChange() {
        rebuildEntries()
        recomputeGames()
        restoreColdStartSelectionIfNeeded()
    }

    private func rebuildEntries() {
        countCache.removeAll()
        var entries: [TVModeEntry] = []
        for smart in TVModeSettings.shownSmartEntries {
            if count(for: smart.filter) > 0 {
                entries.append(TVModeEntry(filter: smart.filter))
            }
        }
        // User-created categories sit between the smart collections and the
        // systems, matching the main sidebar's order. Empty categories are
        // skipped for the same reason empty systems are: TV mode has no
        // sidebar to browse, and an entry with no games leads nowhere.
        for category in categoryManager.categories {
            let filter = LibraryFilter.category(category.id)
            guard count(for: filter) > 0 else { continue }
            entries.append(
                TVModeEntry(
                    filter: filter,
                    category: category
                )
            )
        }
        if TVModeSettings.showSystems {
            let displayIDs = Set(library.romCounts.keys)
            let display: [(SystemInfo, [String])] = systemDatabase.systemsForDisplay.compactMap { sys in
                let internalIDs = systemDatabase.allInternalIDs(forDisplayID: sys.id)
                let total = internalIDs.reduce(0) { $0 + (displayIDs.contains($1) ? library.romCounts[$1] ?? 0 : 0) }
                return total > 0 ? (sys, internalIDs) : nil
            }
            .sorted { $0.0.sidebarDisplayName.localizedCaseInsensitiveCompare($1.0.sidebarDisplayName) == .orderedAscending }
            for (sys, _) in display {
                entries.append(TVModeEntry(filter: .system(sys)))
            }
        }
        let previousEntryID = row1Entries.indices.contains(selectedEntryIndex)
            ? row1Entries[selectedEntryIndex].id
            : nil
        row1Entries = entries

        if let initialEntryID,
           let index = entries.firstIndex(where: { $0.id == initialEntryID }) {
            // Restore the same filter the main window was on when the
            // user opened TV mode. This is a one-shot seed: consume it
            // so subsequent rebuilds (triggered by library.roms publishes
            // from markPlayed at launch / recordPlaySession at exit) do not
            // snap the user's row-1 navigation back to the entry they
            // opened TV mode on.
            selectedEntryIndex = index
            self.initialEntryID = nil
        } else if let previousEntryID,
                  let index = entries.firstIndex(where: { $0.id == previousEntryID }) {
            // A background scan/refresh can add or drop entries. Keep the
            // user on the same system by identity: holding the old index
            // silently jumped the rail to whatever entry now sat there.
            selectedEntryIndex = index
        } else if selectedEntryIndex >= entries.count {
            selectedEntryIndex = max(0, entries.count - 1)
        }
    }

    private func recomputeGames() {
        let selectedSearchID = searchResults == nil ? nil : selectedGame?.id

        // Save the outgoing entry's position under its own id before the list
        // is replaced. Search results use a separate index, so they must not
        // overwrite the normal collection's remembered position.
        if searchResults == nil, let gamesEntryID, games.indices.contains(selectedGameIndex) {
            rememberedGameByEntry[gamesEntryID] = games[selectedGameIndex].id
        }
        guard let entry = selectedEntry else {
            games = []
            selectedGameIndex = 0
            gamesEntryID = nil
            return
        }
        let roms: [ROM]
        switch entry.filter {
        case .all:
            roms = library.roms.filter { !$0.isHidden }
        case .favorites:
            roms = library.roms.filter { $0.isFavorite && !$0.isHidden }
        case .recent:
            // "Recent" entry filters to games that have been played; the
            // sort mode decides ordering (defaulting to last-played).
            roms = library.roms.filter { $0.lastPlayed != nil && !$0.isHidden }
        case .lastAdded:
            // "Last Added" entry shows all games (regardless of sort mode);
            // the sort mode decides ordering (defaulting to last-added).
            roms = library.roms.filter { !$0.isHidden }
        case .system(let sys):
            let internalIDs = Set(systemDatabase.allInternalIDs(forDisplayID: sys.id))
            var filtered = library.roms.filter { internalIDs.contains($0.systemID ?? "") && !$0.isHidden }
            if sys.id == "mame" {
                filtered = filtered.filter { rom in rom.mameRomType == "game" || rom.mameRomType == nil }
            }
            roms = filtered
        case .retroAchievements:
            roms = library.roms.filter { $0.raMatchStatus == "matched" && !$0.isHidden }
        case .hidden:
            roms = library.roms.filter { $0.isHidden }
        case .mameNonGames:
            roms = library.roms.filter { $0.systemID == "mame" && $0.mameRomType != "game" }
        case .category(let id):
            roms = categoryManager
                .gamesInCategory(categoryID: id, fromROMs: library.roms)
                .filter { !$0.isHidden }
        }
        games = applySort(roms)
        if let searchResults {
            // Search keeps its own result list. A background library refresh
            // must not move the selected search result to another position.
            if let selectedSearchID,
               let index = searchResults.firstIndex(where: { $0.id == selectedSearchID }) {
                selectedGameIndex = index
            } else {
                selectedGameIndex = searchResults.isEmpty ? 0 : min(selectedGameIndex, searchResults.count - 1)
            }
            gamesEntryID = entry.id
            return
        }
        if entry.id != gamesEntryID {
            // Different entry: resume that entry's own position. A clamped
            // carry-over index is never used here, so a new entry starts at its
            // first game instead of somewhere in the middle.
            if let savedID = rememberedGameByEntry[entry.id],
               let idx = games.firstIndex(where: { $0.id == savedID }) {
                selectedGameIndex = idx
            } else {
                selectedGameIndex = 0
            }
        } else if let savedID = rememberedGameByEntry[entry.id],
                  let idx = games.firstIndex(where: { $0.id == savedID }) {
            // Same entry, refreshed list: a background scan can insert or
            // remove games, which shifted the index onto a different game.
            // Follow the selected game by identity.
            selectedGameIndex = idx
        } else if selectedGameIndex >= games.count {
            selectedGameIndex = max(0, games.count - 1)
        }
        // Keep the saved game in step with in-place refreshes (library
        // publishes, sort changes, clamps) for the entry currently shown.
        if games.indices.contains(selectedGameIndex) {
            rememberedGameByEntry[entry.id] = games[selectedGameIndex].id
        }
        gamesEntryID = entry.id
    }

    /// Sorts `roms` per the current `sortMode`. The `.recent` entry always
    /// sorts by last-played (its whole point), `.lastAdded` always by
    /// date-added. Other entries follow `sortMode`.
    private func applySort(_ roms: [ROM]) -> [ROM] {
        guard let entry = selectedEntry else { return roms }
        switch entry.filter {
        case .recent:    return roms.sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }
        case .lastAdded: return roms.sorted { $0.dateAdded > $1.dateAdded }
        default: break
        }
        switch sortMode {
        case .alphabetical:
            return roms.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        case .lastPlayed:
            return roms.sorted { a, b in
                switch (a.lastPlayed, b.lastPlayed) {
                case (nil, nil): return a.displayName.localizedCaseInsensitiveCompare(b.displayName) == .orderedAscending
                case (_, nil):   return true
                case (nil, _):   return false
                case let (dA, dB): return dA! > dB!
                }
            }
        case .lastAdded:
            return roms.sorted { $0.dateAdded > $1.dateAdded }
        case .playtime:
            return roms.sorted { a, b in
                if a.totalPlaytimeSeconds != b.totalPlaytimeSeconds {
                    return a.totalPlaytimeSeconds > b.totalPlaytimeSeconds
                }
                return a.displayName.localizedCaseInsensitiveCompare(b.displayName) == .orderedAscending
            }
        case .timeToBeat:
            return roms.sorted { a, b in
                let aHours = a.metadata?.hltbMainStoryHours ?? 0
                let bHours = b.metadata?.hltbMainStoryHours ?? 0
                let aHasData = a.metadata?.hltbMainStoryHours != nil && a.metadata!.hltbMainStoryHours! > 0
                let bHasData = b.metadata?.hltbMainStoryHours != nil && b.metadata!.hltbMainStoryHours! > 0
                if aHasData != bHasData { return aHasData }
                if aHours != bHours { return aHours > bHours }
                return a.displayName.localizedCaseInsensitiveCompare(b.displayName) == .orderedAscending
            }
        }
    }

    /// Rotates `sortMode` through alphabetical → lastPlayed → lastAdded →
    /// alphabetical → …, applies it to the games row, and flashes the HUD.
    func cycleSortMode() {
        let all = SortMode.allCases
        guard let idx = all.firstIndex(of: sortMode) else { sortMode = .alphabetical; return }
        sortMode = all[(idx + 1) % all.count]
        recomputeGames()
        flashSortHud()
    }

    /// Resets `sortMode` to alphabetical and re-applies the row.
    func resetSortMode() {
        guard sortMode != .alphabetical else { flashSortHud(); return }
        sortMode = .alphabetical
        recomputeGames()
        flashSortHud()
    }

    /// Surfaces the `sortHudLabel` for ~1.6 s — long enough for the user to
    /// read the new mode without disowning the row. The auto-hide is one-time
    /// per cycle (cancel-and-replace: rapid R3 presses refresh the timer).
    private var sortHudWorkItem: DispatchWorkItem?
    private func flashSortHud() {
        TVModeSoundPlayer.shared.play(.moveGame)
        let loc = LocalizationManager.shared
        sortHudLabel = loc.localized(sortMode.localizationKey)
        sortHudWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.sortHudLabel = nil }
        sortHudWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    /// Mirrors the current selection out to AppSettings so the main window
    /// can resume from the same system/filter and game the user was on when
    /// TV-mode exits (and conversely, know what is being entered with).
    /// Cheap (a couple of dictionary writes) — called on every nav action.
    func syncStateForMainWindow() {
        // A search result can be outside the active row-1 collection. Do not
        // persist it as the main window's selected game for that collection.
        guard searchResults == nil else { return }

        AppSettings.setString("tvMode_lastFilter", value: selectedFilterID)
        AppSettings.setString("tvMode_lastROM", value: selectedRomID)
        // Also write the canonical main-window key so any code path that
        // reads `lastSelectedFilter` (ContentView's `.onAppear`, future
        // restore flows) sees the same value. Removes the asymmetry where
        // the main-window value diverged from the TV-mode snapshot.
        AppSettings.setString("lastSelectedFilter", value: selectedFilterID)
    }

    /// Restores `selectedGameIndex` from a previously persisted ROM UUID
    /// (saved by an earlier session of TV-mode or by the main window's
    /// auto-save on every change). Returns true if a match was found and
    /// applied. Safe to call multiple times — last write wins.
    @discardableResult
    func restoreLastROM() -> Bool {
        guard let raw = AppSettings.getString("tvMode_lastROM"),
              let uuid = UUID(uuidString: raw) else { return false }
        if let idx = games.firstIndex(where: { $0.id == uuid }) {
            selectedGameIndex = idx
            return true
        }
        return false
    }

    /// Restores `selectedEntryIndex` from a previously persisted filter id.
    /// Called after `rebuildEntries()` so entries are populated first.
    @discardableResult
    func restoreLastFilter() -> Bool {
        guard let raw = AppSettings.getString("tvMode_lastFilter") else { return false }
        if let idx = row1Entries.firstIndex(where: { $0.id == raw }) {
            selectedEntryIndex = idx
            return true
        }
        return false
    }

    /// Convenience: restore both filter and ROM in the right order. Filter
    /// must be restored before `recomputeGames()` runs so the games list
    /// contains the ROM we're trying to match.
    func restoreStateFromMainWindow() {
        restoreLastFilter()
        recomputeGames()
        restoreLastROM()
    }

    func count(for filter: LibraryFilter) -> Int {
        let key = filter.id
        if let cached = countCache[key] { return cached }
        let value: Int = TVPerfTrace.time("count", thresholdMs: 3) {
            switch filter {
            case .all: return library.roms.filter { !$0.isHidden }.count
            case .favorites: return library.roms.filter { $0.isFavorite && !$0.isHidden }.count
            case .recent: return library.roms.filter { $0.lastPlayed != nil && !$0.isHidden }.count
            case .lastAdded: return library.roms.filter { !$0.isHidden }.count
            case .retroAchievements: return raService.isEnabled ? library.roms.filter { $0.raMatchStatus == "matched" }.count : 0
            case .hidden: return library.roms.filter { $0.isHidden }.count
            case .mameNonGames: return library.roms.filter { $0.systemID == "mame" && $0.mameRomType != "game" }.count
            case .system(let sys):
                let internalIDs = Set(systemDatabase.allInternalIDs(forDisplayID: sys.id))
                return library.roms.filter { internalIDs.contains($0.systemID ?? "") && !$0.isHidden }.count
            case .category(let id):
                return categoryManager
                    .gamesInCategory(categoryID: id, fromROMs: library.roms)
                    .filter { !$0.isHidden }
                    .count
            }
        }
        countCache[key] = value
        return value
    }

    /// Recomputes `mostRecentSaveSlot` for the given ROM so the detail view
    /// can surface a "Continue" affordance. Reads merge the stable save-state
    /// key with legacy keys, so pre-migration saves stay visible.
    /// Hard-core gate isn't checked here because this only displays whether a
    /// save file exists; the load attempt itself is gated by `HardcoreModeManager`
    /// at launch time.
    private func refreshMostRecentSaveSlot(for rom: ROM) {
        let candidates = rom.stateKeyCandidates
        let systemID = rom.systemID ?? ""
        mostRecentSaveSlot = saveStateManager.mergedMostRecentSaveState(primaryKey: candidates.primary, fallbackKeys: candidates.fallbacks, systemID: systemID)
    }
}
