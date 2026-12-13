import SwiftUI

/// Controller-first search controls for TV Mode. The matching games replace
/// the normal game row while the query is visible. This view supplies the
/// query field and predictive keyboard below that row. When the controls hide,
/// the normal hero panel and row return for the matching games.
struct TVModeSearchView: View {
    @ObservedObject var model: TVModeSearchModel
    @StateObject private var nav = TVModeSearchNavContext()

    let theme: TVModeSettings.Theme
    let onOpenResult: (ROM) -> Void
    let onHideSearch: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.tvModeScale) private var scale
    @ObservedObject private var loc = LocalizationManager.shared

    init(
        model: TVModeSearchModel,
        theme: TVModeSettings.Theme,
        onOpenResult: @escaping (ROM) -> Void,
        onHideSearch: @escaping () -> Void
    ) {
        self.model = model
        self.theme = theme
        self.onOpenResult = onOpenResult
        self.onHideSearch = onHideSearch
    }

    var body: some View {
        let palette = TVModePalette(theme: theme, colorScheme: colorScheme)

        VStack(spacing: 12 * scale) {
            searchHeader(palette)
                .frame(maxWidth: .infinity)

            keyboardPanel(palette)
                .frame(width: 760 * scale)

            hintBar(palette)
        }
        .padding(.top, 10 * scale)
        .frame(maxWidth: .infinity)
        .background(palette.scrimBottom)
        .gamepadNavContext(nav)
        .onAppear {
            nav.bind(model: model, onOpenResult: onOpenResult, onHideSearch: onHideSearch)
        }
        .onDisappear { nav.unbind() }
    }

    private func searchHeader(_ palette: TVModePalette) -> some View {
        HStack(spacing: 14 * scale) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 18 * scale, weight: .semibold))
                .foregroundStyle(palette.accent)

            Text(verbatim: model.query.isEmpty ? loc.localized("tvMode.search.placeholder") : model.query)
                .font(.system(size: 22 * scale, weight: .semibold, design: .rounded))
                .foregroundStyle(model.query.isEmpty ? palette.textTertiary : palette.textPrimary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(verbatim: resultCountText)
                .font(.system(size: 13 * scale, weight: .medium))
                .foregroundStyle(palette.textSecondary)
        }
        .padding(.horizontal, 18 * scale)
        .padding(.vertical, 12 * scale)
        .background(
            RoundedRectangle(cornerRadius: 12 * scale, style: .continuous)
                .fill(palette.panelFillStrong)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12 * scale, style: .continuous)
                .strokeBorder(palette.panelStroke, lineWidth: 1 * scale)
        )
    }

    private func keyboardPanel(_ palette: TVModePalette) -> some View {
        VStack(spacing: 12 * scale) {
            TVModeSearchKeyboardView(model: model, theme: theme)

            Text("tvMode.search.keyboardHint")
                .font(.system(size: 11 * scale, weight: .medium))
                .foregroundStyle(palette.textTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16 * scale)
        .background(
            RoundedRectangle(cornerRadius: 14 * scale, style: .continuous)
                .fill(palette.panelFill.opacity(0.72))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14 * scale, style: .continuous)
                .strokeBorder(palette.panelStroke, lineWidth: 1 * scale)
        )
    }

    private func hintBar(_ palette: TVModePalette) -> some View {
        HStack(spacing: 18 * scale) {
            let selectLabel = model.focusZone == .keyboard
                ? loc.localized("tvMode.search.hint.type")
                : loc.localized("tvMode.hint.open")
            let cancelLabel = model.query.isEmpty
                ? loc.localized("tvMode.search.hint.close")
                : loc.localized("tvMode.search.hint.clear")

            hint("A", selectLabel)
            hint("X", loc.localized("tvMode.search.hint.delete"))
            hint("B", cancelLabel)
            hint("Y", loc.localized("tvMode.search.space"))
            hint("L1", loc.localized("tvMode.search.hint.results"))
            hint("R1", loc.localized("tvMode.search.hint.keyboard"))
            hint("SELECT", loc.localized("tvMode.search.hint.close"))
        }
        .foregroundStyle(palette.textSecondary)
    }

    private func hint(_ glyph: String, _ label: String) -> some View {
        let palette = TVModePalette(theme: theme, colorScheme: colorScheme)

        return HStack(spacing: 6 * scale) {
            Text(verbatim: glyph)
                .font(.system(size: 10 * scale, weight: .heavy, design: .rounded))
                .foregroundStyle(palette.textPrimary)
                .padding(.horizontal, 7 * scale)
                .padding(.vertical, 4 * scale)
                .background(Capsule().fill(palette.panelFillStrong))
            Text(verbatim: label)
                .font(.system(size: 11 * scale, weight: .semibold))
        }
    }

    private var resultCountText: String {
        let count = model.results.count
        if count == 1 { return loc.localized("tvMode.search.resultOne") }
        return loc.localized("tvMode.search.resultMany")
            .replacingOccurrences(of: "{count}", with: "\(count)")
    }
}

/// Routes controller input to the TV Mode search model.
@MainActor
final class TVModeSearchNavContext: GamepadNavContext {
    override var priority: Int { 90 }

    private weak var model: TVModeSearchModel?
    private var onOpenResult: ((ROM) -> Void)?
    private var onHideSearch: (() -> Void)?

    func bind(
        model: TVModeSearchModel,
        onOpenResult: @escaping (ROM) -> Void,
        onHideSearch: @escaping () -> Void
    ) {
        self.model = model
        self.onOpenResult = onOpenResult
        self.onHideSearch = onHideSearch
    }

    func unbind() {
        model = nil
        onOpenResult = nil
        onHideSearch = nil
    }

    func insertText(_ text: String) {
        guard let character = text.first else { return }
        model?.append(character: character)
    }

    func insertSpace() {
        model?.appendSpace()
    }

    func deleteBackward() {
        model?.deleteBackward()
    }

    override func handleAction(_ action: GamepadNavAction) {
        guard let model else { return }

        switch action {
        case .navigateUp: model.moveFocus(.up)
        case .navigateDown: model.moveFocus(.down)
        case .navigateLeft: model.moveFocus(.left)
        case .navigateRight: model.moveFocus(.right)
        case .select:
            if model.focusZone == .keyboard {
                model.activateFocusedKey()
            } else if let result = model.selectedResult {
                onOpenResult?(result)
            }
        case .cancel:
            if model.handleCancel() { onHideSearch?() }
        case .contextMenu:
            model.appendSpace()
        case .toggleViewMode:
            model.deleteBackward()
        case .launchGame:
            onHideSearch?()
        case .focusPrevZone:
            model.focusResults()
        case .focusNextZone:
            model.focusKeyboard()
        case .openSettings:
            onHideSearch?()
        default:
            break
        }
    }
}
