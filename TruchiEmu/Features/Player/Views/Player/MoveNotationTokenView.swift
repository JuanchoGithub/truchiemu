import SwiftUI
import AppKit

struct MoveNotationTokenView: View {
    let token: NotationToken
    var isHighlighted: Bool = false
    var compact: Bool = false
    /// Extra size multiplier on top of the cached image size. The live input
    /// strip uses this to stay narrow.
    var scale: CGFloat = 1

    private var nsImage: NSImage {
        switch token {
        case .buttonKeyLabel(let btnType, let keyLabel):
            return NotationTokenImageCache.shared.image(for: .button(btnType), highlighted: isHighlighted, compact: compact, keyLabel: keyLabel)
        default:
            return NotationTokenImageCache.shared.image(for: token, highlighted: isHighlighted, compact: compact)
        }
    }

    var body: some View {
        if scale == 1 {
            Image(nsImage: nsImage)
        } else {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .frame(width: nsImage.size.width * scale, height: nsImage.size.height * scale)
        }
    }
}

struct MoveNotationTokenRow: View {
    let tokens: [NotationToken]
    var matchedStepCount: Int = 0
    var compact: Bool = false

    var body: some View {
        let stepMap = buildStepToTokenMap()
        HStack(spacing: NotationMetrics.tokenSpacing) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { index, token in
                let stepIdx = stepMap[index]
                let isHighlighted = stepIdx != nil && stepIdx! < matchedStepCount

                MoveNotationTokenView(
                    token: token,
                    isHighlighted: isHighlighted && matchedStepCount > 0,
                    compact: compact
                )
            }
        }
    }

    private func buildStepToTokenMap() -> [Int: Int] {
        var map: [Int: Int] = [:]
        var stepIdx = 0
        var stepHasContent = false
        var stepHasDirection = false
        var previousWasSeparator = false

        for (tokenIdx, token) in tokens.enumerated() {
            switch token {
            case .separator:
                // A separator joins two buttons of the same step.
                previousWasSeparator = true
                continue
            case .alternative:
                stepIdx += 1
                stepHasContent = false
                stepHasDirection = false
                previousWasSeparator = false
                continue
            case .direction, .charge, .motion, .motion360, .air, .standClose:
                if stepHasContent {
                    stepIdx += 1
                    stepHasContent = false
                }
                stepHasDirection = true
            case .button, .buttonKeyLabel:
                // A button after a direction belongs to the same step. Two
                // button-only steps are two separate steps.
                if stepHasContent && !stepHasDirection && !previousWasSeparator {
                    stepIdx += 1
                    stepHasContent = false
                    stepHasDirection = false
                }
            case .wait, .holdButton, .rapidPress, .hitLevel:
                previousWasSeparator = false
                continue
            }
            previousWasSeparator = false
            map[tokenIdx] = stepIdx
            stepHasContent = true
        }
        return map
    }
}
