import Foundation
import GameController
import Combine
import SwiftUI
import AppKit

enum GamepadNavZone: Int, CaseIterable {
    case sidebar = 0
    case content = 1
    case gameToolbar = 2

    var isLibraryZone: Bool {
        switch self {
        case .sidebar, .content: return true
        case .gameToolbar: return false
        }
    }
}

@MainActor
final class GamepadNavigationManager: ObservableObject {
    static let shared = GamepadNavigationManager()

    @Published var activeZone: GamepadNavZone = .sidebar
    @Published var sidebarIndex: Int = 0
    @Published var contentIndex: Int = 0
    @Published var gameToolbarIndex: Int = 0
    @Published var isGamepadActive: Bool = false

    /// True while the gamepad toolbar overlay is open. The runner checks this
    /// to ignore controller input so presses aren't double-handled by the game
    /// while the user is navigating the toolbar from the couch.
    /// Read by gamepad value handlers that fire off the main thread; written
    /// only from the main thread. Matches `isRewindingStorage` in BaseRunner.
    nonisolated(unsafe) var isGamepadToolbarActive: Bool = false
    /// Suppresses game inputs for a short time after the toolbar closes.
    /// The close press (B) is event-driven while close itself is poll-driven,
    /// so the press can reach the runner after the flag clears and leak into
    /// the game. Compared as `CACurrentMediaTime() < value`.
    /// Same threading contract as `isGamepadToolbarActive` above.
    nonisolated(unsafe) var suppressGameInputsUntil: Double = 0
    /// Physical buttons of the current Show-Toolbar combo binding. Game input
    /// paths swallow the second half when it lands while the partner is down
    /// so the combo never leaks to the core. Refreshed every poll tick so
    /// settings changes apply. Plain (non-combo) bindings are not watched.
    /// Type-level (not instance) so off-main input paths can read it without
    /// touching the main-actor-isolated `shared` instance.
    nonisolated(unsafe) static var toolbarComboMembers = Set<GamepadNavButton>()

    /// Physical GC element to nav-button identity for combo members only.
    /// Returns nil for sticks, dpad, triggers and all other elements.
    nonisolated static func toolbarMember(for element: GCControllerElement, pad: GCExtendedGamepad) -> GamepadNavButton? {
        if element === (pad.buttonMenu as GCControllerElement) { return .start }
        if let options = pad.buttonOptions, element === (options as GCControllerElement) { return .select }
        if let l3 = pad.leftThumbstickButton, element === (l3 as GCControllerElement) { return .l3 }
        if let r3 = pad.rightThumbstickButton, element === (r3 as GCControllerElement) { return .r3 }
        return nil
    }

    /// The other half of a toolbar combo, if any.
    nonisolated static func comboPartner(of member: GamepadNavButton) -> GamepadNavButton? {
        switch member {
        case .start: return .select
        case .select: return .start
        case .l3: return .r3
        case .r3: return .l3
        default: return nil
        }
    }

    /// True when the combo partner of `member` is physically down on `pad`.
    nonisolated static func isComboPartnerDown(_ member: GamepadNavButton, pad: GCExtendedGamepad) -> Bool {
        switch member {
        case .start: return pad.buttonOptions?.isPressed == true
        case .select: return pad.buttonMenu.isPressed
        case .l3: return pad.rightThumbstickButton?.isPressed == true
        case .r3: return pad.leftThumbstickButton?.isPressed == true
        default: return false
        }
    }
    @Published var scrollAnchorIndex: Int = 0

    var suppressLeftStickInToolbar: Bool = false

    var sidebarItemCount: Int = 0
    var contentItemCount: Int = 0
    var gameToolbarItemCount: Int = 0
    var columnCount: Int = 4

    var savedSidebarIndex: Int = 0
    var savedContentIndex: Int = 0
    var savedGameToolbarIndex: Int = 0

    private var pollTimer: Timer?
    private var lastLoggedButtons: Set<GamepadNavButton> = []
    private var lastRepeatTime: [GamepadNavButton: Double] = [:]
    /// Number of times a direction button has auto-repeated during the current
    /// press. Used to look up the next interval from `repeatSchedule`. Reset to
    /// zero when the button is released.
    private var repeatCount: [GamepadNavButton: Int] = [:]
    private var pressedButtons: Set<GamepadNavButton> = []
    private var lastPressTime: [GamepadNavButton: Double] = [:]
    private static let deadZone: Float = 0.5
    private static let pollInterval: Double = 1.0 / 30.0

    /// Schedules for direction-button auto-repeat. The user holds the stick or
    /// d-pad and the first N presses are spaced generously; later presses
    /// accelerate so long traverses feel quick without the initial direction
    /// tap being misread as multiple presses. The unit is seconds.
    ///
    /// Each entry is the delay **to the next fire**, indexed by the count of
    /// fires already produced for the current press. Users typically spec the
    /// gaps between the 1st–2nd, 2nd–3rd, etc. events; we model that exactly:
    /// after the 1st fire use `schedule[0]`, after the 2nd use `schedule[1]`,
    /// …and anything beyond the tail uses the final rate.
    private static let repeatSchedule: [Double] = [
        0.75, 0.75,       // 1→2, 2→3
        0.50, 0.50, 0.50, // 3→4, 4→5, 5→6
        0.25, 0.25, 0.25, 0.25, 0.25, // 6→11
        // Tail: 11th fire and onward reuse the final entry.
    ]

    private static func repeatDelay(afterFires count: Int) -> Double {
        guard !repeatSchedule.isEmpty else { return 0.12 }
        let scheduled = repeatSchedule[min(max(count, 0), repeatSchedule.count - 1)]
        // Past the tail, reuse the final (fastest) rate so further presses
        // keep accelerating indefinitely.
        if count >= repeatSchedule.count { return repeatSchedule.last ?? scheduled }
        return scheduled
    }
    /// Physical directional inputs (d-pad and analog stick axes). Each of these
    /// represents a single intent ("go left") that must map to at most one
    /// `GamepadNavAction` per tick — see `processActions`.
    private static let directionButtons: Set<GamepadNavButton> = [
        .dpadUp, .dpadDown, .dpadLeft, .dpadRight,
        .leftStickUp, .leftStickDown, .leftStickLeft, .leftStickRight,
        .rightStickUp, .rightStickDown, .rightStickLeft, .rightStickRight,
    ]
    /// Max time between the two constituent button presses for a combo (L3+R3,
    /// Start+Select) to count as a simultaneous press. Polling runs at 30 Hz, so
    /// two buttons pressed a few ms apart would otherwise land in different
    /// frames and never register as a combo.
    private static let comboWindow: Double = 0.18

    private var cancellables = Set<AnyCancellable>()

    private init() {
        observeAppActivation()
    }

    deinit {
        pollTimer?.invalidate()
    }

    private func observeAppActivation() {
        // Polling stays alive for the lifetime of the app process; the per-tick
        // `NSApp.isActive` / key-window checks inside `poll()` gate every
        // action except the toolbar-rescue branch (which needs to run while
        // another app is frontmost so L3+R3 / Start+Select can bring the game
        // window forward). Tearing the timer down on resign-active used to
        // drop that combo because no poll tick ever fired while unfocused.
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.startPolling()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                if NSApp.isActive {
                    self?.startPolling()
                }
            }
            .store(in: &cancellables)
    }

    func startPolling() {
        guard pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                self?.poll()
            }
        }
    }

    func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
        pressedButtons = []
        lastRepeatTime = [:]
        repeatCount = [:]
        lastPressTime = [:]
        isGamepadActive = false
    }

    /// Clears transient poll state and marks the gamepad idle, used when nav is
    /// suppressed (e.g. a game is running or no window is focused) so that no
    /// stale presses or repeat timers carry over once nav resumes.
    private func resetNavState() {
        if isGamepadActive { isGamepadActive = false }
        pressedButtons = []
        lastRepeatTime = [:]
        repeatCount = [:]
        lastPressTime = [:]
        lastLoggedButtons = []
    }

    func focusZone(_ zone: GamepadNavZone) {
        saveCurrentZoneIndex()
        activeZone = zone
        switch zone {
        case .sidebar:
            sidebarIndex = min(savedSidebarIndex, max(0, sidebarItemCount - 1))
        case .content:
            contentIndex = min(savedContentIndex, max(0, contentItemCount - 1))
        case .gameToolbar:
            gameToolbarIndex = min(savedGameToolbarIndex, max(0, gameToolbarItemCount - 1))
        }
    }

    func focusNextZone() {
        saveCurrentZoneIndex()
        switch activeZone {
        case .sidebar:
            if contentItemCount > 0 {
                activeZone = .content
                contentIndex = min(savedContentIndex, max(0, contentItemCount - 1))
            }
        case .content:
            if gameToolbarItemCount > 0 {
                activeZone = .gameToolbar
                gameToolbarIndex = min(savedGameToolbarIndex, max(0, gameToolbarItemCount - 1))
            }
        case .gameToolbar:
            if sidebarItemCount > 0 {
                activeZone = .sidebar
                sidebarIndex = min(savedSidebarIndex, max(0, sidebarItemCount - 1))
            }
        }
    }

    func focusPrevZone() {
        saveCurrentZoneIndex()
        switch activeZone {
        case .sidebar:
            if gameToolbarItemCount > 0 {
                activeZone = .gameToolbar
                gameToolbarIndex = min(savedGameToolbarIndex, max(0, gameToolbarItemCount - 1))
            } else if contentItemCount > 0 {
                activeZone = .content
                contentIndex = min(savedContentIndex, max(0, contentItemCount - 1))
            }
        case .content:
            if sidebarItemCount > 0 {
                activeZone = .sidebar
                sidebarIndex = min(savedSidebarIndex, max(0, sidebarItemCount - 1))
            }
        case .gameToolbar:
            if contentItemCount > 0 {
                activeZone = .content
                contentIndex = min(savedContentIndex, max(0, contentItemCount - 1))
            }
        }
    }

    func saveCurrentZoneIndex() {
        switch activeZone {
        case .sidebar: savedSidebarIndex = sidebarIndex
        case .content: savedContentIndex = contentIndex
        case .gameToolbar: savedGameToolbarIndex = gameToolbarIndex
        }
    }

    var currentZoneIndex: Int {
        get {
            switch activeZone {
            case .sidebar: return sidebarIndex
            case .content: return contentIndex
            case .gameToolbar: return gameToolbarIndex
            }
        }
        set {
            switch activeZone {
            case .sidebar: sidebarIndex = newValue
            case .content: contentIndex = newValue
            case .gameToolbar: gameToolbarIndex = newValue
            }
        }
    }

    var currentZoneItemCount: Int {
        switch activeZone {
        case .sidebar: return sidebarItemCount
        case .content: return contentItemCount
        case .gameToolbar: return gameToolbarItemCount
        }
    }

    func clampCurrentIndex() {
        let count = currentZoneItemCount
        guard count > 0 else { return }
        if currentZoneIndex >= count { currentZoneIndex = count - 1 }
        if currentZoneIndex < 0 { currentZoneIndex = 0 }
    }

    private func poll() {
        // The toolbar-rescue path below intentionally runs even when the app
        // is not active or our window is not key, so the user can press
        // L3+R3 / Start+Select from the couch and bring the game window
        // forward. Every other action is still gated by the checks below.
        guard GamepadNavConfigManager.shared.isEnabled else {
            if isGamepadActive { isGamepadActive = false }
            return
        }

        let topContext = GamepadNavContextStack.shared.topActive()

        // While a game is running the gamepad drives the running game, so library
        // UI navigation must never fire. Without this guard the controller is
        // double-read and reported as `zone=sidebar` nav even though the game
        // window is the focused one. The gamepad toolbar and open sheets/popovers
        // install their own contexts and are exempt (see `gameRunningNavSuppressed`
        // below). The toolbar can still be *opened* during gameplay via its combo
        // (L3+R3 / Start+Select) or its configured binding — that path must keep
        // working even while the rest of nav is suppressed.
        let gameRunningNavSuppressed = RunningGamesTracker.shared.isGameRunning
            && !(topContext is GamepadGameToolbarContext)
            && !(topContext is GamepadSheetContext)
            && !(topContext?.bypassesGameplaySuppression ?? false)

        let controllers = ControllerService.shared.connectedControllers
        let gamepads = controllers.compactMap { $0.isKeyboard ? nil : $0.gcController?.extendedGamepad }

        // Controllers SDL handles as raw joysticks (unrecognized gamepads) are
        // never exposed as GCController instances, so poll SDL's nav snapshot too.
        let sdlButtons = SDLInputManager.shared.pollNavButtons()

        guard !gamepads.isEmpty || !sdlButtons.isEmpty else {
            resetNavState()
            return
        }

        if !gameRunningNavSuppressed && !isGamepadActive { isGamepadActive = true }
        _ = GamepadNavCoordinator.shared

        let now = CACurrentMediaTime()
        let config = GamepadNavConfigManager.shared.config
        // Refresh the combo-member set so input paths always match settings.
        if let bound = config[.showGameToolbar]?.binding.button {
            switch bound {
            case .startPlusSelect: Self.toolbarComboMembers = [.start, .select]
            case .l3PlusR3: Self.toolbarComboMembers = [.l3, .r3]
            default: Self.toolbarComboMembers = []
            }
        } else {
            Self.toolbarComboMembers = []
        }

        var newlyPressed = Set<GamepadNavButton>()

        newlyPressed.formUnion(sdlButtons)
        for gamepad in gamepads {
            readDigitalButtons(gamepad, into: &newlyPressed)
        }
        if topContext is GamepadGameToolbarContext && suppressLeftStickInToolbar {
            var nonLeftStick = Set<GamepadNavButton>()
            for gamepad in gamepads {
                readAnalogInputs(gamepad, into: &nonLeftStick, now: now, filterLeftStick: true)
            }
            newlyPressed.formUnion(nonLeftStick)
        } else {
            for gamepad in gamepads {
                readAnalogInputs(gamepad, into: &newlyPressed, now: now)
            }
        }

        // Record when each individual button was first pressed so combos can be
        // detected even when the two buttons land in separate poll frames.
        for button in newlyPressed where lastPressTime[button] == nil {
            lastPressTime[button] = now
        }

        // Combo detection: the companion button may have been pressed up to
        // `comboWindow` seconds ago (i.e. in a neighbouring poll frame).
        func comboFormed(_ a: GamepadNavButton, _ b: GamepadNavButton, _ combo: GamepadNavButton) {
            guard (newlyPressed.contains(a) && newlyPressed.contains(b))
                    || (newlyPressed.contains(a) && recentPress(b))
                    || (newlyPressed.contains(b) && recentPress(a)) else { return }
            newlyPressed.insert(combo)
            newlyPressed.remove(a)
            newlyPressed.remove(b)
            lastPressTime[a] = nil
            lastPressTime[b] = nil
        }

        comboFormed(.l3, .r3, .l3PlusR3)
        comboFormed(.start, .select, .startPlusSelect)

        let justPressed = newlyPressed.subtracting(pressedButtons)
        let justReleased = pressedButtons.subtracting(newlyPressed)

        // Toolbar rescue: if the user pressed the configured "Show Game Toolbar"
        // binding while another app is frontmost or our window isn't key,
        // bring the running-game window forward and fire the action. This is
        // the only path that bypasses the focus gates below — it exists so
        // L3+R3 / Start+Select works from the couch even when the user has
        // clicked away. We look up the running-game context directly via
        // `firstActive(of:)` (bypassing `topActive()`'s key-window filter,
        // which would return the library context while unfocused) so the fire
        // routes to `GamepadGameRunningContext.handleAction` and its
        // `onShowToolbar` closure, NOT to the library coordinator which would
        // pause the runner without bringing a window forward. Mirrors the
        // `keyWindow.makeKeyAndOrderFront(nil)` precedent used by
        // `GamepadTwoZoneContext.moveFocus` (GamepadNavContext.swift:296).
        if let toolbarBinding = config[.showGameToolbar]?.binding.button,
           justPressed.contains(toolbarBinding),
           let gameCtx = GamepadNavContextStack.shared.firstActive(of: GamepadGameRunningContext.self) {
            if !NSApp.isActive {
                NSApp.activate(ignoringOtherApps: true)
            }
            if let owned = gameCtx.ownedWindow, owned !== NSApp.keyWindow {
                owned.makeKeyAndOrderFront(nil)
            }
            gameCtx.handleAction(.showGameToolbar)
            pressedButtons = newlyPressed
            return
        }

        // From here on, only dispatch nav when the app is active AND the
        // context's owned window (if any) is the key window. Global contexts
        // (sheets, TV-mode overlay, library) have `ownedWindow == nil` and so
        // are still dispatched — which keeps the gamepad alive on a fullscreen
        // TV-mode window whose `keyWindow` status can be transiently `nil`
        // after a SwiftUI sheet is torn down.
        guard NSApp.isActive else {
            resetNavState()
            return
        }
        if let owned = topContext?.ownedWindow, owned !== NSApp.keyWindow {
            resetNavState()
            return
        }

        // During gameplay (no toolbar/sheet), swallow all library navigation and
        // its logs so the controller belongs to the game. The only action that
        // survives is opening the gamepad toolbar — the legitimate couch-play nav
        // entry point. We still track press timing so a combo spanning poll
        // frames forms correctly.
        if gameRunningNavSuppressed {
            for button in justReleased {
                lastRepeatTime.removeValue(forKey: button)
                repeatCount.removeValue(forKey: button)
                lastPressTime.removeValue(forKey: button)
            }
            pressedButtons = newlyPressed
            lastLoggedButtons = []
            // Honor whatever binding the user assigned to "Show Game Toolbar"
            // — a plain button or either combo (L3+R3 / Start+Select). The combo
            // synthetic button is already present in `justPressed` once
            // `comboFormed` runs above, so no hard-coded buttons are needed.
            if let toolbarBinding = config[.showGameToolbar]?.binding.button,
               justPressed.contains(toolbarBinding) {
                fireAction(.showGameToolbar)
            }
            return
        }

        if justPressed != lastLoggedButtons && !justPressed.isEmpty {
            #if LOG_DEBUG
            LoggerService.debug(category: "GamepadNav", "Pressed: \(justPressed), zone=\(activeZone)")
            #endif
            lastLoggedButtons = justPressed
        }

        for button in justReleased {
            lastRepeatTime.removeValue(forKey: button)
            repeatCount.removeValue(forKey: button)
            lastPressTime.removeValue(forKey: button)
        }

        processActions(config: config, justPressed: justPressed, newlyPressed: newlyPressed, now: now)

        pressedButtons = newlyPressed
    }

    private let stickToNavAction: [GamepadNavButton: GamepadNavAction] = [
        .leftStickUp: .navigateUp, .leftStickDown: .navigateDown,
        .leftStickLeft: .navigateLeft, .leftStickRight: .navigateRight
    ]

    private func processActions(config: [GamepadNavAction: GamepadNavConfig], justPressed: Set<GamepadNavButton>, newlyPressed: Set<GamepadNavButton>, now: Double) {
        var directionButtonsFired: Set<GamepadNavButton> = []
        let isGameRunning = RunningGamesTracker.shared.isGameRunning
        for action in GamepadNavAction.allCases {
            guard let cfg = config[action], !cfg.binding.isUnset, let mappedButton = cfg.binding.button else { continue }

            // Apply a "game wins over app" hierarchy so a single combo (e.g.
            // L3+R3) bound to both `.showGameToolbar` and `.enterTVMode` fires
            // only the right one for the current context. Gameplay-only actions
            // (toolbar, close-window) are suppressed when no game is running;
            // app-level actions (enter TV Mode, open Settings) are suppressed
            // when a game IS running. Without this, pressing the combo in the
            // library posts a no-op toolbar notification AND fires TV-mode
            // entry at the same time, while pressing it during gameplay falls
            // through `gameRunningNavSuppressed` early-return above so app
            // actions are already gated — but during a brief toolbar/sheet
            // opening (`gameRunningNavSuppressed == false`) dispatch reaches
            // here and would otherwise double-fire.
            if action.isGameWindowAction, !isGameRunning { continue }
            if action.isLibraryOnlyAction, isGameRunning { continue }

            // A single physical direction button (d-pad or stick axis) can only
            // carry one intent per tick. Without this guard, the defaults that
            // bind `.focusSidebarZone -> .dpadLeft`, `.focusContentZone ->
            // .dpadRight`, and `.focusToolbarZone -> .dpadUp` would also fire
            // `.navigateLeft/Right/Up` from the same press, racing between zone
            // switches and in-row navigation (e.g. jumping a TV Mode page on
            // every D-pad tap). The analog stick happens to be safe because
            // it has no second action slot bound to a stick direction.
            if Self.directionButtons.contains(mappedButton), directionButtonsFired.contains(mappedButton) {
                continue
            }

            var shouldFire = false

            if !mappedButton.isAnalog {
                // D-pad directions auto-repeat while held so the toolbar focus
                // keeps moving (matching the analog-stick behaviour).
                if [.dpadUp, .dpadDown, .dpadLeft, .dpadRight].contains(mappedButton) {
                    shouldFire = tryFireRepeating(button: mappedButton, justPressed: justPressed, newlyPressed: newlyPressed, now: now)
                } else {
                    shouldFire = justPressed.contains(mappedButton)
                }
            } else {
                shouldFire = tryFireRepeating(button: mappedButton, justPressed: justPressed, newlyPressed: newlyPressed, now: now)
            }

            if shouldFire {
                #if LOG_DEBUG
                LoggerService.debug(category: "GamepadNav", "Firing \(action) from \(mappedButton.displayName)")
                #endif
                fireAction(action)
                if Self.directionButtons.contains(mappedButton) {
                    directionButtonsFired.insert(mappedButton)
                }
            }
        }

        for (stickButton, navAction) in stickToNavAction {
            if newlyPressed.contains(stickButton) {
                if tryFireRepeating(button: stickButton, justPressed: justPressed, newlyPressed: newlyPressed, now: now) {
                    fireAction(navAction)
                }
            }
        }
    }

    /// Decide whether a direction input should fire this tick. The first
    /// `justPressed` edge always fires immediately; subsequent repeats respect
    /// an accelerating delay schedule so holding the stick/d-pad ramps up
    /// speed instead of flickering through the carousel. Returns true and
    /// updates `lastRepeatTime` / `repeatCount` when the action should fire.
    private func tryFireRepeating(button: GamepadNavButton, justPressed: Set<GamepadNavButton>, newlyPressed: Set<GamepadNavButton>, now: Double) -> Bool {
        if justPressed.contains(button) {
            lastRepeatTime[button] = now
            repeatCount[button] = 1
            return true
        }
        guard newlyPressed.contains(button) else { return false }
        let count = repeatCount[button] ?? 0
        guard let lastTime = lastRepeatTime[button] else { return false }
        let delay = Self.repeatDelay(afterFires: count)
        guard now >= lastTime + delay else { return false }
        lastRepeatTime[button] = now
        repeatCount[button] = count + 1
        return true
    }

    /// True if `button` was pressed within `comboWindow` seconds (including in a
    /// neighbouring poll frame) and is still considered "recently active".
    private func recentPress(_ button: GamepadNavButton) -> Bool {
        guard let t = lastPressTime[button] else { return false }
        return CACurrentMediaTime() - t <= Self.comboWindow
    }

    private func readDigitalButtons(_ gamepad: GCExtendedGamepad, into buttons: inout Set<GamepadNavButton>) {
        if gamepad.buttonA.isPressed { buttons.insert(.buttonA) }
        if gamepad.buttonB.isPressed { buttons.insert(.buttonB) }
        if gamepad.buttonX.isPressed { buttons.insert(.buttonX) }
        if gamepad.buttonY.isPressed { buttons.insert(.buttonY) }
        if gamepad.leftShoulder.isPressed { buttons.insert(.l1) }
        if gamepad.rightShoulder.isPressed { buttons.insert(.r1) }
        if gamepad.leftTrigger.value > 0.5 { buttons.insert(.l2) }
        if gamepad.rightTrigger.value > 0.5 { buttons.insert(.r2) }
        if gamepad.leftThumbstickButton?.isPressed == true { buttons.insert(.l3) }
        if gamepad.rightThumbstickButton?.isPressed == true { buttons.insert(.r3) }
        if gamepad.buttonMenu.isPressed { buttons.insert(.start) }
        if gamepad.buttonOptions?.isPressed == true { buttons.insert(.select) }
    }

    private func readAnalogInputs(_ gamepad: GCExtendedGamepad, into buttons: inout Set<GamepadNavButton>, now: Double, filterLeftStick: Bool = false) {
        let dz = Self.deadZone

        if gamepad.dpad.up.isPressed { buttons.insert(.dpadUp) }
        if gamepad.dpad.down.isPressed { buttons.insert(.dpadDown) }
        if gamepad.dpad.left.isPressed { buttons.insert(.dpadLeft) }
        if gamepad.dpad.right.isPressed { buttons.insert(.dpadRight) }

        if !filterLeftStick {
            let lx = gamepad.leftThumbstick.xAxis.value
            let ly = gamepad.leftThumbstick.yAxis.value
            if fabsf(ly) >= dz {
                buttons.insert(ly > 0 ? .leftStickUp : .leftStickDown)
            }
            if fabsf(lx) >= dz {
                buttons.insert(lx > 0 ? .leftStickRight : .leftStickLeft)
            }
        }

        let rx = gamepad.rightThumbstick.xAxis.value
        let ry = gamepad.rightThumbstick.yAxis.value
        if fabsf(ry) >= dz {
            buttons.insert(ry > 0 ? .rightStickUp : .rightStickDown)
        }
        if fabsf(rx) >= dz {
            buttons.insert(rx > 0 ? .rightStickRight : .rightStickLeft)
        }
    }

    private func fireAction(_ action: GamepadNavAction) {
        if let context = GamepadNavContextStack.shared.topActive() {
            context.handleAction(action)
        }
    }

    func setGameRunning(_ isRunning: Bool) {
        // Context stack handles game running state now
    }
}
