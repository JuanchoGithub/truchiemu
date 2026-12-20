import SwiftUI
import CoreGraphics
import QuartzCore
import Combine

@MainActor
class GamepadNavContext: ObservableObject {
    var isActive: Bool = true
    var priority: Int { 0 }
    weak var ownedWindow: NSWindow?

    /// When true, `GamepadNavigationManager.poll()` keeps routing nav actions to
    /// this context even while a game is running, skipping the gameplay
    /// suppression that normally hands the gamepad to the game. Used by modal
    /// overlays that must stay operable mid-game (e.g. the external-display
    /// prompt, which needs A/B while a game is paused behind it).
    var bypassesGameplaySuppression: Bool { false }

    func handleAction(_ action: GamepadNavAction) {}
}

@MainActor
final class GamepadNavContextStack {
    static let shared = GamepadNavContextStack()

    private var contexts: [GamepadNavContext] = []

    /// Fires whenever any pushed context's focus index changes (sheet or toolbar).
    /// SwiftUI views observe this to refresh their focus-ring highlight without
    /// having to hold a strong reference to the active context themselves.
    let focusPublisher = PassthroughSubject<Void, Never>()

    private init() {}

    func push(_ context: GamepadNavContext) {
        let wasSuppressing = hasGameInputSuppressor
        if !contexts.contains(where: { $0 === context }) {
            contexts.append(context)
        }
        contexts.sort { $0.priority > $1.priority }
        refreshGameInputSuppression(previous: wasSuppressing)
    }

    func remove(_ context: GamepadNavContext) {
        let wasSuppressing = hasGameInputSuppressor
        contexts.removeAll { $0 === context }
        refreshGameInputSuppression(previous: wasSuppressing)
    }

    /// Keeps the runner's controller-input gate aligned with overlay contexts.
    /// A toolbar or in-game overlay owns the controller; without this the game
    /// still receives A/B/d-pad while the user navigates the overlay.
    private var hasGameInputSuppressor: Bool {
        contexts.contains {
            $0.isActive && ($0 is GamepadGameToolbarContext || $0.bypassesGameplaySuppression)
        }
    }

    private func refreshGameInputSuppression(previous: Bool) {
        let isSuppressing = hasGameInputSuppressor
        GamepadNavigationManager.shared.isGamepadToolbarActive = isSuppressing
        if previous && !isSuppressing && RunningGamesTracker.shared.isGameRunning {
            let until = CACurrentMediaTime() + 0.25
            GamepadNavigationManager.shared.suppressGameInputsUntil = max(
                GamepadNavigationManager.shared.suppressGameInputsUntil,
                until
            )
        }
    }

    func topActive() -> GamepadNavContext? {
        let keyWindow = NSApp.keyWindow
        let activeContexts = contexts.filter { $0.isActive }
        guard !activeContexts.isEmpty else { return nil }

        let keyOwned = activeContexts.filter { $0.ownedWindow === keyWindow }
        let nilOwned = activeContexts.filter { $0.ownedWindow == nil }

        if let topKey = keyOwned.max(by: { $0.priority < $1.priority }) {
            // A global (nil-owned) overlay such as a popover/sheet takes
            // precedence only when it outranks every key-window-owned context.
            if let topNil = nilOwned.max(by: { $0.priority < $1.priority }),
               topNil.priority > topKey.priority {
                return topNil
            }
            return topKey
        }
        return nilOwned.max(by: { $0.priority < $1.priority }) ?? activeContexts.max(by: { $0.priority < $1.priority })
    }

    /// Returns the first active context of the given type, regardless of which
    /// window owns it. Unlike `topActive()`, this is not filtered by
    /// `NSApp.keyWindow`, so it still resolves while another app is frontmost
    /// (and `keyWindow` is `nil`). Used by the toolbar-rescue path which must
    /// find the running-game context even when the user has clicked away.
    func firstActive<T: GamepadNavContext>(of type: T.Type) -> T? {
        contexts.compactMap { $0 as? T }.first { $0.isActive }
    }
}

@MainActor
final class GamepadLibraryContext: GamepadNavContext {
    static let shared = GamepadLibraryContext()

    override var priority: Int { 0 }

    private override init() {
        super.init()
        GamepadNavContextStack.shared.push(self)
    }

    override func handleAction(_ action: GamepadNavAction) {
        GamepadNavCoordinator.shared.handleAction(action)
    }
}

@MainActor
final class GamepadSheetContext: GamepadNavContext {
    override var priority: Int { 100 }

    var itemCount: Int = 0
    @Published var focusIndex: Int = 0 {
        didSet {
            GamepadNavContextStack.shared.focusPublisher.send()
        }
    }
    var columnCount: Int = 1
    var onSelect: ((Int) -> Void)?
    var onDismiss: (() -> Void)?
    var isDismissable: Bool = true

    init(itemCount: Int = 0, columnCount: Int = 1, onSelect: ((Int) -> Void)? = nil, onDismiss: (() -> Void)? = nil) {
        self.itemCount = itemCount
        self.columnCount = columnCount
        self.onSelect = onSelect
        self.onDismiss = onDismiss
        super.init()
    }

    override func handleAction(_ action: GamepadNavAction) {
        switch action {
        case .navigateUp:
            if focusIndex >= columnCount {
                focusIndex -= columnCount
            }
        case .navigateDown:
            let newIndex = focusIndex + columnCount
            if newIndex < itemCount { focusIndex = newIndex }
        case .navigateLeft:
            if focusIndex > 0 { focusIndex -= 1 }
        case .navigateRight:
            if focusIndex < itemCount - 1 { focusIndex += 1 }
        case .select:
            if itemCount > 0 { onSelect?(focusIndex) }
        case .cancel:
            if isDismissable { onDismiss?() }
        case .focusSearch:
            if isDismissable { onDismiss?() }
        case .scrollUp:
            let step = columnCount * 3
            if focusIndex >= step { focusIndex -= step } else { focusIndex = 0 }
        case .scrollDown:
            let step = columnCount * 3
            let newIndex = focusIndex + step
            if newIndex < itemCount { focusIndex = newIndex } else { focusIndex = max(0, itemCount - 1) }
        case .pageUp:
            let page = columnCount * 4
            if focusIndex >= page { focusIndex -= page } else { focusIndex = 0 }
        case .pageDown:
            let page = columnCount * 4
            let newIndex = focusIndex + page
            if newIndex < itemCount { focusIndex = newIndex } else { focusIndex = max(0, itemCount - 1) }
        default:
            break
        }
    }
}

@MainActor
final class GamepadGameToolbarContext: GamepadNavContext {
    override var priority: Int { 70 }

    var itemCount: Int = 0
    /// Indices of toolbar buttons that are not currently visible (e.g. a
    /// feature the game doesn't support, like training/guide). Navigation
    /// skips these so the focus ring never lands on an invisible control.
    var skipIndices: Set<Int> = []
    @Published var focusIndex: Int = 0 {
        didSet {
            GamepadNavContextStack.shared.focusPublisher.send()
        }
    }
    var onSelect: ((Int) -> Void)?
    var onDismiss: (() -> Void)?
    var onNavigate: (() -> Void)?
    var onContextMenu: (() -> Void)?

    init(itemCount: Int = 0) {
        self.itemCount = itemCount
        super.init()
    }

    private func step(from index: Int, delta: Int) -> Int {
        var next = index
        for _ in 0..<itemCount {
            let candidate = next + delta
            guard (0..<itemCount).contains(candidate) else { break }
            if !skipIndices.contains(candidate) {
                return candidate
            }
            next = candidate
        }
        return next
    }

    override func handleAction(_ action: GamepadNavAction) {
        switch action {
        case .navigateLeft:
            let next = step(from: focusIndex, delta: -1)
            if next != focusIndex { focusIndex = next; onNavigate?() }
        case .navigateRight:
            let next = step(from: focusIndex, delta: 1)
            if next != focusIndex { focusIndex = next; onNavigate?() }
        case .select:
            onSelect?(focusIndex)
        case .cancel:
            onDismiss?()
        case .contextMenu:
            onContextMenu?()
        default:
            break
        }
    }
}

/// Configurable context for in-game overlays and sidebars that are not a
/// simple sheet list. The owning view installs `onAction` and updates
/// `focusIndex` to match its own focusable controls.
@MainActor
final class GamepadCustomNavContext: GamepadNavContext {
    private let priorityValue: Int
    override var priority: Int { priorityValue }
    override var bypassesGameplaySuppression: Bool { true }

    @Published var focusIndex: Int = 0 {
        didSet {
            if oldValue != focusIndex {
                GamepadNavContextStack.shared.focusPublisher.send()
            }
        }
    }
    var onAction: ((GamepadNavAction, Int) -> Bool)?
    var onDismiss: (() -> Void)?

    init(priority: Int = 100) {
        self.priorityValue = priority
        super.init()
    }

    override func handleAction(_ action: GamepadNavAction) {
        if onAction?(action, focusIndex) == true { return }
        switch action {
        case .cancel, .focusSearch:
            onDismiss?()
        default:
            break
        }
    }
}

@MainActor
final class GamepadGameRunningContext: GamepadNavContext {
    override var priority: Int { 10 }

    var onShowToolbar: (() -> Void)?
    var onCloseWindow: (() -> Void)?

    init(onShowToolbar: (() -> Void)? = nil, onCloseWindow: (() -> Void)? = nil) {
        self.onShowToolbar = onShowToolbar
        self.onCloseWindow = onCloseWindow
        super.init()
    }

    override func handleAction(_ action: GamepadNavAction) {
        if action == .showGameToolbar {
            onShowToolbar?()
        }
        if action == .closeWindow {
            onCloseWindow?()
            NSApp.keyWindow?.close()
        }
    }
}

@MainActor
final class GamepadTwoZoneContext: GamepadNavContext {
    override var priority: Int { 20 }

    enum Zone { case sidebar, content }

    @Published var activeZone: Zone = .sidebar
    @Published var sidebarIndex: Int = 0
    @Published var contentIndex: Int = 0
    var sidebarItemCount: Int = 0
    var contentItemCount: Int = 1
    var onSelectSidebar: ((Int) -> Void)?
    var onSelectContent: ((Int) -> Void)?
    var onDismiss: (() -> Void)?

    override func handleAction(_ action: GamepadNavAction) {
        switch action {
        case .navigateUp:
            switch activeZone {
            case .sidebar:
                if sidebarIndex > 0 { sidebarIndex -= 1; onSelectSidebar?(sidebarIndex) }
            case .content:
                moveFocus(forward: false)
            }
        case .navigateDown:
            switch activeZone {
            case .sidebar:
                if sidebarIndex < sidebarItemCount - 1 { sidebarIndex += 1; onSelectSidebar?(sidebarIndex) }
            case .content:
                moveFocus(forward: true)
            }
        case .navigateLeft:
            switch activeZone {
            case .sidebar: break
            case .content: activeZone = .sidebar
            }
        case .navigateRight:
            switch activeZone {
            case .sidebar: if contentItemCount > 0 { activeZone = .content }
            case .content: break
            }
        case .select:
            switch activeZone {
            case .sidebar: onSelectSidebar?(sidebarIndex)
            case .content: onSelectContent?(contentIndex)
            }
        case .cancel:
            if activeZone == .content {
                activeZone = .sidebar
            } else {
                onDismiss?()
            }
        case .scrollUp:
            let step = 3
            switch activeZone {
            case .sidebar:
                if sidebarIndex >= step { sidebarIndex -= step; onSelectSidebar?(sidebarIndex) }
            case .content:
                moveFocus(forward: false, step: step)
            }
        case .scrollDown:
            let step = 3
            switch activeZone {
            case .sidebar:
                sidebarIndex = min(sidebarIndex + step, max(0, sidebarItemCount - 1)); onSelectSidebar?(sidebarIndex)
            case .content:
                moveFocus(forward: true, step: step)
            }
        case .focusSidebarZone:
            activeZone = .sidebar
        case .focusContentZone:
            if contentItemCount > 0 { activeZone = .content }
        default:
            break
        }
    }

    private func moveFocus(forward: Bool, step: Int = 1) {
        guard let keyWindow = NSApp.keyWindow else { return }
        let key: UInt16 = 48 // Tab virtual key code
        for _ in 0..<step {
            keyWindow.makeKeyAndOrderFront(nil)
            let source = CGEventSource(stateID: .hidSystemState)
            if forward {
                if let keyDown = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
                   let keyUp = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) {
                    keyDown.post(tap: CGEventTapLocation.cghidEventTap)
                    keyUp.post(tap: CGEventTapLocation.cghidEventTap)
                }
            } else {
                if let keyDown = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
                   let keyUp = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) {
                    keyDown.flags = CGEventFlags.maskShift
                    keyUp.flags = CGEventFlags.maskShift
                    keyDown.post(tap: CGEventTapLocation.cghidEventTap)
                    keyUp.post(tap: CGEventTapLocation.cghidEventTap)
                }
            }
        }
    }
}

struct GamepadNavContextPushModifier: ViewModifier {
    @ObservedObject var context: GamepadNavContext

    func body(content: Content) -> some View {
        content
            .onAppear { GamepadNavContextStack.shared.push(context) }
            .onDisappear { GamepadNavContextStack.shared.remove(context) }
    }
}

struct GamepadSheetNavModifier: ViewModifier {
    @StateObject private var context: GamepadSheetContext
    @Binding var isPresented: Bool
    let itemCount: Int
    let columnCount: Int
    let onSelect: ((Int) -> Void)?
    let onDismiss: (() -> Void)?

    init(isPresented: Binding<Bool>, itemCount: Int, columnCount: Int = 1, onSelect: ((Int) -> Void)? = nil, onDismiss: (() -> Void)? = nil) {
        _isPresented = isPresented
        self.itemCount = itemCount
        self.columnCount = columnCount
        self.onSelect = onSelect
        self.onDismiss = onDismiss
        _context = StateObject(wrappedValue: GamepadSheetContext(
            itemCount: itemCount,
            columnCount: columnCount,
            onSelect: onSelect,
            onDismiss: onDismiss
        ))
    }

    func body(content: Content) -> some View {
        content
            .onAppear {
                context.itemCount = itemCount
                context.columnCount = columnCount
                context.onDismiss = { [onDismiss] in
                    onDismiss?()
                    isPresented = false
                }
                if let onSelect { context.onSelect = onSelect }
                GamepadNavContextStack.shared.push(context)
            }
            .onDisappear {
                GamepadNavContextStack.shared.remove(context)
            }
            .onChange(of: isPresented) { _, presented in
                if !presented {
                    GamepadNavContextStack.shared.remove(context)
                }
            }
            .onChange(of: itemCount) { _, newCount in
                context.itemCount = newCount
            }
    }
}

struct GamepadDismissableModifier: ViewModifier {
    @StateObject private var context = GamepadSheetContext(itemCount: 0)
    let onDismiss: () -> Void

    init(onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
    }

    func body(content: Content) -> some View {
        content
            .onAppear {
                context.onDismiss = onDismiss
                GamepadNavContextStack.shared.push(context)
            }
            .onDisappear {
                GamepadNavContextStack.shared.remove(context)
            }
    }
}

// MARK: - Window ownership

/// Binds a `GamepadNavContext.ownedWindow` to the window that actually hosts
/// the view.
///
/// `NSApp.keyWindow` is not reliable when a context is created in `onAppear`:
/// SwiftUI shows auxiliary windows (Settings, game info) *before* they become
/// key, so the previously focused window is still key at that moment.
/// Capturing it as `ownedWindow` leaves the context owned by a window that is
/// not key, `topActive()` skips it, and the library context then receives
/// every press — including presses meant for a button-mapping row in the
/// window on top. This modifier reports the hosting window after the view is
/// attached, so the context owns the window it is drawn in.
struct GamepadNavWindowOwnerModifier: ViewModifier {
    let context: GamepadNavContext?

    func body(content: Content) -> some View {
        content.background(GamepadNavWindowReader(context: context))
    }
}

private struct GamepadNavWindowReader: NSViewRepresentable {
    let context: GamepadNavContext?

    func makeNSView(context: Context) -> GamepadNavWindowReaderView {
        let view = GamepadNavWindowReaderView()
        view.navContext = self.context
        return view
    }

    func updateNSView(_ view: GamepadNavWindowReaderView, context: Context) {
        view.navContext = self.context
        view.reportWindow()
    }
}

private final class GamepadNavWindowReaderView: NSView {
    weak var navContext: GamepadNavContext?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reportWindow()
    }

    /// Reports on the next runloop turn so the write never lands inside a
    /// SwiftUI body evaluation.
    func reportWindow() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let context = self.navContext else { return }
            context.ownedWindow = self.window
        }
    }
}

extension View {
    func gamepadNavContext(_ context: GamepadNavContext) -> some View {
        modifier(GamepadNavContextPushModifier(context: context))
    }

    func gamepadNavWindowOwner(_ context: GamepadNavContext?) -> some View {
        modifier(GamepadNavWindowOwnerModifier(context: context))
    }

    func gamepadSheetNav(isPresented: Binding<Bool>, itemCount: Int, columnCount: Int = 1, onSelect: ((Int) -> Void)? = nil, onDismiss: (() -> Void)? = nil) -> some View {
        modifier(GamepadSheetNavModifier(isPresented: isPresented, itemCount: itemCount, columnCount: columnCount, onSelect: onSelect, onDismiss: onDismiss))
    }

    func gamepadDismissable(onDismiss: @escaping () -> Void) -> some View {
        modifier(GamepadDismissableModifier(onDismiss: onDismiss))
    }
}
