import SwiftUI
import AppKit

@MainActor final class ThemeManager: ObservableObject {
    static let shared = ThemeManager()

    @Published var currentTheme: AccentColorTheme
    @Published var appearanceMode: AppearanceMode
    @Published var customAccentColor: Color
    @Published var toolbarAccentEnabled: Bool
    @Published var tintedSurfacesEnabled: Bool
    /// Bumped whenever theme/toolbar/tinted settings change so that the root
    /// view (`ContentView`) can refresh its entire subtree in place instead of
    /// requiring an app relaunch. `AppColors` statics are updated synchronously,
    /// so a re-render picks up the new colors immediately.
    @Published var themeRevision: Int = 0

    var accent: Color {
        if currentTheme == .custom { return customAccentColor }
        return currentTheme.accent
    }

    var accentDimmed: Color {
        if currentTheme == .custom { return AccentColorTheme.dimmedColor(from: customAccentColor) }
        return currentTheme.accentDimmed
    }

    var accentDark: Color {
        if currentTheme == .custom { return AccentColorTheme.darkColor(from: customAccentColor) }
        return currentTheme.accentDark
    }

    var accentSecondary: Color {
        if currentTheme == .custom { return customAccentColor }
        return currentTheme.secondaryAccent
    }

    // Fixed reference surfaces used to keep custom colors legible. They match
    // the light window background and dark card background closely enough that
    // a custom accent which passes here passes on every real surface.
    private static let lightContrastSurface = Color(.sRGB, red: 0.93, green: 0.93, blue: 0.93, opacity: 1.0)
    private static let darkContrastSurface = Color(.sRGB, red: 0.17, green: 0.17, blue: 0.18, opacity: 1.0)

    private func safeCustom(_ color: Color, mode: AppearanceMode) -> Color {
        AppColors.ensureContrast(
            color,
            on: mode == .dark ? Self.darkContrastSurface : Self.lightContrastSurface,
            minimum: 4.6
        )
    }

    var accentDarkMode: Color {
        if currentTheme == .custom { return safeCustom(customAccentColor, mode: .dark) }
        return currentTheme.accentForDarkMode
    }

    var accentDimmedDarkMode: Color {
        if currentTheme == .custom { return AccentColorTheme.dimmedColor(from: safeCustom(customAccentColor, mode: .dark)) }
        return currentTheme.accentDimmedForDarkMode
    }

    var accentDarkDarkMode: Color {
        if currentTheme == .custom { return AccentColorTheme.darkColor(from: safeCustom(customAccentColor, mode: .dark)) }
        return currentTheme.accentDarkForDarkMode
    }

    var accentSecondaryDarkMode: Color {
        if currentTheme == .custom { return safeCustom(customAccentColor, mode: .dark) }
        return currentTheme.secondaryAccentForDarkMode
    }

    var accentLightMode: Color {
        if currentTheme == .custom { return safeCustom(customAccentColor, mode: .light) }
        return currentTheme.accentForLightMode
    }

    var accentDimmedLightMode: Color {
        if currentTheme == .custom { return AccentColorTheme.dimmedColor(from: safeCustom(customAccentColor, mode: .light)) }
        return currentTheme.accentDimmedForLightMode
    }

    var accentDarkLightMode: Color {
        if currentTheme == .custom { return AccentColorTheme.darkColor(from: safeCustom(customAccentColor, mode: .light)) }
        return currentTheme.accentDarkForLightMode
    }

    var accentSecondaryLightMode: Color {
        if currentTheme == .custom { return safeCustom(customAccentColor, mode: .light) }
        return currentTheme.secondaryAccentForLightMode
    }

    init() {
        self.currentTheme = AppSettings.get("accentTheme", type: AccentColorTheme.self) ?? .megaMan
        self.toolbarAccentEnabled = AppSettings.getBool("toolbarAccent", defaultValue: true)
        self.tintedSurfacesEnabled = AppSettings.getBool("tintedSurfaces", defaultValue: true)
        self.appearanceMode = AppSettings.get("appearanceMode", type: AppearanceMode.self) ?? .automatic

        if let data = AppSettings.getData("customAccentColor"),
           let nsColor = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data) {
            self.customAccentColor = Color(nsColor)
        } else {
            self.customAccentColor = Color(.sRGB, red: 0.012, green: 0.412, blue: 0.631, opacity: 1.0)
        }

        refreshColorStatics()
    }
    
    private var appearanceObservation: Any?

    /// Recomputes the `AppColors` statics from the current theme. Kept in one
    /// place so live previews and persisted applies cannot drift apart.
    private func refreshColorStatics() {
        AppColors.brandAccentLight = accentLightMode
        AppColors.brandAccentDimmedLight = accentDimmedLightMode
        AppColors.brandAccentDarkLight = accentDarkLightMode
        AppColors.brandAccentSecondaryLight = accentSecondaryLightMode

        AppColors.brandAccentDarkMode = accentDarkMode
        AppColors.brandAccentDimmedDarkMode = accentDimmedDarkMode
        AppColors.brandAccentDarkDarkMode = accentDarkDarkMode
        AppColors.brandAccentSecondaryDarkMode = accentSecondaryDarkMode
    }

    /// The appearance SwiftUI must render with right now. Injected into every
    /// window root via `AppearanceColorSchemeModifier`: AppKit updates its own
    /// chrome when `NSApp.appearance` changes, but SwiftUI does not reliably
    /// re-resolve `\.colorScheme` for windows that are not key, so views kept
    /// painting the old scheme until they lost and regained focus (or the app
    /// relaunched).
    var resolvedColorScheme: ColorScheme {
        switch appearanceMode {
        case .light:
            return .light
        case .dark:
            return .dark
        case .automatic:
            return NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
        }
    }

    /// Applies a theme to the running UI without saving it. Used by the Theme
    /// Studio so users can inspect a theme and still close without committing.
    func previewTheme(_ theme: AccentColorTheme, customColor: Color? = nil) {
        currentTheme = theme
        if let customColor { self.customAccentColor = customColor }
        refreshColorStatics()
    }

    /// Changes the running appearance without saving it.
    func previewAppearance(_ mode: AppearanceMode) {
        applyAppearanceMode(mode, save: false)
    }

    /// Toggles the toolbar accent without saving it.
    func previewToolbarAccent(_ enabled: Bool) {
        toolbarAccentEnabled = enabled
    }

    /// Toggles tinted surfaces without saving it.
    func previewTintedSurfaces(_ enabled: Bool) {
        tintedSurfacesEnabled = enabled
    }

    func applySavedAppearance() {
        applyNSAppAppearance(appearanceMode)
        startObservingSystemAppearance()
    }

    func applyTheme(_ theme: AccentColorTheme, customColor: Color? = nil) {
        AppSettings.set("accentTheme", value: theme)
        currentTheme = theme

        if let customColor {
            if let nsColor = NSColor(customColor).usingColorSpace(.sRGB),
               let data = try? NSKeyedArchiver.archivedData(withRootObject: nsColor, requiringSecureCoding: false) {
                AppSettings.setData("customAccentColor", value: data)
            }
            customAccentColor = customColor
        }

        refreshColorStatics()
    }

    func setToolbarAccent(_ enabled: Bool) {
        AppSettings.setBool("toolbarAccent", value: enabled)
        toolbarAccentEnabled = enabled
    }

    func setTintedSurfaces(_ enabled: Bool) {
        AppSettings.setBool("tintedSurfaces", value: enabled)
        tintedSurfacesEnabled = enabled
    }

    func applyAppearanceMode(_ mode: AppearanceMode, save: Bool = true) {
        if save {
            AppSettings.set("appearanceMode", value: mode)
        }
        // Apply the AppKit appearance before publishing the change so the
        // re-render that follows already sees the new resolved scheme.
        applyNSAppAppearance(mode)
        appearanceMode = mode
        startObservingSystemAppearance()
    }

    func applyNSAppAppearance(_ mode: AppearanceMode) {
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        switch mode {
        case .light:
            NSApp.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp.appearance = NSAppearance(named: .darkAqua)
        case .automatic:
            // Leave the appearance unset so macOS tracks the system for us.
            // Pinning a resolved appearance here froze `effectiveAppearance`,
            // so a live dark↔light switch was invisible until relaunch.
            NSApp.appearance = nil
        }
        NSAnimationContext.endGrouping()
    }

    private func startObservingSystemAppearance() {
        appearanceObservation = nil
        guard appearanceMode == .automatic else { return }
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.appearanceMode == .automatic else { return }
                // `AppColors` statics resolve against `NSApp.effectiveAppearance`
                // at draw time, so a revision bump makes every observer repaint
                // with the new light/dark tokens.
                self.themeRevision &+= 1
            }
        }
    }

    static func relaunchApp() {
        AppSettings.flush()
        let executablePath = Bundle.main.executablePath!
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = []
        try? process.run()
        NSApp.terminate(nil)
    }
}

/// Pushes the resolved light/dark scheme into the SwiftUI environment at a
/// window root. `NSApp.appearance` alone is not enough: AppKit repaints its own
/// chrome, but an already-visible SwiftUI window keeps its old
/// `@Environment(\.colorScheme)` until it changes focus. Re-injecting the value
/// makes every descendant re-render with the new scheme immediately.
struct AppearanceColorSchemeModifier: ViewModifier {
    @ObservedObject private var themeManager = ThemeManager.shared

    func body(content: Content) -> some View {
        content.environment(\.colorScheme, themeManager.resolvedColorScheme)
    }
}

extension View {
    func appearanceColorScheme() -> some View {
        modifier(AppearanceColorSchemeModifier())
    }
}
