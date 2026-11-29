import SwiftUI

// MARK: - Oklch Color Space Support

extension Color {
    /// Create a color from Oklch components (lightness, chroma, hue).
    /// Uses the Oklch color space (macOS 14+) for perceptually uniform warm colors.
    static func oklch(_ lightness: Double, _ chroma: Double, _ hue: Double, alpha: Double = 1.0) -> Color {
        let hRad = hue * .pi / 180.0
        let a = chroma * cos(hRad)
        let b = chroma * sin(hRad)

        // Oklab to linear sRGB conversion
        let l_ = lightness + 0.3963377774 * a + 0.2158037573 * b
        let m_ = lightness - 0.1055613458 * a - 0.0638541728 * b
        let s_ = lightness - 0.0894841775 * a - 1.2914855480 * b

        // Cube to get linear LMS
        let lLMS = l_ * l_ * l_
        let mLMS = m_ * m_ * m_
        let sLMS = s_ * s_ * s_

        // LMS to linear sRGB matrix (inverse of sRGB→LMS from CSS Color Level 4)
        let rLin = 4.0767416614 * lLMS - 3.3077115905 * mLMS + 0.2309699287 * sLMS
        let gLin = -1.2684380042 * lLMS + 2.6097574008 * mLMS - 0.3413193963 * sLMS
        let bLin = -0.0041960858 * lLMS - 0.7034186150 * mLMS + 1.7076147010 * sLMS

        func gamma(_ c: Double) -> Double {
            let sign = c < 0 ? -1.0 : 1.0
            let absC = abs(c)
            if absC > 0.0031308 {
                return sign * (1.055 * pow(absC, 1 / 2.4) - 0.055)
            }
            return 12.92 * c
        }

        return Color(.sRGB, red: gamma(rLin), green: gamma(gLin), blue: gamma(bLin), opacity: alpha)
    }
}

// MARK: - TruchiEmu Design System
// A unified design system providing consistent colors, typography, spacing, and components
// across all views and windows in the application.

// MARK: - Theme Colors

// Centralized color tokens that adapt to light and dark mode
struct AppColors {
    // MARK: - Brand Colors
    
    // Cyan — the TruchiEmu brand accent (#0891b2 Tailwind cyan-600)
    //
    // The accent tokens below resolve through `NSColor(name:dynamicProvider:)`,
    // so they pick the light/dark variant from the appearance that AppKit draws
    // with at paint time. A plain `NSApp.effectiveAppearance` read captured the
    // variant at body-evaluation time: values handed to `.tint(...)` at the
    // scene root, or captured by a view that never re-rendered, kept the old
    // scheme after a live light/dark switch until relaunch.
    static var brandAccent: Color {
        adaptive(brandAccentLight, brandAccentDarkMode)
    }

    /// Stored light-mode accent (set by ThemeManager)
    static var brandAccentLight: Color = Color(.sRGB, red: 0.012, green: 0.412, blue: 0.631, opacity: 1.0)
    static var brandAccentDimmedLight: Color = Color(.sRGB, red: 0.010, green: 0.345, blue: 0.529, opacity: 1.0)
    static var brandAccentDarkLight: Color = Color(.sRGB, red: 0.008, green: 0.271, blue: 0.416, opacity: 1.0)
    static var brandAccentSecondary: Color {
        adaptive(brandAccentSecondaryLight, brandAccentSecondaryDarkMode)
    }

    static var brandAccentSecondaryLight: Color = Color(.sRGB, red: 0.039, green: 0.702, blue: 0.890, opacity: 1.0)

    // Dark-mode variants (set by ThemeManager for themes that differ between light/dark)
    static var brandAccentDarkMode: Color = Color(.sRGB, red: 0.150, green: 0.650, blue: 0.850, opacity: 1.0)
    static var brandAccentDimmedDarkMode: Color = Color(.sRGB, red: 0.126, green: 0.546, blue: 0.714, opacity: 1.0)
    static var brandAccentDarkDarkMode: Color = Color(.sRGB, red: 0.105, green: 0.455, blue: 0.595, opacity: 1.0)
    static var brandAccentSecondaryDarkMode: Color = Color(.sRGB, red: 0.039, green: 0.702, blue: 0.890, opacity: 1.0)

    /// Dimmed/deep accent shades also follow the drawing appearance. They used
    /// to expose only the light-mode value, so gradients stayed pale in dark mode.
    static var brandAccentDimmed: Color {
        adaptive(brandAccentDimmedLight, brandAccentDimmedDarkMode)
    }

    static var brandAccentDark: Color {
        adaptive(brandAccentDarkLight, brandAccentDarkDarkMode)
    }

    /// A color that resolves its light/dark variant at draw time.
    private static func adaptive(
        _ light: @autoclosure @escaping () -> Color,
        _ dark: @autoclosure @escaping () -> Color
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(isDark ? dark() : light())
        })
    }
    
    // Resolve the correct accent for the current color scheme
    static func accentForScheme(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? brandAccentDarkMode : brandAccentLight
    }

    static func accentDimmedForScheme(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? brandAccentDimmedDarkMode : brandAccentDimmedLight
    }

    static func accentDarkForScheme(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? brandAccentDarkDarkMode : brandAccentDarkLight
    }

    static func accentSecondaryForScheme(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? brandAccentSecondaryDarkMode : brandAccentSecondaryLight
    }

    // MARK: - Semantic Colors
    
    // Primary background color for cards and panels with subtle accent tint.
    //
    // The base is spelled out in sRGB for the same reason as `buttonBackground`:
    // `NSColor.controlBackgroundColor` resolves against the appearance current at
    // draw time, so it can paint the wrong-mode fill inside a themed window.
    static func cardBackground(_ colorScheme: ColorScheme) -> Color {
        let tintStrength: CGFloat = colorScheme == .dark ? 0.03 : 0.015
        let accent = accentForScheme(colorScheme)
        let base = colorScheme == .dark
            ? NSColor(srgbRed: 0.1176, green: 0.1176, blue: 0.1176, alpha: 1)
            : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1)
        guard let accentNS = NSColor(accent).usingColorSpace(.sRGB),
              let blended = base.blended(withFraction: tintStrength, of: accentNS) else {
            return Color(nsColor: base)
        }
        return Color(nsColor: blended)
    }

    // Subtle background for sections within cards
    static func cardBackgroundSubtle(_ colorScheme: ColorScheme) -> Color {
        cardBackground(colorScheme).opacity(0.6)
    }

    // Rest fill for action buttons. Same neutral base as the panel but with
    // a stronger accent tint, so the button reads as themed rather than gray
    // while staying distinct from the untinted panel behind it.
    //
    // The base is spelled out in sRGB instead of using
    // `NSColor.controlBackgroundColor`: that dynamic color resolves against
    // whatever appearance is current at draw time, which painted dark fills
    // inside light-mode windows.
    static func buttonBackground(_ colorScheme: ColorScheme) -> Color {
        let tintStrength: CGFloat = colorScheme == .dark ? 0.10 : 0.08
        let accent = accentSecondaryForScheme(colorScheme)
        let base = colorScheme == .dark
            ? NSColor(srgbRed: 0.114, green: 0.114, blue: 0.121, alpha: 1)
            : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1)
        guard let accentNS = NSColor(accent).usingColorSpace(.sRGB),
              let blended = base.blended(withFraction: tintStrength, of: accentNS) else {
            return cardBackground(colorScheme)
        }
        return Color(nsColor: blended)
    }
    
    // Card border with subtle visibility
    static func cardBorder(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.white.opacity(0.08)
            : Color.black.opacity(0.06)
    }
    
    // Separator/divider color
    static func divider(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.white.opacity(0.08)
            : Color.black.opacity(0.08)
    }
    
    static func textPrimary(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
        ? .oklch(0.92, 0.03, 55)
        : .oklch(0.20, 0.03, 55)
    }

    static func textSecondary(_ colorScheme: ColorScheme) -> Color {
        tintedText(base: colorScheme == .dark ? .oklch(0.75, 0.02, 55) : .oklch(0.42, 0.02, 55), colorScheme: colorScheme)
    }

    static func textTertiary(_ colorScheme: ColorScheme) -> Color {
        tintedText(base: colorScheme == .dark ? .oklch(0.68, 0.02, 55) : .oklch(0.50, 0.02, 55), colorScheme: colorScheme)
    }

    static func textMuted(_ colorScheme: ColorScheme) -> Color {
        tintedText(base: colorScheme == .dark ? .oklch(0.67, 0.01, 55) : .oklch(0.48, 0.01, 55), colorScheme: colorScheme)
    }

    static func textOnAccent(_ colorScheme: ColorScheme) -> Color {
        let accent = accentForScheme(colorScheme)
        return textColorOnBackground(accent, colorScheme: colorScheme)
    }

    static func textOnAccent(for accent: Color, colorScheme: ColorScheme) -> Color {
        return textColorOnBackground(accent, colorScheme: colorScheme)
    }

    private static func textColorOnBackground(_ bg: Color, colorScheme: ColorScheme) -> Color {
        // Pure white / near-black maximize the ratio on saturated fills, so a
        // themed button or chip never lands just under AA.
        let light = Color.white
        let dark = Color.oklch(0.16, 0.01, 55)
        return bestText(on: bg, from: [light, dark], colorScheme: colorScheme)
    }

    /// Relative luminance of a color in sRGB space (WCAG definition).
    /// Returns nil when the color cannot be converted.
    static func luminance(of color: Color) -> CGFloat? {
        guard let nsColor = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        func lin(_ c: CGFloat) -> CGFloat {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(nsColor.redComponent)
            + 0.7152 * lin(nsColor.greenComponent)
            + 0.0722 * lin(nsColor.blueComponent)
    }

    /// WCAG contrast ratio between two colors (1 to 21). Nil when either
    /// color cannot be converted.
    static func contrastRatio(_ fg: Color, _ bg: Color) -> CGFloat? {
        guard let l1 = luminance(of: fg), let l2 = luminance(of: bg) else { return nil }
        let hi = max(l1, l2), lo = min(l1, l2)
        return (hi + 0.05) / (lo + 0.05)
    }

    /// Returns `color` when it already meets `minimum` contrast on
    /// `background`. Otherwise it walks brightness (hue and saturation kept)
    /// toward the darker or lighter end until the ratio passes. Use for
    /// user-authored accents so a custom theme cannot produce unreadable text.
    static func ensureContrast(
        _ color: Color,
        on background: Color,
        minimum: CGFloat = 4.5
    ) -> Color {
        if let ratio = contrastRatio(color, background), ratio >= minimum {
            return color
        }
        guard let ns = NSColor(color).usingColorSpace(.sRGB) else { return color }
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        ns.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)

        let backgroundLuminance = luminance(of: background) ?? 0.5
        let goDarker = backgroundLuminance > 0.5
        var low: CGFloat = goDarker ? 0 : brightness
        var high: CGFloat = goDarker ? brightness : 1
        var best = color
        for _ in 0..<24 {
            let mid = (low + high) / 2
            let candidate = Color(nsColor: NSColor(calibratedHue: hue, saturation: saturation, brightness: mid, alpha: alpha))
            if let ratio = contrastRatio(candidate, background), ratio >= minimum {
                best = candidate
                if goDarker { low = mid } else { high = mid }
            } else {
                if goDarker { high = mid } else { low = mid }
            }
        }
        return best
    }

    /// Selected-state fill: the deep variant wins on neon themes (calmer,
    /// light text holds contrast); the bright fill wins where it already
    /// contrasts better (e.g. kirby/zelda dark). Returns whichever scores
    /// higher with its best text. Pair with `textOnAccent(for:)` on the
    /// result so text always matches the chosen fill.
    static func selectedFill(for accent: Color) -> Color {
        let deep = AccentColorTheme.darkColor(from: accent)
        func bestRatio(_ fill: Color) -> CGFloat {
            let light = Color.oklch(0.97, 0.005, 55)
            let dark = Color.oklch(0.18, 0.02, 55)
            return max(contrastRatio(light, fill) ?? 0, contrastRatio(dark, fill) ?? 0)
        }
        return bestRatio(deep) >= bestRatio(accent) ? deep : accent
    }

    /// Return the candidate with the highest contrast ratio on `bg`.
    /// Falls back to `textPrimary` when nothing converts. Use for any text
    /// placed on a filled background so hue always yields to legibility.
    static func bestText(on bg: Color, from candidates: [Color], colorScheme: ColorScheme) -> Color {
        var best: Color? = nil
        var bestRatio: CGFloat = 0
        for candidate in candidates {
            guard let ratio = contrastRatio(candidate, bg), ratio > bestRatio else { continue }
            bestRatio = ratio
            best = candidate
        }
        return best ?? textPrimary(colorScheme)
    }

    /// Keep `preferred` (usually an accent tint) when it reaches `minimum`
    /// contrast on `bg;` otherwise fall back to the highest-ratio candidate.
    /// This preserves hue wherever it is legible and only neutralizes it
    /// where it fails.
    static func legibleText(
        prefer preferred: Color,
        on bg: Color,
        minimum: CGFloat = 4.5,
        fallback: Color? = nil,
        colorScheme: ColorScheme
    ) -> Color {
        let primary = fallback ?? softPrimary(colorScheme)
        if let ratio = contrastRatio(preferred, bg), ratio >= minimum {
            return preferred
        }
        return bestText(on: bg, from: [preferred, primary], colorScheme: colorScheme)
    }

    /// Fallback button text: primary with a whisper of secondary accent,
    /// pulled slightly darker so it does not glare on tinted fills.
    /// Contrast stays far above AA because primary starts with wide margin.
    static func softPrimary(_ colorScheme: ColorScheme) -> Color {
        let base = textPrimary(colorScheme)
        let accent = accentSecondaryForScheme(colorScheme)
        guard let baseNS = NSColor(base).usingColorSpace(.sRGB),
              let accentNS = NSColor(accent).usingColorSpace(.sRGB),
              let blended = baseNS.blended(withFraction: 0.18, of: accentNS) else { return base }
        let deepen: CGFloat = colorScheme == .dark ? 0.90 : 0.96
        return Color(.sRGB,
                     red: blended.redComponent * deepen,
                     green: blended.greenComponent * deepen,
                     blue: blended.blueComponent * deepen,
                     opacity: 1.0)
    }

    static func textSecondaryNeutral(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? .oklch(0.75, 0.00, 55) : .oklch(0.42, 0.00, 55)
    }

    static func textPrimaryNeutral(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? .oklch(0.92, 0.00, 55) : .oklch(0.20, 0.00, 55)
    }

    private static func tintedText(base: Color, colorScheme: ColorScheme) -> Color {
        let accent = accentForScheme(colorScheme)
        guard let baseNS = NSColor(base).usingColorSpace(.sRGB),
              let accentNS = NSColor(accent).usingColorSpace(.sRGB),
              let blended = baseNS.blended(withFraction: 0.10, of: accentNS) else { return base }
        return Color(nsColor: blended)
    }
    
    // MARK: - Accent Colors
    
    // Primary accent — warm amber brand color
    static var accent: Color { .accentColor }
    
    // Accent tint for selected states
    static func accentTint(_ colorScheme: ColorScheme) -> Color {
        accentForScheme(colorScheme)
    }
    
    // Accent background (subtle) — higher opacity for more confident color use
    static func accentBackground(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? accentSecondaryForScheme(colorScheme).opacity(0.25)
            : accentSecondaryForScheme(colorScheme).opacity(0.15)
    }
    
    // Secondary accent — warm coral/terracotta for complementary actions
    static var accentSecondary: Color { .oklch(0.65, 0.15, 30) }
    
    // Tertiary accent — warm teal for complementary accents
    static var accentTertiary: Color { .oklch(0.70, 0.10, 170) }
    
    // Warm golden yellow for highlights and decorative elements
    static var accentWarm: Color { .oklch(0.78, 0.13, 75) }
    
    // Success green (warm-tinted)
    static func success(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? .oklch(0.63, 0.12, 150)
            : .oklch(0.45, 0.14, 150)
    }

    // Warning amber (warm-tinted)
    static func warning(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? .oklch(0.72, 0.14, 75)
            : .oklch(0.48, 0.14, 75)
    }

    // Error red (warm-tinted)
    static func error(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? .oklch(0.66, 0.16, 25)
            : .oklch(0.48, 0.18, 25)
    }
    
    // MARK: - Surface Colors
    
    // Main window background with subtle accent tint
    static func windowBackground(_ colorScheme: ColorScheme, tinted: Bool = true) -> Color {
        guard tinted else {
            return Color(nsColor: .windowBackgroundColor)
        }
        // Explicit sRGB base, not `NSColor.windowBackgroundColor`: a dynamic
        // system color resolves against the appearance captured at draw time,
        // so a live system light/dark switch left this root fill dark until
        // relaunch.
        let baseNS = colorScheme == .dark
            ? NSColor(srgbRed: 0.1176, green: 0.1176, blue: 0.1176, alpha: 1)
            : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1)
        let tintStrength: CGFloat = colorScheme == .dark ? 0.04 : 0.08
        let accent = accentForScheme(colorScheme)
        guard let accentNS = NSColor(accent).usingColorSpace(.sRGB),
              let blended = baseNS.blended(withFraction: tintStrength, of: accentNS) else {
            return Color(nsColor: baseNS)
        }
        return Color(nsColor: blended)
    }

    // Sidebar background (with material effect + accent tint)
    static func sidebarBackground(_ colorScheme: ColorScheme, tinted: Bool = true) -> Color {
        guard tinted else {
            return Color(nsColor: .underPageBackgroundColor)
        }
        if colorScheme == .dark {
            return tintedSidebarDark(colorScheme)
        }
        let tintStrength: CGFloat = 0.08
        let accent = accentForScheme(colorScheme)
        let baseNS = NSColor(srgbRed: 0.9647, green: 0.9647, blue: 0.9647, alpha: 1)
        guard let lightened = baseNS.blended(withFraction: 0.8, of: NSColor.white),
              let accentNS = NSColor(accent).usingColorSpace(.sRGB),
              let blended = lightened.blended(withFraction: tintStrength, of: accentNS) else {
            return Color(nsColor: baseNS)
        }
        return Color(nsColor: blended)
    }

    // Toolbar/chrome background
    static func toolbarBackground(_ colorScheme: ColorScheme, tinted: Bool = true) -> Color {
        guard tinted else {
            return Color(nsColor: .underPageBackgroundColor)
        }
        if colorScheme == .dark {
            return tintedSidebarDark(colorScheme)
        }
        let tintStrength: CGFloat = 0.08
        let accent = accentForScheme(colorScheme)
        guard let baseNS = NSColor.underPageBackgroundColor.usingColorSpace(.sRGB),
              let lightened = baseNS.blended(withFraction: 0.8, of: NSColor.white),
              let accentNS = NSColor(accent).usingColorSpace(.sRGB),
              let blended = lightened.blended(withFraction: tintStrength, of: accentNS) else {
            return Color(nsColor: .underPageBackgroundColor)
        }
        return Color(nsColor: blended)
    }

    private static func tintedSidebarDark(_ colorScheme: ColorScheme) -> Color {
        let tintStrength: CGFloat = 0.04
        let accent = accentForScheme(colorScheme)
        let baseNS = NSColor(srgbRed: 0.15686, green: 0.15686, blue: 0.15686, alpha: 1)
        guard let accentNS = NSColor(accent).usingColorSpace(.sRGB),
              let blended = baseNS.blended(withFraction: tintStrength, of: accentNS) else {
            return Color(nsColor: baseNS)
        }
        return Color(nsColor: blended)
    }

    // The main window uses a native SwiftUI `.toolbar`, which paints the
    // system's translucent material over the window content. That material is
    // lighter than `toolbarBackground` (measured ~#45414A in dark). Auditing
    // accent-vs-`toolbarBackground` overstated the ratio, so this token models
    // the real surface; the light value is deliberately a little darker than
    // the measured material so the audit does not overstate light-mode contrast.
    static func toolbarSurface(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(.sRGB, red: 0.29, green: 0.28, blue: 0.31, opacity: 1)
            : Color(.sRGB, red: 0.90, green: 0.90, blue: 0.91, opacity: 1)
    }

    // Toolbar icons sit on the translucent material above. Most dark accents
    // land near 3:1 there. Raising HSB brightness alone cannot fix a saturated
    // accent that already has a 1.0 channel, so fall back to blending toward
    // white (dark) or black (light). The hue survives; the icon clears AA.
    static func toolbarIcon(_ colorScheme: ColorScheme) -> Color {
        let surface = toolbarSurface(colorScheme)
        let accent = accentForScheme(colorScheme)
        let minimum: CGFloat = 4.6
        if let ratio = contrastRatio(accent, surface), ratio >= minimum {
            return accent
        }
        guard let ns = NSColor(accent).usingColorSpace(.sRGB) else { return accent }
        let target: NSColor = colorScheme == .dark ? .white : .black
        for step in 1...20 {
            let fraction = CGFloat(step) / 20
            guard let candidate = ns.blended(withFraction: fraction, of: target) else { continue }
            let color = Color(nsColor: candidate)
            if let ratio = contrastRatio(color, surface), ratio >= minimum {
                return color
            }
        }
        return colorScheme == .dark ? .white : .black
    }
    
    // Elevated surface (popovers, sheets)
    static func surface(_ colorScheme: ColorScheme, tinted: Bool = true) -> Color {
        windowBackground(colorScheme, tinted: tinted)
    }
    
    // MARK: - Overlay Colors
    
    // Shadow overlay for cards
    static func shadowOverlay(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(hue: 0.08, saturation: 0.05, brightness: 0.0).opacity(0.45)
            : Color(hue: 0.08, saturation: 0.05, brightness: 0.0).opacity(0.12)
    }
    
    // Glass overlay effect
    static func glassOverlay(_ colorScheme: ColorScheme) -> some ShapeStyle {
        colorScheme == .dark ?
            LinearGradient(
                colors: [Color.white.opacity(0.05), Color.white.opacity(0.02)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ) :
            LinearGradient(
                colors: [Color.white.opacity(0.6), Color.white.opacity(0.3)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
    }
}

// MARK: - Spacing Tokens

enum AppSpacing {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let sm: CGFloat = 6
    static let md: CGFloat = 8
    static let lg: CGFloat = 12
    static let xl: CGFloat = 16
    static let xl2: CGFloat = 20
    static let xl3: CGFloat = 24
    static let xl4: CGFloat = 32
    static let xl5: CGFloat = 40
    static let xl6: CGFloat = 48
    static let xl8: CGFloat = 64
}

// MARK: - Border Radius

enum AppRadius {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 6
    static let md: CGFloat = 8
    static let lg: CGFloat = 10
    static let xl: CGFloat = 12
    static let xl2: CGFloat = 16
    static let xl3: CGFloat = 20
    static let full: CGFloat = 9999
}

// MARK: - Shadows

enum AppShadows {
    static func subtle(_ colorScheme: ColorScheme) -> some View {
        AnyView(
            RoundedRectangle(cornerRadius: AppRadius.lg)
                .fill(Color.clear)
                .shadow(
                    color: colorScheme == .dark ?
                        Color.black.opacity(0.3) : Color.black.opacity(0.08),
                    radius: 8,
                    y: 4
                )
        )
    }
    
    static func elevated(_ colorScheme: ColorScheme) -> some View {
        AnyView(
            RoundedRectangle(cornerRadius: AppRadius.xl)
                .fill(Color.clear)
                .shadow(
                    color: colorScheme == .dark ?
                        Color.black.opacity(0.4) : Color.black.opacity(0.12),
                    radius: 16,
                    y: 8
                )
        )
    }
}

// MARK: - Card Component

struct AppCard<Content: View>: View {
    let style: AppCardStyle
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var colorScheme
    
    init(
        style: AppCardStyle = .default,
        @ViewBuilder content: () -> Content
    ) {
        self.style = style
        self.content = content()
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if style.showHeader, let header = style.header {
                header
                if style.headerDivider {
                    Divider()
                        .padding(.vertical, AppSpacing.sm)
                        .overlay(AppColors.divider(colorScheme))
                }
            }
            content
        }
        .padding(style.isPadded ? AppSpacing.lg : AppSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: style.radius)
                .fill(AppColors.cardBackground(colorScheme))
                .overlay(
                    RoundedRectangle(cornerRadius: style.radius)
                        .stroke(AppColors.cardBorder(colorScheme), lineWidth: 1)
                )
        )
        .clipped()
    }
}

enum AppCardStyle {
    case `default`
    case subtle
    case elevated
    case transparent
    
    var showHeader: Bool { false }
    var header: AnyView? { nil }
    var headerDivider: Bool { false }
    var isPadded: Bool { true }
    var radius: CGFloat {
        switch self {
        case .default: return AppRadius.xl
        case .subtle: return AppRadius.lg
        case .elevated: return AppRadius.xl
        case .transparent: return AppRadius.md
        }
    }
}

// MARK: - Section Header

struct AppSectionHeader: View {
    let icon: String
    let title: String
    var badge: String?
    @Environment(\.colorScheme) private var colorScheme
    
    init(icon: String, title: String, badge: String? = nil) {
        self.icon = icon
        self.title = title
        self.badge = badge
    }
    
    var body: some View {
        HStack(spacing: AppSpacing.sm) {
            Image(systemName: icon)
                .font(.body)
                .foregroundColor(AppColors.textTertiary(colorScheme))
            
            Text(title.uppercased())
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textTertiary(colorScheme))
                .tracking(0.5)
            
            if let badge = badge {
                Text(badge)
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .padding(.horizontal, AppSpacing.sm)
                    .padding(.vertical, AppSpacing.xxs)
                    .background(AppColors.accentBackground(colorScheme))
                    .foregroundColor(AppColors.accentTint(colorScheme))
                    .clipShape(Capsule())
            }
            
            Spacer()
        }
    }
}

// MARK: - Data Row

struct AppDataRow: View {
    let label: String
    let value: String
    var isMonospaced: Bool = false
    var copyAction: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme
    
    var body: some View {
        HStack(alignment: .top, spacing: AppSpacing.xl) {
            Text(label.uppercased())
                .font(.caption)
                .fontWeight(.medium)
                .foregroundColor(AppColors.textTertiary(colorScheme))
                .frame(width: 100, alignment: .leading)
            
            Text(value)
                .font(.body)
                .foregroundColor(AppColors.textPrimary(colorScheme))
                .lineLimit(2)
                .truncationMode(.middle)
                .font(isMonospaced ? .body.monospaced() : .body)
            
            Spacer()
            
            if let copyAction = copyAction {
                AppIconButton(icon: "doc.on.doc", help: "Copy to clipboard", action: copyAction)
            }
        }
        .padding(.vertical, AppSpacing.sm)
    }
}

// MARK: - Pill Button

struct AppPillButton: View {
    let icon: String
    let label: String
    var style: AppPillStyle = .primary
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    
    var body: some View {
        Button(action: action) {
            HStack(spacing: AppSpacing.xs) {
                Image(systemName: icon)
                    .font(.caption)
                Text(label)
                    .font(.subheadline)
            }
            .foregroundColor(style.foregroundColor(colorScheme))
            .padding(.horizontal, AppSpacing.lg)
            .padding(.vertical, AppSpacing.sm)
            .background(style.background(colorScheme))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

enum AppPillStyle {
    case primary
    case secondary
    case success
    case warning
    case danger
    
    func foregroundColor(_ colorScheme: ColorScheme) -> Color {
        switch self {
        case .primary:
            return AppColors.textOnAccent(colorScheme)
        case .secondary:
            return AppColors.textPrimary(colorScheme)
        case .success:
            return AppColors.success(colorScheme)
        case .warning:
            return AppColors.warning(colorScheme)
        case .danger:
            return AppColors.error(colorScheme)
        }
    }
    
    func background(_ colorScheme: ColorScheme) -> Color {
        switch self {
        case .primary:
            return AppColors.brandAccent
        case .secondary:
            return AppColors.cardBackgroundSubtle(colorScheme)
        case .success:
            return AppColors.success(colorScheme).opacity(colorScheme == .dark ? 0.2 : 0.1)
        case .warning:
            return AppColors.warning(colorScheme).opacity(colorScheme == .dark ? 0.2 : 0.1)
        case .danger:
            return AppColors.error(colorScheme).opacity(colorScheme == .dark ? 0.2 : 0.1)
        }
    }
}

// MARK: - Bouncing Progress Bar

struct BouncingProgressBar: View {
    @State private var isExpanded = false

    var body: some View {
        GeometryReader { geo in
            let barWidth = geo.size.width * 0.35
            let travelDistance = geo.size.width - barWidth

            RoundedRectangle(cornerRadius: AppRadius.full)
                .fill(AppGradients.accent)
                .frame(width: barWidth, height: 4)
                .offset(x: isExpanded ? travelDistance : 0)
                .shadow(color: AppColors.brandAccent.opacity(0.4), radius: 6)
                .onAppear {
                    withAnimation(
                        Animation.easeInOut(duration: 1.5)
                            .repeatForever(autoreverses: true)
                    ) {
                        isExpanded = true
                    }
                }
        }
        .frame(height: 4)
        .padding(.horizontal, 60)
    }
}

// MARK: - Continuous Pulse Modifier

// Infinite pulsing animation for icons and decorative elements
struct ContinuousPulse: ViewModifier {
    @State private var isPulsing = false
    var scaleRange: ClosedRange<Double> = 0.95...1.05
    var duration: Double = 1.8
    
    func body(content: Content) -> some View {
        content
            .scaleEffect(isPulsing ? scaleRange.upperBound : scaleRange.lowerBound)
            .onAppear {
                withAnimation(.easeInOut(duration: duration).repeatForever(autoreverses: true)) {
                    isPulsing = true
                }
            }
    }
}

// MARK: - Gradient Assets

enum AppGradients {
    // Warm amber brand accent gradient
    static var accent: LinearGradient {
        LinearGradient(
            colors: [
                AppColors.brandAccent.opacity(0.90),
                AppColors.brandAccentDimmed.opacity(0.80)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }
    
    // Deeper warm-copper gradient for hero/emphasis elements
    static var warmAccent: LinearGradient {
        LinearGradient(
            colors: [
                Color(hue: 0.10, saturation: 0.65, brightness: 0.75).opacity(0.85),
                Color(hue: 0.08, saturation: 0.55, brightness: 0.60).opacity(0.75)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }
    
    // Subtle background gradient for cards
    static func subtleCard(_ colorScheme: ColorScheme) -> LinearGradient {
        colorScheme == .dark ?
            LinearGradient(
                colors: [Color.white.opacity(0.04), Color.white.opacity(0.01)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ) :
            LinearGradient(
                colors: [Color.white.opacity(0.8), Color.white.opacity(0.3)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
    }
}

// MARK: - Animation Presets

enum AppAnimations {
    static let quick: Animation = .easeInOut(duration: 0.15)
    static let standard: Animation = .easeInOut(duration: 0.25)
    static let smooth: Animation = .easeInOut(duration: 0.35)
    static let spring: Animation = .interpolatingSpring(stiffness: 170, damping: 20)
    static let springGentle: Animation = .interpolatingSpring(stiffness: 200, damping: 25)
    
    static func timedAppear(delay: Double = 0) -> Animation {
        .easeOut(duration: 0.4).delay(delay)
    }
}

// MARK: - Motion Language

enum AppMotion {
    /// Entrance: staggered ease-out for content appearing on screen
    static func entrance(delay: Double = 0) -> Animation {
        .easeOut(duration: 0.4).delay(delay)
    }
    
    /// Micro-interaction: spring feel for hover, toggle, press feedback
    static let micro: Animation = .interpolatingSpring(stiffness: 200, damping: 25)
    
    /// State change: content swap, panel show/hide
    static let stateChange: Animation = .easeInOut(duration: 0.25)
    
    /// Quick feedback: press, tap, dismiss
    static let feedback: Animation = .easeOut(duration: 0.12)
    
    /// 3D card tilt: springy chase toward the cursor (like simeydotme's
    /// pokemon-cards-css `.card__rotator` springs). Slightly softer than
    /// `micro` so the tilt eases instead of snapping to the pointer.
    static let tilt: Animation = .interpolatingSpring(stiffness: 170, damping: 22)
}

// MARK: - Typography Scale

enum AppTypography {
    // Display font for large hero text — uses .rounded design for distinctive headings
    static let displayFont = Font.system(.largeTitle, design: .rounded)
    
    // Modular type scale (ratio 1.25) for consistent typographic rhythm
    
    // Display — large hero text
    static let display = Font.system(size: 44, weight: .bold, design: .rounded)
    static let display2 = Font.system(size: 34, weight: .bold, design: .rounded)
    
    // Titles
    static let title1 = Font.system(size: 28, weight: .bold, design: .rounded)
    static let title2 = Font.system(size: 22, weight: .semibold, design: .rounded)
    static let title3 = Font.system(size: 18, weight: .semibold, design: .rounded)
    
    // Headings
    static let headline = Font.system(size: 15, weight: .semibold, design: .rounded)
    static let subheadline = Font.system(size: 15, weight: .medium, design: .rounded)
    
    // Body
    static let body = Font.system(size: 14)
    static let callout = Font.system(size: 13)
    static let footnote = Font.system(size: 12)
    
    // Captions
    static let caption1 = Font.system(size: 11)
    static let caption2 = Font.system(size: 10)
    
    // Light weight variants for contrast
    static let displayLight = Font.system(size: 44, weight: .ultraLight, design: .rounded)
    static let display2Light = Font.system(size: 34, weight: .ultraLight, design: .rounded)
    static let title1Light = Font.system(size: 28, weight: .light, design: .rounded)
    static let title2Light = Font.system(size: 22, weight: .light, design: .rounded)
    static let bodyLight = Font.system(size: 14, weight: .light)
    static let calloutLight = Font.system(size: 13, weight: .light)
    
    // Brand heading shortcuts (SF Rounded for distinctive macOS-native headings)
    static let headingLarge = Font.system(size: 22, weight: .bold, design: .rounded)
    static let headingMedium = Font.system(size: 17, weight: .semibold, design: .rounded)
    static let headingSmall = Font.system(size: 15, weight: .semibold, design: .rounded)
    static let sectionHeader = Font.system(size: 12, weight: .semibold, design: .rounded)
}

// MARK: - Decorative Gradients

enum AppDecorativeGradients {
    // Subtle warm radial gradient for background ambiance
    static var warmGlow: some View {
        RadialGradient(
            colors: [
                AppColors.brandAccent.opacity(0.08),
                AppColors.brandAccent.opacity(0.0)
            ],
            center: .center,
            startRadius: 0,
            endRadius: 400
        )
    }
    
    // Subtle warm tint gradient for card hover states
    static func cardHover(_ colorScheme: ColorScheme) -> LinearGradient {
        LinearGradient(
            colors: [
                AppColors.brandAccent.opacity(colorScheme == .dark ? 0.06 : 0.04),
                Color.clear
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
    
    // Warm amber gradient for primary buttons
    static var buttonPrimary: LinearGradient {
        LinearGradient(
            colors: [
                AppColors.brandAccent,
                AppColors.brandAccentDimmed
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }
}

// MARK: - Surface Tints

enum AppSurfaces {
    // Subtle warm tint overlay for card backgrounds
    static func warmTint(_ colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.black.opacity(0.3)
            : AppColors.brandAccent.opacity(0.03)
    }
}

// MARK: - Retro Effects

enum AppRetroEffects {
    // Subtle CRT-inspired overlay for retro game room feel
    // Uses alternating opacity stripes to mimic scanlines
    static func scanlineOverlay(opacity: Double = 0.03) -> some View {
        Rectangle()
            .fill(
                LinearGradient(
                    colors: [
                        .clear,
                        Color.primary.opacity(opacity),
                        .clear,
                        Color.primary.opacity(opacity * 0.5),
                        .clear
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .allowsHitTesting(false)
    }
}

extension Text {
    func headingLarge() -> Text {
        font(AppTypography.headingLarge)
    }
    func headingMedium() -> Text {
        font(AppTypography.headingMedium)
    }
    func headingSmall() -> Text {
        font(AppTypography.headingSmall)
    }
}

// MARK: - Button Styles

// Primary action button with consistent styling
struct AppPrimaryButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    var accent: Color?
    var foreground: Color?
    var fullWidth: Bool = false
    
    func makeBody(configuration: Configuration) -> some View {
        let resolvedAccent = accent ?? AppColors.accentSecondaryForScheme(colorScheme)
        let resolvedForeground = foreground ?? AppColors.textOnAccent(for: resolvedAccent, colorScheme: colorScheme)
        return configuration.label
            .fontWeight(.semibold)
            .foregroundColor(resolvedForeground)
            .padding(.vertical, AppSpacing.sm)
            .padding(.horizontal, AppSpacing.xl)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(
                Capsule()
                    .fill(resolvedAccent.opacity(configuration.isPressed ? 0.7 : 1.0))
            )
            .opacity(isEnabled ? 1.0 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

// Secondary/outlined button style
struct AppSecondaryButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundColor(AppColors.textPrimary(colorScheme))
            .padding(.vertical, AppSpacing.sm)
            .padding(.horizontal, AppSpacing.lg)
            .background(
                Capsule()
                    .fill(configuration.isPressed ? AppColors.accentBackground(colorScheme) : AppColors.cardBackgroundSubtle(colorScheme))
                    .overlay(
                        Capsule()
                            .stroke(AppColors.cardBorder(colorScheme), lineWidth: 1)
                    )
            )
            .opacity(isEnabled ? 1.0 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

// Action button for settings forms. Unlike native `.bordered`, it has an
// explicit solid background (visible against grouped-form panels) and an
// unmistakable hover state: fill shifts to accent, text shifts to accent.
struct SettingsActionButton: View {
    enum Role { case standard, destructive, success, warning }

    let title: String
    var systemImage: String? = nil
    var role: Role = .standard
    /// Prominent buttons rest on a solid fill (for primary actions); standard
    /// buttons rest on a neutral fill and bloom on hover. Prominent also uses
    /// roomier padding.
    var prominent: Bool = false
    /// Stretch the label to fill available width (for full-bleed rows).
    var fullWidth: Bool = false
    let action: () -> Void

    init(_ title: String, systemImage: String? = nil, role: Role = .standard, prominent: Bool = false, fullWidth: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.role = role
        self.prominent = prominent
        self.fullWidth = fullWidth
        self.action = action
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    private var accent: Color { AppColors.accentSecondaryForScheme(colorScheme) }
    private var roleFill: Color {
        switch role {
        case .standard:
            return accent
        case .destructive:
            return AppColors.error(colorScheme)
        case .success:
            return AppColors.success(colorScheme)
        case .warning:
            return AppColors.warning(colorScheme)
        }
    }
    /// Rest-state tint: deep accent on light mode (keeps hue, holds contrast
    /// on pale fills), bright accent on dark mode.
    private var restTint: Color {
        switch role {
        case .standard:
            return colorScheme == .dark ? accent : AppColors.accentDarkForScheme(colorScheme)
        case .destructive:
            return AppColors.error(colorScheme)
        case .success:
            return AppColors.success(colorScheme)
        case .warning:
            return AppColors.warning(colorScheme)
        }
    }
    private var isActive: Bool { isHovered || isFocused }
    private var hoverAnimation: Animation {
        reduceMotion
            ? .easeOut(duration: 0.1)
            : .interpolatingSpring(stiffness: 320, damping: 20)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: prominent ? 13 : 11, weight: .medium))
                        .frame(width: prominent ? 20 : nil)
                }
                if !title.isEmpty {
                    Text(title)
                        .font(.system(size: prominent ? 14 : 12))
                }
                if fullWidth {
                    Spacer(minLength: 0)
                }
            }
            .foregroundColor(foreground)
            .padding(.horizontal, title.isEmpty ? 7 : (prominent ? 16 : 10))
            .padding(.vertical, prominent ? 8 : 4)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: prominent ? 32 : 22)
            .background(
                RoundedRectangle(cornerRadius: prominent ? 8 : 6)
                    .fill(background)
                    .shadow(color: shadowColor, radius: isActive ? 6 : 0, y: isActive ? 1 : 0)
            )
            .overlay(
                RoundedRectangle(cornerRadius: prominent ? 8 : 6)
                    .strokeBorder(stroke, lineWidth: 1)
            )
            .scaleEffect(isActive && !reduceMotion ? 1.04 : 1.0)
            .brightness(isActive && prominent ? 0.07 : 0)
            .animation(hoverAnimation, value: isHovered)
            .animation(hoverAnimation, value: isFocused)
            .focused($isFocused)
        }
        .buttonStyle(SettingsActionPressStyle())
        .onHover { isHovered = $0 }
        .opacity(isEnabled ? 1 : 0.45)
    }

    private var foreground: Color {
        if prominent || isActive {
            return AppColors.textOnAccent(for: roleFill, colorScheme: colorScheme)
        }
        // Rest tint keeps hue only while it holds contrast on the rest
        // fill; otherwise the helper falls back to primary text.
        return AppColors.legibleText(
            prefer: restTint,
            on: AppColors.buttonBackground(colorScheme),
            colorScheme: colorScheme
        )
    }

    private var background: Color {
        if prominent { return roleFill }
        guard isActive else { return AppColors.buttonBackground(colorScheme) }
        return roleFill
    }

    private var stroke: Color {
        if isActive { return .clear }
        return Color(nsColor: .separatorColor)
    }

    private var shadowColor: Color {
        switch role {
        case .standard:
            return accent.opacity(0.35)
        case .destructive:
            return AppColors.error(colorScheme).opacity(0.35)
        case .success:
            return AppColors.success(colorScheme).opacity(0.35)
        case .warning:
            return AppColors.warning(colorScheme).opacity(0.35)
        }
    }
}

private struct SettingsActionPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1.0)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
    }
}

// Icon-only button with hover fill. Base text meets minimum contrast
// (textSecondary); hover raises to textPrimary on a subtle fill.
struct AppIconButton: View {
    let icon: String
    var font: Font = .caption
    var help: String? = nil
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(font)
                .foregroundColor(isHovered ? AppColors.textPrimary(colorScheme) : AppColors.textSecondary(colorScheme))
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isHovered ? AppColors.cardBackgroundSubtle(colorScheme) : .clear)
                )
                .scaleEffect(isHovered && !reduceMotion ? 1.08 : 1.0)
                .animation(
                    reduceMotion ? .easeOut(duration: 0.1) : .interpolatingSpring(stiffness: 320, damping: 20),
                    value: isHovered
                )
        }
        .buttonStyle(.plain)
        .help(help ?? "")
        .onHover { isHovered = $0 }
    }
}

// MARK: - Toggle Styles

struct AppToggleStyle: ToggleStyle {
    @Environment(\.colorScheme) private var colorScheme
    
    func makeBody(configuration: Configuration) -> some View {
        let accent = AppColors.accentSecondaryForScheme(colorScheme)
        return Button(action: {
            withAnimation(.interpolatingSpring(stiffness: 200, damping: 25)) {
                configuration.isOn.toggle()
            }
        }) {
            HStack(spacing: AppSpacing.md) {
                configuration.label
                
                Spacer()
                
                ZStack {
                    Capsule()
                        .fill(configuration.isOn ?
                            accent.opacity(0.3) :
                            AppColors.cardBackgroundSubtle(colorScheme))
                        .frame(width: 40, height: 24)
                    
                    Circle()
                        .fill(configuration.isOn ? accent : AppColors.textMuted(colorScheme))
                        .frame(width: 20, height: 20)
                        .offset(x: configuration.isOn ? 8 : -8)
                }
                .animation(.interpolatingSpring(stiffness: 200, damping: 25), value: configuration.isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Search Field

struct AppSearchField: View {
    @Binding var text: String
    var placeholder: String = "Search..."
    var onSubmit: (() -> Void)? = nil
    // Optional external focus binding so callers can programmatically focus
    // the underlying TextField (e.g. for Cmd+F or type-to-search). When nil,
    // a private local @FocusState is used.
    var focusBinding: FocusState<Bool>.Binding? = nil
    @FocusState private var localFocus: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var isFocused: Bool {
        focusBinding?.wrappedValue ?? localFocus
    }

    var body: some View {
        let accent = AppColors.accentSecondaryForScheme(colorScheme)
        return HStack(spacing: AppSpacing.sm) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(isFocused ? accent : AppColors.textTertiary(colorScheme))
                .font(.footnote)
            
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.body)
                .foregroundColor(AppColors.textPrimary(colorScheme))
                .focused(focusBinding ?? $localFocus)
                .onSubmit { onSubmit?() }
            
            if !text.isEmpty {
                AppIconButton(icon: "xmark.circle.fill", font: .footnote, action: { text = "" })
            }
        }
        .padding(.horizontal, AppSpacing.md)
        .padding(.vertical, AppSpacing.sm)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.lg)
                .fill(isFocused ?
                    AppColors.accentBackground(colorScheme) :
                    AppColors.cardBackgroundSubtle(colorScheme))
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.lg)
                        .stroke(isFocused ? accent.opacity(0.3) : AppColors.cardBorder(colorScheme), lineWidth: 1)
                )
        )
        .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

// MARK: - Empty State

struct AppEmptyState: View {
    let icon: String
    let title: String
    let description: String
    var actionLabel: String?
    var action: (() -> Void)? = nil
    @State private var iconAppeared = false
    @State private var titleAppeared = false
    @State private var descriptionAppeared = false
    @State private var buttonAppeared = false
    @State private var isPulsing = false
    @Environment(\.colorScheme) private var colorScheme
    
    var body: some View {
        VStack(spacing: AppSpacing.xl) {
            Image(systemName: icon)
                .font(.system(size: 56))
                .foregroundColor(AppColors.textMuted(colorScheme))
                .scaleEffect(isPulsing ? 1.05 : 0.95)
                .opacity(iconAppeared ? 1 : 0)
            
            Text(title)
                .font(.title3)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textSecondary(colorScheme))
                .opacity(titleAppeared ? 1 : 0)
            
            Text(description)
                .font(.body)
                .foregroundColor(AppColors.textTertiary(colorScheme))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
                .opacity(descriptionAppeared ? 1 : 0)
            
            if let actionLabel = actionLabel, let action = action {
                Button(actionLabel, action: action)
                    .buttonStyle(AppPrimaryButtonStyle())
                    .opacity(buttonAppeared ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            // Staggered appearance: icon -> title -> description -> button
            withAnimation(.interpolatingSpring(stiffness: 200, damping: 25)) {
                iconAppeared = true
                isPulsing = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                withAnimation(.interpolatingSpring(stiffness: 200, damping: 25)) {
                    titleAppeared = true
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                withAnimation(.interpolatingSpring(stiffness: 200, damping: 25)) {
                    descriptionAppeared = true
                }
            }
            if actionLabel != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    withAnimation(.interpolatingSpring(stiffness: 200, damping: 25)) {
                        buttonAppeared = true
                    }
                }
            }
        }
    }
}

// MARK: - Chip / Filter

struct AppChip: View, Identifiable {
    let id: String
    let label: String
    var icon: String? 
    var isSelected: Bool
    var accent: Color?
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    
    init(
        label: String,
        icon: String? = nil,
        isSelected: Bool = false,
        accent: Color? = nil,
        action: @escaping () -> Void
    ) {
        self.id = label
        self.label = label
        self.icon = icon
        self.isSelected = isSelected
        self.accent = accent
        self.action = action
    }
    
    var body: some View {
        let resolvedAccent = accent ?? AppColors.accentSecondaryForScheme(colorScheme)
        let selectedFill = AppColors.selectedFill(for: resolvedAccent)
        return Button(action: action) {
            HStack(spacing: AppSpacing.xs) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(.caption2)
                }
                Text(label)
                    .font(.subheadline)
            }
            .padding(.horizontal, AppSpacing.md)
            .padding(.vertical, AppSpacing.sm)
            .foregroundColor(isSelected ? AppColors.textOnAccent(for: selectedFill, colorScheme: colorScheme) : AppColors.textPrimary(colorScheme))
            .background(
                Capsule()
                    .fill(isSelected ? selectedFill : AppColors.cardBackgroundSubtle(colorScheme))
            )
            .scaleEffect(isSelected ? 1.05 : 1.0)
        }
        .buttonStyle(.plain)
        .animation(.interpolatingSpring(stiffness: 200, damping: 25), value: isSelected)
    }
}

// MARK: - Settings Section Card

// A reusable card component for settings sections with consistent styling.
// Provides a titled container with proper spacing, padding, and background.
struct SettingsSectionCard<Content: View>: View {
    let title: String
    let icon: String?
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var colorScheme
    
    init(_ title: String, icon: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content()
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.lg) {
            // Header
            HStack(spacing: AppSpacing.sm) {
                if let icon = icon {
                Image(systemName: icon)
                    .font(.body)
                    .foregroundStyle(AppColors.textTertiary(colorScheme))
                }
                Text(title)
                    .font(.headline)
            }
            
            // Content
            content
        }
        .padding(AppSpacing.xl)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.xl)
                .fill(AppColors.cardBackgroundSubtle(colorScheme))
        )
    }
}

// A settings row with a label and control, properly aligned.
// Uses `.top` vertical alignment so wrapped labels and multi-line descriptions
// stay flush with the top of the control (consistent across toggles, pickers,
// and buttons — which all have varying intrinsic heights and otherwise drift
// when paired with multi-line text).
struct SettingsRow<Content: View>: View {
    let label: String
    let description: String?
    @ViewBuilder var control: Content
    @Environment(\.colorScheme) private var colorScheme

    init(_ label: String, description: String? = nil, @ViewBuilder control: () -> Content) {
        self.label = label
        self.description = description
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .top, spacing: AppSpacing.xl) {
            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                Text(label)
                    .font(.body)
                if let description = description {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(AppColors.textSecondary(colorScheme))
                }
            }
            Spacer(minLength: AppSpacing.md)
            control
        }
        .padding(.vertical, AppSpacing.sm)
    }
}

// MARK: - Stat Card

struct AppStatCard: View {
    let icon: String
    let value: String
    let label: String
    var accent: Color?
    @Environment(\.colorScheme) private var colorScheme
    
    var body: some View {
        let resolvedAccent = accent ?? AppColors.accentForScheme(colorScheme)
        return VStack(spacing: AppSpacing.sm) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundColor(resolvedAccent)
            
            Text(value)
                .font(.headline)
                .fontWeight(.bold)
                .foregroundColor(AppColors.textPrimary(colorScheme))
            
            Text(label)
                .font(.caption)
                .foregroundColor(AppColors.textTertiary(colorScheme))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AppSpacing.lg)
        .padding(.horizontal, AppSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.lg)
                .fill(AppColors.cardBackgroundSubtle(colorScheme))
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.lg)
                        .stroke(AppColors.cardBorder(colorScheme), lineWidth: 1)
                )
        )
    }
}

// MARK: - Text Fields

/// A canonical text input with cardinal surface styling.
/// Use for free-form value entry in settings forms.
struct AppTextField: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    var systemImage: String?
    var monospaced: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    init(_ title: String, text: Binding<String>, placeholder: String = "", systemImage: String? = nil, monospaced: Bool = false) {
        self.title = title
        self._text = text
        self.placeholder = placeholder
        self.systemImage = systemImage
        self.monospaced = monospaced
    }

    var body: some View {
        TextField(title, text: $text, prompt: placeholder.isEmpty ? nil : Text(placeholder))
            .textFieldStyle(.plain)
            .font(monospaced ? .body.monospaced() : .body)
            .foregroundColor(AppColors.textPrimary(colorScheme))
            .padding(.horizontal, AppSpacing.md)
            .padding(.vertical, AppSpacing.sm)
            .background(
                RoundedRectangle(cornerRadius: AppRadius.md)
                    .fill(AppColors.cardBackgroundSubtle(colorScheme))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.md)
                            .stroke(AppColors.cardBorder(colorScheme), lineWidth: 1)
                    )
            )
    }
}

/// A canonical secure input with cardinal surface styling.
struct AppSecureField: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    var systemImage: String?
    @Environment(\.colorScheme) private var colorScheme

    init(_ title: String, text: Binding<String>, placeholder: String = "", systemImage: String? = nil) {
        self.title = title
        self._text = text
        self.placeholder = placeholder
        self.systemImage = systemImage
    }

    var body: some View {
        SecureField(title, text: $text, prompt: placeholder.isEmpty ? nil : Text(placeholder))
            .textFieldStyle(.plain)
            .font(.body)
            .foregroundColor(AppColors.textPrimary(colorScheme))
            .padding(.horizontal, AppSpacing.md)
            .padding(.vertical, AppSpacing.sm)
            .background(
                RoundedRectangle(cornerRadius: AppRadius.md)
                    .fill(AppColors.cardBackgroundSubtle(colorScheme))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppRadius.md)
                            .stroke(AppColors.cardBorder(colorScheme), lineWidth: 1)
                    )
            )
    }
}

// MARK: - Info Row

/// A label + monospaced value row with an optional trailing button.
/// Used wherever a settings view needs to display a path, identifier,
/// or other read-only value with optional actions (Reveal in Finder, Copy, etc.).
struct AppInfoRow<Trailing: View>: View {
    let label: String
    let value: String
    let valueMonospaced: Bool
    let truncate: Text.TruncationMode
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.colorScheme) private var colorScheme

    init(_ label: String,
         value: String,
         monospaced: Bool = true,
         truncate: Text.TruncationMode = .middle,
         @ViewBuilder trailing: @escaping () -> Trailing) {
        self.label = label
        self.value = value
        self.valueMonospaced = monospaced
        self.truncate = truncate
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: AppSpacing.md) {
            Text(label)
                .font(.body)
            Spacer(minLength: AppSpacing.md)
            Text(value)
                .font(valueMonospaced ? .callout.monospaced() : .callout)
                .lineLimit(1)
                .truncationMode(truncate)
                .foregroundStyle(AppColors.textSecondary(colorScheme))
                .help(value)
            trailing()
        }
        .padding(.vertical, AppSpacing.xs)
    }
}

/// Convenience: a directory path row with a "Reveal in Finder" trailing button.
struct AppPathRow: View {
    let label: String
    let url: URL
    let monospaced: Bool
    @Environment(\.colorScheme) private var colorScheme

    init(_ label: String, url: URL, monospaced: Bool = true) {
        self.label = label
        self.url = url
        self.monospaced = monospaced
    }

    var body: some View {
        AppInfoRow(label, value: url.path, monospaced: monospaced) {
            AppIconButton(icon: "folder", help: "Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }
}

// MARK: - Toast

/// Style variants for `AppToast`.
enum AppToastStyle {
    case success
    case info
    case warning
    case error

    func background(_ colorScheme: ColorScheme) -> Color {
        switch self {
        case .success: return AppColors.success(colorScheme)
        case .info:    return AppColors.accentSecondaryForScheme(colorScheme)
        case .warning: return AppColors.warning(colorScheme)
        case .error:   return AppColors.error(colorScheme)
        }
    }

    func icon() -> String {
        switch self {
        case .success: return "checkmark.circle.fill"
        case .info:    return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error:   return "xmark.octagon.fill"
        }
    }
}

/// A transient feedback pill rendered as an overlay.
/// Render inside `.overlay(alignment: .bottom)` and toggle visibility
/// via `withAnimation`; the toast auto-dismisses after `duration`.
struct AppToast: View {
    let message: String
    let style: AppToastStyle
    var duration: TimeInterval = 3
    var onDismiss: (() -> Void)?
    @Environment(\.colorScheme) private var colorScheme
    @State private var visible: Bool = true

    var body: some View {
        if visible {
            HStack(spacing: AppSpacing.sm) {
                Image(systemName: style.icon())
                    .foregroundStyle(.white)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, AppSpacing.xl)
            .padding(.vertical, AppSpacing.lg)
            .background(style.background(colorScheme).opacity(0.95))
            .clipShape(Capsule())
            .shadow(radius: AppRadius.lg)
            .padding(.bottom, AppSpacing.xl5)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
                    withAnimation {
                        visible = false
                        onDismiss?()
                    }
                }
            }
        }
    }
}

// MARK: - Stat Group

/// Horizontal three-up stat group: three equally-spaced `AppStatCard`s
/// separated by 1pt vertical dividers.
/// Replaces the hand-rolled three-up stat tiles found in several settings views.
struct StatGroup: View {
    let primary: AppStatCard
    let secondary: AppStatCard
    let tertiary: AppStatCard
    @Environment(\.colorScheme) private var colorScheme

    init(_ primary: AppStatCard, _ secondary: AppStatCard, _ tertiary: AppStatCard) {
        self.primary = primary
        self.secondary = secondary
        self.tertiary = tertiary
    }

    var body: some View {
        HStack(spacing: AppSpacing.xl) {
            primary
            Divider()
                .frame(height: 40)
                .overlay(AppColors.divider(colorScheme))
            secondary
            Divider()
                .frame(height: 40)
                .overlay(AppColors.divider(colorScheme))
            tertiary
        }
        .padding(.vertical, AppSpacing.md)
        .frame(maxWidth: .infinity)
    }
}