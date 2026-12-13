import SwiftUI

/// Visual representation of the TV Mode search keyboard. The model owns focus
/// and availability; this view only draws the keys and forwards activation.
struct TVModeSearchKeyboardView: View {
    @ObservedObject var model: TVModeSearchModel
    let theme: TVModeSettings.Theme

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.tvModeScale) private var scale

    var body: some View {
        let palette = TVModePalette(theme: theme, colorScheme: colorScheme)

        VStack(spacing: 7 * scale) {
            ForEach(Array(TVModeSearchModel.keyboardRows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 7 * scale) {
                    ForEach(row) { key in
                        keyButton(key, palette: palette)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func keyButton(
        _ key: TVModeSearchKey,
        palette: TVModePalette
    ) -> some View {
        let enabled = model.isEnabled(key)
        let focused = model.focusZone == .keyboard && model.focusedKey == key

        Button {
            model.activate(key)
        } label: {
            Group {
                switch key {
                case .letter(let character):
                    Text(verbatim: String(character))
                case .space:
                    Text("tvMode.search.space")
                case .delete:
                    Image(systemName: "delete.left.fill")
                case .clear:
                    Text("tvMode.search.clear")
                }
            }
            .font(.system(size: key.isLetter ? 17 * scale : 12 * scale, weight: .bold, design: .rounded))
            .foregroundStyle(enabled ? palette.textPrimary : palette.textTertiary.opacity(0.38))
            .frame(width: keyWidth(for: key), height: 42 * scale)
            .background(
                RoundedRectangle(cornerRadius: 8 * scale, style: .continuous)
                    .fill(enabled ? palette.panelFillStrong : palette.panelFill.opacity(0.35))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8 * scale, style: .continuous)
                    .strokeBorder(
                        focused ? palette.focusRing : palette.panelStroke,
                        lineWidth: (focused ? 2.5 : 1) * scale
                    )
            )
            .shadow(color: focused ? palette.shadow : .clear, radius: 10 * scale, y: 3 * scale)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(accessibilityLabel(for: key))
    }

    private func accessibilityLabel(for key: TVModeSearchKey) -> Text {
        switch key {
        case .letter(let character):
            return Text(verbatim: String(character))
        case .space:
            return Text("tvMode.search.space")
        case .delete:
            return Text("tvMode.search.hint.delete")
        case .clear:
            return Text("tvMode.search.clear")
        }
    }

    private func keyWidth(for key: TVModeSearchKey) -> CGFloat {
        switch key {
        case .letter: return 48 * scale
        case .space: return 220 * scale
        case .delete, .clear: return 78 * scale
        }
    }
}
