import SwiftUI

struct MoveListOverlay: View {
    @ObservedObject var viewModel: MoveListOverlayViewModel
    @ObservedObject var windowController: StandaloneGameWindowController
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    @State private var panelOffset = CGSize(
        width: AppSettings.getDouble("moveListPanelOffsetX"),
        height: AppSettings.getDouble("moveListPanelOffsetY")
    )
    @State private var panelBaseOffset = CGSize(
        width: AppSettings.getDouble("moveListPanelOffsetX"),
        height: AppSettings.getDouble("moveListPanelOffsetY")
    )

    @StateObject private var navContext = GamepadCustomNavContext(priority: 105)
    @State private var focusedKey: String?

    private enum FocusKey {
        static let buttonDisplay = "buttonDisplay"
        static let moveBack = "moveBack"
        static let moveClose = "moveClose"
        static let selectedCharacter = "selectedCharacter"
        static let cancel = "cancel"

        static func character(_ id: String) -> String { "character:\(id)" }
        static func set(_ id: String) -> String { "set:\(id)" }
        static func section(_ characterID: String, _ section: String) -> String {
            "section:\(characterID):\(section)"
        }
        static func enableAll(_ id: String) -> String { "enableAll:\(id)" }
        static func disableAll(_ id: String) -> String { "disableAll:\(id)" }
        static func saveAndSelect(_ id: String) -> String { "saveAndSelect:\(id)" }
        static func move(_ index: Int) -> String { "move:\(index)" }
    }

    /// The live input strip renders 30% smaller than the move rows so it
    /// stays narrow when a long motion is on screen.
    private static let inputStripScale: CGFloat = 0.7

    var body: some View {
        Group {
            if viewModel.needsCharacterSelection {
                ZStack {
                    Color.black.opacity(0.3)
                        .ignoresSafeArea()
                        .onTapGesture {
                            viewModel.showCharacterSelection()
                        }
                    characterSelectionPanel
                }
            } else if viewModel.isOverlayVisible {
                moveListPanel
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            configureNavContext()
        }
        .onReceive(navContext.$focusIndex) { index in
            let items = focusItems
            focusedKey = items.indices.contains(index) ? items[index] : nil
        }
        .onChange(of: focusItems) { _, items in
            if items.isEmpty {
                focusedKey = nil
            } else if navContext.focusIndex >= items.count {
                navContext.focusIndex = items.count - 1
                focusedKey = items[items.count - 1]
            } else if focusedKey == nil || !items.contains(focusedKey ?? "") {
                focusedKey = items[min(navContext.focusIndex, items.count - 1)]
            }
        }
        .gamepadNavContext(navContext)
    }

    // MARK: - Gamepad navigation

    private func isFocused(_ key: String) -> Bool {
        focusedKey == key
    }

    private var focusItems: [String] {
        var items: [String] = []

        if viewModel.needsCharacterSelection {
            for character in viewModel.characters {
                items.append(FocusKey.character(character.id))
                items.append(FocusKey.set(character.id))
                if viewModel.expandedCharacterId == character.id {
                    for section in viewModel.sectionsForCharacter(character) {
                        items.append(FocusKey.section(character.id, section))
                    }
                    items.append(FocusKey.enableAll(character.id))
                    items.append(FocusKey.disableAll(character.id))
                    items.append(FocusKey.saveAndSelect(character.id))
                }
            }
            if viewModel.enabledCharacterName != nil {
                items.append(FocusKey.buttonDisplay)
            }
            items.append(FocusKey.cancel)
        } else if viewModel.isOverlayVisible {
            items.append(FocusKey.moveBack)
            items.append(FocusKey.moveClose)
            if viewModel.selectedCharacterName != nil,
               viewModel.characters.contains(where: { $0.name == viewModel.selectedCharacterName }) {
                items.append(FocusKey.selectedCharacter)
            }
            items += (0..<viewModel.filteredMoves.count).map { FocusKey.move($0) }
        }

        return items
    }

    private func configureNavContext() {
        navContext.onAction = { action, index in
            handleNavAction(action, index: index)
        }
        navContext.onDismiss = {
            windowController.toggleMoveListOverlay()
        }
        if focusedKey == nil {
            syncFocus(to: focusItems.first)
        }
    }

    private func syncFocus(to key: String?) {
        let items = focusItems
        guard !items.isEmpty else {
            focusedKey = nil
            return
        }
        let index = key.flatMap { items.firstIndex(of: $0) } ?? 0
        navContext.focusIndex = index
        focusedKey = items[index]
    }

    private func handleNavAction(_ action: GamepadNavAction, index: Int) -> Bool {
        let items = focusItems
        guard items.indices.contains(index) else {
            syncFocus(to: items.first)
            return true
        }
        let key = items[index]
        switch action {
        case .navigateUp:
            moveFocus(by: -1, items: items)
            return true
        case .navigateDown:
            moveFocus(by: 1, items: items)
            return true
        case .navigateLeft:
            if key == FocusKey.buttonDisplay {
                cycleButtonDisplay(by: -1)
            }
            return true
        case .navigateRight:
            if key == FocusKey.buttonDisplay {
                cycleButtonDisplay(by: 1)
            }
            return true
        case .select:
            activate(key)
            return true
        case .cancel:
            if !viewModel.needsCharacterSelection {
                viewModel.showCharacterSelection()
                syncFocus(to: focusItems.first)
            } else {
                windowController.toggleMoveListOverlay()
            }
            return true
        case .focusSearch:
            return true
        case .scrollUp:
            moveFocus(by: -3, items: items)
            return true
        case .scrollDown:
            moveFocus(by: 3, items: items)
            return true
        case .pageUp:
            moveFocus(by: -8, items: items)
            return true
        case .pageDown:
            moveFocus(by: 8, items: items)
            return true
        default:
            return false
        }
    }

    private func moveFocus(by delta: Int, items: [String]) {
        guard !items.isEmpty else { return }
        let next = min(max(navContext.focusIndex + delta, 0), items.count - 1)
        if next == navContext.focusIndex {
            focusedKey = items[next]
        } else {
            navContext.focusIndex = next
        }
    }

    private func activate(_ key: String) {
        if key == FocusKey.buttonDisplay {
            cycleButtonDisplay(by: 1)
        } else if key == FocusKey.moveBack {
            goBackToCharacterSelection()
        } else if key == FocusKey.moveClose {
            windowController.toggleMoveListOverlay()
        } else if key == FocusKey.selectedCharacter {
            windowController.deselectCurrentCharacter()
        } else if key == FocusKey.cancel {
            windowController.toggleMoveListOverlay()
        } else if key.hasPrefix("character:") {
            let id = String(key.dropFirst("character:".count))
            if let character = viewModel.characters.first(where: { $0.id == id }) {
                viewModel.toggleCharacter(character)
                syncFocus(to: key)
            }
        } else if key.hasPrefix("set:") {
            let id = String(key.dropFirst("set:".count))
            if let character = viewModel.characters.first(where: { $0.id == id }) {
                withAnimation(.easeInOut(duration: 0.15)) {
                    viewModel.toggleExpandCharacter(character)
                }
                syncFocus(to: key)
            }
        } else if key.hasPrefix("section:") {
            let rest = String(key.dropFirst("section:".count))
            guard let separatorIndex = rest.firstIndex(of: ":") else { return }
            let characterID = String(rest[..<separatorIndex])
            let section = String(rest[rest.index(after: separatorIndex)...])
            guard let character = viewModel.characters.first(where: { $0.id == characterID }) else { return }
            viewModel.toggleSection(characterName: character.name, section: section)
        } else if key.hasPrefix("enableAll:") {
            let id = String(key.dropFirst("enableAll:".count))
            if let character = viewModel.characters.first(where: { $0.id == id }) {
                viewModel.enableAllSections(
                    characterName: character.name,
                    sections: viewModel.sectionsForCharacter(character)
                )
            }
        } else if key.hasPrefix("disableAll:") {
            let id = String(key.dropFirst("disableAll:".count))
            if let character = viewModel.characters.first(where: { $0.id == id }) {
                viewModel.disableAllSections(
                    characterName: character.name,
                    sections: viewModel.sectionsForCharacter(character)
                )
            }
        } else if key.hasPrefix("saveAndSelect:") {
            let id = String(key.dropFirst("saveAndSelect:".count))
            if let character = viewModel.characters.first(where: { $0.id == id }) {
                windowController.confirmAndShowOverlay(character: character)
                syncFocus(to: FocusKey.moveBack)
            }
        }
    }

    private func goBackToCharacterSelection() {
        viewModel.showCharacterSelection()
        syncFocus(to: focusItems.first)
    }

    private func cycleButtonDisplay(by delta: Int) {
        let modes = ButtonDisplayMode.allCases
        guard !modes.isEmpty else { return }
        let currentIndex = modes.firstIndex(of: viewModel.buttonDisplayMode) ?? 0
        let nextIndex = (currentIndex + delta + modes.count) % modes.count
        let mode = modes[nextIndex]
        AppSettings.set(ButtonDisplayMode.settingsKey, value: mode.rawValue)
        viewModel.refreshButtonKeyLabels()
    }

    private var characterSelectionPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    Text(loc.localized("movelist.selectCharacter"))
                        .font(.headline)
                        .foregroundColor(.white)
                        .padding(.top, 16)
                        .padding(.bottom, 8)

                    Divider()

                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(viewModel.characters) { character in
                                    characterRow(character)
                                }
                            }
                        }
                        .onChange(of: focusedKey) { _, key in
                            guard let key, key.hasPrefix("character:") else { return }
                            withAnimation(.easeInOut(duration: 0.15)) {
                                proxy.scrollTo(key, anchor: .center)
                            }
                        }
                    }
                }
                .frame(width: 280)

                Divider()

                if viewModel.enabledCharacterName != nil {
                    rightMovePanel
                } else {
                    notationLegendSidebar
                }
            }

            Divider()

            inputSequenceSection
                .padding(.horizontal, 8)
                .padding(.vertical, 2)

            HStack(spacing: 12) {
                Button(action: {
                    windowController.toggleMoveListOverlay()
                }) {
                    Text(loc.localized("movelist.cancel"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white.opacity(0.6))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.white.opacity(0.08))
                        )
                }
                .buttonStyle(.plain)
                .overlay {
                    if isFocused(FocusKey.cancel) {
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-2)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 580, height: min(CGFloat(viewModel.characters.count) * 36 + 160, 380))
        .background(AppColors.windowBackground(colorScheme, tinted: themeManager.tintedSurfacesEnabled))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.6), radius: 20, x: 0, y: 10)
        .padding(.bottom, windowController.toolbarBottomInset)
    }

    private var rightMovePanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            inlineHeaderSection

            ScrollView {
                moveListSection
            }
        }
    }

    private var inlineHeaderSection: some View {
        HStack(spacing: 6) {
            if let charName = viewModel.selectedCharacterName {
                Text(charName)
                    .font(.caption2)
                    .fontWeight(.medium)
                    .foregroundColor(AppColors.brandAccent)
                    .lineLimit(1)
            }

            Spacer()

            Picker("", selection: Binding(
                get: { viewModel.buttonDisplayMode },
                set: { newValue in
                    AppSettings.set(ButtonDisplayMode.settingsKey, value: newValue.rawValue)
                    viewModel.refreshButtonKeyLabels()
                }
            )) {
                Text(loc.localized("settings.moveList.buttonDisplay.symbol"))
                    .tag(ButtonDisplayMode.symbol)
                Text(loc.localized("settings.moveList.buttonDisplay.consoleButton"))
                    .tag(ButtonDisplayMode.consoleButton)
                Text(loc.localized("settings.moveList.buttonDisplay.inputKey"))
                    .tag(ButtonDisplayMode.inputKey)
            }
            .pickerStyle(.menu)
            .controlSize(.small)
            .tint(AppColors.brandAccent)
            .fixedSize()
            .overlay {
                if isFocused(FocusKey.buttonDisplay) {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-2)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    @ViewBuilder
    private func characterRow(_ character: FightDataCharacter) -> some View {
        let isExpanded = viewModel.expandedCharacterId == character.id
        let isEnabled = viewModel.enabledCharacterName == character.name

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(character.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(isEnabled ? AppColors.brandAccent : .white)

                Spacer()

                if isEnabled {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10))
                        .foregroundColor(AppColors.brandAccent)
                }

                let sections = viewModel.sectionsForCharacter(character)
                let enabledCount = sections.filter { viewModel.isSectionEnabled(characterName: character.name, section: $0) }.count
                if enabledCount < sections.count {
                    Text(verbatim: "\(enabledCount)/\(sections.count)")
                        .font(.system(size: 9))
                        .foregroundColor(.white.opacity(0.4))
                }

                Button(action: {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        viewModel.toggleExpandCharacter(character)
                    }
                }) {
                    Text(loc.localized("movelist.set"))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(AppColors.brandAccent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(AppColors.brandAccent.opacity(0.15))
                        )
                }
                .buttonStyle(.plain)
                .overlay {
                    if isFocused(FocusKey.set(character.id)) {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-2)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isEnabled ? AppColors.brandAccent.opacity(0.12) : .clear)
            )
            .contentShape(Rectangle())
            .onTapGesture {
                viewModel.toggleCharacter(character)
                syncFocus(to: FocusKey.character(character.id))
            }
            .overlay {
                if isFocused(FocusKey.character(character.id)) {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                }
            }

            if isExpanded {
                characterSectionsView(character)
            }

            Divider().opacity(0.3)
        }
    }

    @ViewBuilder
    private func characterSectionsView(_ character: FightDataCharacter) -> some View {
        let sections = viewModel.sectionsForCharacter(character)

        VStack(spacing: 0) {
            ForEach(sections, id: \.self) { section in
                let isEnabled = viewModel.isSectionEnabled(characterName: character.name, section: section)

                HStack(spacing: 8) {
                    Toggle(isOn: Binding(
                        get: { isEnabled },
                        set: { _ in
                            viewModel.toggleSection(characterName: character.name, section: section)
                        }
                    )) {
                        Text(viewModel.sectionLabel(section))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(isEnabled ? .white : .white.opacity(0.4))
                    }
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .tint(AppColors.brandAccent)
                    .overlay {
                        if isFocused(FocusKey.section(character.id, section)) {
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(AppColors.brandAccent, lineWidth: 2)
                                .padding(-2)
                        }
                    }

                    Spacer()
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 4)
            }

            HStack(spacing: 8) {
                Button(action: {
                    viewModel.enableAllSections(characterName: character.name, sections: sections)
                }) {
                    Text(loc.localized("movelist.enableAll"))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(AppColors.brandAccent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(AppColors.brandAccent.opacity(0.15))
                        )
                }
                .buttonStyle(.plain)
                .overlay {
                    if isFocused(FocusKey.enableAll(character.id)) {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-2)
                    }
                }

                Button(action: {
                    viewModel.disableAllSections(characterName: character.name, sections: sections)
                }) {
                    Text(loc.localized("movelist.disableAll"))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.white.opacity(0.5))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.white.opacity(0.06))
                        )
                }
                .buttonStyle(.plain)
                .overlay {
                    if isFocused(FocusKey.disableAll(character.id)) {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-2)
                    }
                }

                Spacer()

                Button(action: {
                    windowController.confirmAndShowOverlay(character: character)
                }) {
Text(loc.localized("movelist.saveAndSelect"))
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(AppColors.textOnAccent(colorScheme))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(AppColors.brandAccent)
                    )
                }
                .buttonStyle(.plain)
                .overlay {
                    if isFocused(FocusKey.saveAndSelect(character.id)) {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-2)
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 4)
        }
        .padding(.bottom, 4)
    }

    private var notationLegendSidebar: some View {
        let abbr = viewModel.moveListService.controlAbbreviations
        let labels = viewModel.moveListService.controlLabels
        let cats = viewModel.moveListService.categoryLabels
        let buttonEntries = abbr.sorted(by: { $0.key > $1.key }).filter { key, _ in
            key != "_S" && key != "^S" && labels[key] != nil
        }
        let catEntries = cats.sorted(by: { $0.key < $1.key })

        return ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text(loc.localized("movelist.notationLegend"))
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.white.opacity(0.6))
                    .padding(.top, 13)

                if !buttonEntries.isEmpty {
                    Text(loc.localized("movelist.buttons"))
                        .font(.system(size: 7, weight: .bold))
                        .foregroundColor(.white.opacity(0.4))

                    ForEach(buttonEntries, id: \.key) { key, a in
                        HStack(spacing: 3) {
                MoveNotationTokenView(
                    token: {
                        let btnType = MoveNotationRenderer.resolveButtonType(key, gameData: viewModel.moveListService.currentGameData)
                        if let kl = viewModel.buttonKeyLabels[key] {
                            return .buttonKeyLabel(btnType, keyLabel: kl)
                        }
                        return .button(btnType)
                    }(),
                    isHighlighted: true,
                    compact: true
                )
                            Text(labels[key] ?? "")
                                .font(.system(size: 7))
                                .foregroundColor(.white.opacity(0.5))
                                .lineLimit(1)
                        }
                    }
                }

                Divider().opacity(0.3)

                VStack(alignment: .leading, spacing: 3) {
                    Text(loc.localized("movelist.symbols"))
                        .font(.system(size: 7, weight: .bold))
                        .foregroundColor(.white.opacity(0.4))

                    HStack(spacing: 3) {
                        MoveNotationTokenView(token: .air, isHighlighted: true, compact: true)
                        Text(verbatim: "= " + loc.localized("movelist.legend.air")).font(.system(size: 7)).foregroundColor(.white.opacity(0.4))
                    }
                    HStack(spacing: 3) {
                        MoveNotationTokenView(token: .charge(.down), isHighlighted: true, compact: true)
                        Text(verbatim: "= " + loc.localized("movelist.legend.holdCharge")).font(.system(size: 7)).foregroundColor(.white.opacity(0.4))
                    }
                    HStack(spacing: 3) {
                        MoveNotationTokenView(token: .wait, isHighlighted: true, compact: true)
                        Text(verbatim: "= " + loc.localized("movelist.legend.waitNeutral")).font(.system(size: 7)).foregroundColor(.white.opacity(0.4))
                    }
                    HStack(spacing: 3) {
                        MoveNotationTokenView(token: .rapidPress, isHighlighted: true, compact: true)
                        Text(verbatim: "= " + loc.localized("movelist.legend.rapidPress")).font(.system(size: 7)).foregroundColor(.white.opacity(0.4))
                    }
                    HStack(spacing: 3) {
                        MoveNotationTokenView(token: .motion(.quarterCircle(from: .down)), isHighlighted: true, compact: true)
                        Text(verbatim: "= " + loc.localized("movelist.legend.quarterCircle")).font(.system(size: 7)).foregroundColor(.white.opacity(0.4))
                    }
                HStack(spacing: 3) {
                    MoveNotationTokenView(token: .motion(.halfCircle(from: .left)), isHighlighted: true, compact: true)
                    Text(verbatim: "= " + loc.localized("movelist.legend.halfCircle")).font(.system(size: 7)).foregroundColor(.white.opacity(0.4))
                }
                HStack(spacing: 3) {
                    MoveNotationTokenView(token: .motion360, isHighlighted: true, compact: true)
                    Text(verbatim: "= " + loc.localized("movelist.legend.rotation360")).font(.system(size: 7)).foregroundColor(.white.opacity(0.4))
                }
                HStack(spacing: 3) {
                    MoveNotationTokenView(token: .standClose, isHighlighted: true, compact: true)
                    Text(verbatim: "= " + loc.localized("movelist.legend.closeRange")).font(.system(size: 7)).foregroundColor(.white.opacity(0.4))
                }
                }

                if !catEntries.isEmpty {
                    Divider().opacity(0.3)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(loc.localized("movelist.categories"))
                            .font(.system(size: 7, weight: .bold))
                            .foregroundColor(.white.opacity(0.4))

                        ForEach(catEntries, id: \.key) { key, label in
                            HStack {
                                Text(key.replacingOccurrences(of: "_", with: ""))
                                    .font(.system(size: 7, weight: .bold, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.3))
                                    .frame(width: 14, alignment: .leading)
                                Text(label)
                                    .font(.system(size: 7))
                                    .foregroundColor(.white.opacity(0.5))
                                    .lineLimit(1)
                            }
                        }
                    }
                }

                Spacer()
            }
            .padding(.horizontal, 11)
        }
    }

    private var moveListPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerSection

            facingNotice

            ScrollViewReader { proxy in
                ScrollView {
                    moveListSection
                }
                .onChange(of: focusedKey) { _, key in
                    guard let key, key.hasPrefix("move:") else { return }
                    withAnimation(.easeInOut(duration: 0.15)) {
                        proxy.scrollTo(key, anchor: .center)
                    }
                }
            }

            inputSequenceSection
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
        }
        .frame(maxHeight: 320)
        .background(.clear)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.6), radius: 20, x: 0, y: 10)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .offset(panelOffset)
        .onReceive(NotificationCenter.default.publisher(for: .resetMoveListOverlayPosition)) { _ in
            let zero = CGSize.zero
            panelOffset = zero
            panelBaseOffset = zero
            AppSettings.setDouble("moveListPanelOffsetX", value: 0)
            AppSettings.setDouble("moveListPanelOffsetY", value: 0)
        }
        .gesture(
            DragGesture()
                .onChanged { value in
                    panelOffset = CGSize(
                        width: panelBaseOffset.width + value.translation.width,
                        height: panelBaseOffset.height + value.translation.height
                    )
                }
                .onEnded { value in
                    let newOffset = CGSize(
                        width: panelBaseOffset.width + value.translation.width,
                        height: panelBaseOffset.height + value.translation.height
                    )
                    panelOffset = newOffset
                    panelBaseOffset = newOffset
                    AppSettings.setDouble("moveListPanelOffsetX", value: Double(newOffset.width))
                    AppSettings.setDouble("moveListPanelOffsetY", value: Double(newOffset.height))
                }
        )
        .animation(.easeInOut(duration: 0.2), value: viewModel.isOverlayVisible)
    }

    private var headerSection: some View {
        HStack(spacing: 6) {
            Button(action: {
                viewModel.showCharacterSelection()
            }) {
                Image(systemName: "arrow.left")
                    .font(.system(size: 10))
                    .foregroundColor(AppColors.brandAccent)
            }
            .buttonStyle(.plain)
            .help(loc.localized("movelist.backToCharacters"))
            .overlay {
                if isFocused(FocusKey.moveBack) {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-2)
                }
            }

            Button(action: {
                windowController.toggleMoveListOverlay()
            }) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.5))
            }
            .buttonStyle(.plain)
            .overlay {
                if isFocused(FocusKey.moveClose) {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-2)
                }
            }

            if let charName = viewModel.selectedCharacterName, viewModel.characters.first(where: { $0.name == charName }) != nil {
                Text(charName)
                    .font(.caption2)
                    .fontWeight(.medium)
                    .foregroundColor(AppColors.brandAccent)
                    .lineLimit(1)
                    .padding(3)
                    .overlay {
                        if isFocused(FocusKey.selectedCharacter) {
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(AppColors.brandAccent, lineWidth: 2)
                        }
                    }
                    .onTapGesture {
                        windowController.deselectCurrentCharacter()
                    }
            }

            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    @ViewBuilder
    private var facingNotice: some View {
        switch viewModel.facingSupport {
        case .available:
            facingNoticeRow(
                icon: "arrow.left.arrow.right",
                text: loc.localized("movelist.facing.available"),
                tint: AppColors.brandAccent
            )
        case .needsFBNeo(let installed):
            facingNoticeRow(
                icon: "exclamationmark.triangle.fill",
                text: loc.localized(installed
                    ? "movelist.facing.switchToFBNeo"
                    : "movelist.facing.needsFBNeo"),
                tint: .yellow
            )
        case .needsCore(let core):
            facingNoticeRow(
                icon: "exclamationmark.triangle.fill",
                text: loc.localized("movelist.facing.needsCore").replacingOccurrences(of: "%@", with: core),
                tint: .yellow
            )
        case .unavailable:
            facingNoticeRow(
                icon: "info.circle",
                text: loc.localized("movelist.facing.unavailable"),
                tint: .white.opacity(0.5)
            )
        }
    }

    private func facingNoticeRow(icon: String, text: String, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 9))
                .foregroundColor(tint)
            Text(verbatim: text)
                .font(.system(size: 9))
                .foregroundColor(.white.opacity(0.78))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 260, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(tint.opacity(0.10))
    }

    private var moveListSection: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(viewModel.filteredMoves.enumerated()), id: \.offset) { index, move in
                MoveEntryRow(
                    move: move,
                    isMatched: viewModel.matchedMoveName == move.name,
                    showMoveNames: viewModel.showMoveNames,
                    isFocused: isFocused(FocusKey.move(index))
                )
                .id(FocusKey.move(index))
            }

            if viewModel.filteredMoves.isEmpty {
                Spacer()
            }
        }
        .padding(.vertical, 3)
    }

private var inputSequenceSection: some View {
        let hasContent = viewModel.hasActiveInput
        return HStack(spacing: NotationMetrics.tokenSpacing * Self.inputStripScale) {
            if hasContent {
                ForEach(Array(viewModel.inputSteps.enumerated()), id: \.offset) { _, step in
                    switch step {
                    case .direction(let dir, let isCharge):
                        if isCharge {
                            MoveNotationTokenView(token: .charge(dir), isHighlighted: true, compact: true, scale: Self.inputStripScale)
                        } else {
                            MoveNotationTokenView(token: .direction(dir), isHighlighted: true, compact: true, scale: Self.inputStripScale)
                        }
                    case .motion(let motionType):
                        MoveNotationTokenView(token: .motion(motionType), isHighlighted: true, compact: true, scale: Self.inputStripScale)
                    case .buttons(let btns):
                        let btnTokens = buildInputButtonTokens(btns)
                        ForEach(Array(btnTokens.enumerated()), id: \.offset) { _, token in
                            MoveNotationTokenView(token: token, isHighlighted: true, compact: true, scale: Self.inputStripScale)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(minHeight: 28 * Self.inputStripScale)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(hasContent ? Color.black.opacity(0.6) : .clear)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(hasContent ? AppColors.brandAccent.opacity(0.4) : .clear, lineWidth: 1)
            )
        )
    }

    private func buildInputButtonTokens(_ buttons: Set<String>) -> [NotationToken] {
        var tokens: [NotationToken] = []
        let sorted = buttons.sorted()
        let keyLabels = viewModel.buttonKeyLabels
        for (i, key) in sorted.enumerated() {
            if i > 0 { tokens.append(.separator) }
            let btnType = MoveNotationRenderer.resolveButtonType(key, gameData: viewModel.moveListService.currentGameData)
            if let kl = keyLabels[key] {
                tokens.append(.buttonKeyLabel(btnType, keyLabel: kl))
            } else {
                tokens.append(.button(btnType))
            }
        }
        return tokens
    }
}

struct MoveEntryRow: View {
    let move: ResolvedMove
    let isMatched: Bool
    let showMoveNames: Bool
    var isFocused: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            MoveNotationTokenRow(
                tokens: move.tokens,
                matchedStepCount: move.matchedStepCount,
                compact: false
            )

        VStack(alignment: .leading, spacing: 1) {
            if showMoveNames {
                if !move.name.isEmpty {
                    Text(move.name)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(isMatched ? AppColors.brandAccent : .white)
                }
                HStack(spacing: 2) {
                    if move.isAir {
                        Text(verbatim: "AIR")
                        .font(.system(size: 6, weight: .bold))
                        .foregroundColor(.white.opacity(0.4))
                    }
                    if move.isCharge {
                        Text(verbatim: "CHARGE")
                        .font(.system(size: 6, weight: .bold))
                        .foregroundColor(.yellow.opacity(0.6))
                    }
                    if let cond = move.condition {
                        Text(cond)
                            .font(.system(size: 6))
                            .foregroundColor(.white.opacity(0.45))
                    }
                    Text(move.categoryLabel)
                        .font(.system(size: 6))
                        .foregroundColor(.white.opacity(0.35))
                }
            }
            }
            .padding(.leading, 6)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(.clear)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(
                            isFocused ? AppColors.brandAccent : (isMatched ? AppColors.brandAccent.opacity(0.6) : .clear),
                            lineWidth: isFocused ? 2 : 1
                        )
                )
        )
        .overlay(alignment: .leading) {
            if isMatched {
                RoundedRectangle(cornerRadius: 2)
                    .fill(AppColors.brandAccent)
                    .frame(width: 3, height: 16)
                    .offset(x: -1)
            }
        }
    }
}
