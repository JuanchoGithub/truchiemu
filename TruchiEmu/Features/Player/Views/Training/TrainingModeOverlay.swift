import SwiftUI

struct TrainingModeOverlay: View {
    @ObservedObject var viewModel: TrainingModeOverlayViewModel
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    @Environment(\.colorScheme) private var colorScheme

    @StateObject private var navContext = GamepadCustomNavContext()
    @State private var focusedKey: String?

    private enum FocusKey {
        static let p2Join = "p2Join"
        static let toggleTraining = "toggleTraining"
        static let close = "close"
        static let controlMode = "controlMode"
        static let stance = "stance"
        static let guardMode = "guard"
        static let facing = "facing"
        static let genesisThreeButton = "genesisThreeButton"
        static let wakeUpTech = "wakeUpTech"
        static let reversalSelect = "reversalSelect"
        static let reversalClear = "reversalClear"
        static let sequenceTrigger = "sequenceTrigger"
        static let frameProfile = "frameProfile"
        static let autoInvert = "autoInvert"
        static let addMove = "addMove"
        static let addDelay = "addDelay"
        static let addTape = "addTape"
        static let activeTapeSlot = "activeTapeSlot"
        static let record = "record"
        static let resetPosition = "resetPosition"
        static let resetNow = "resetNow"
        static let savePoint = "savePoint"
        static let overlayReset = "overlayReset"
        static let healthRegen = "healthRegen"
        static let superMeter = "superMeter"
        static let showMoveNames = "showMoveNames"
        static let buttonDisplayMode = "buttonDisplayMode"

        static func tab(_ tab: TrainingModeOverlayViewModel.TrainingTab) -> String { "tab:\(tab.rawValue)" }
        static func card(_ index: Int) -> String { "card:\(index)" }
        static func tapeSlot(_ slot: Int) -> String { "tapeSlot:\(slot)" }
        static func movesCharacter(_ id: String) -> String { "movesCharacter:\(id)" }
        static func movesSet(_ id: String) -> String { "movesSet:\(id)" }
        static func movesSection(_ characterID: String, _ section: String) -> String {
            "movesSection:\(characterID):\(section)"
        }
        static func movesEnableAll(_ id: String) -> String { "movesEnableAll:\(id)" }
        static func movesDisableAll(_ id: String) -> String { "movesDisableAll:\(id)" }
        static func movesSaveAndSelect(_ id: String) -> String { "movesSaveAndSelect:\(id)" }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture {
                    viewModel.closeOverlay()
                }

            VStack(spacing: 0) {
                headerBar
                if viewModel.isP2Joining {
                    p2JoinStatusBar
                }
                tabContent
            }
            .frame(maxWidth: 480, maxHeight: 520)
            .background(AppColors.cardBackground(colorScheme))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.6), radius: 20, x: 0, y: 10)
            .padding(.bottom, viewModel.toolbarBottomMargin)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(viewModel.isMenuVisible)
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
        if viewModel.isTrainingEnabled && !viewModel.isP2Joining {
            items.append(FocusKey.p2Join)
        }
        items.append(FocusKey.toggleTraining)
        items.append(FocusKey.close)
        items += TrainingModeOverlayViewModel.TrainingTab.allCases.map { FocusKey.tab($0) }

        switch viewModel.selectedTab {
        case .dummy:
            if viewModel.isTrainingEnabled {
                items.append(FocusKey.controlMode)
                items.append(FocusKey.stance)
                items.append(FocusKey.guardMode)
                items.append(FocusKey.facing)
                if viewModel.isGenesisSystem { items.append(FocusKey.genesisThreeButton) }
                items.append(FocusKey.wakeUpTech)
                items.append(FocusKey.reversalSelect)
                if viewModel.reversalMoveId != nil { items.append(FocusKey.reversalClear) }
            }
        case .sequence:
            items.append(FocusKey.sequenceTrigger)
            items.append(FocusKey.frameProfile)
            items.append(FocusKey.autoInvert)
            items.append(FocusKey.addMove)
            items.append(FocusKey.addDelay)
            items.append(FocusKey.addTape)
            items += (0..<viewModel.config.sequenceCards.count).map { FocusKey.card($0) }
        case .recording:
            items.append(FocusKey.activeTapeSlot)
            for slot in 0..<TapeDeck.maxSlots where viewModel.manager.tapeDeck.slots[slot] != nil {
                items.append(FocusKey.tapeSlot(slot))
            }
            items.append(FocusKey.record)
        case .settings:
            items.append(FocusKey.resetPosition)
            items.append(FocusKey.resetNow)
            if viewModel.resetPosition == .custom
                || viewModel.resetPosition == .leftCorner
                || viewModel.resetPosition == .rightCorner {
                items.append(FocusKey.savePoint)
            }
            items.append(FocusKey.overlayReset)
            items.append(FocusKey.healthRegen)
            items.append(FocusKey.superMeter)
            items.append(FocusKey.showMoveNames)
            items.append(FocusKey.buttonDisplayMode)
        case .display:
            break
        case .moves:
            if let game = viewModel.manager.currentGameData {
                for character in game.characters {
                    items.append(FocusKey.movesCharacter(character.id))
                    items.append(FocusKey.movesSet(character.id))
                    if viewModel.expandedCharacterId == character.id {
                        for section in viewModel.sectionsForCharacter(character) {
                            items.append(FocusKey.movesSection(character.id, section))
                        }
                        items.append(FocusKey.movesEnableAll(character.id))
                        items.append(FocusKey.movesDisableAll(character.id))
                        items.append(FocusKey.movesSaveAndSelect(character.id))
                    }
                }
            }
        }

        return items
    }

    private func configureNavContext() {
        navContext.onAction = { action, index in
            handleNavAction(action, index: index)
        }
        navContext.onDismiss = {
            viewModel.closeOverlay()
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
        case .navigateLeft, .navigateRight:
            handleHorizontal(action == .navigateRight ? 1 : -1, key: key)
            return true
        case .select:
            activate(key)
            return true
        case .cancel:
            viewModel.closeOverlay()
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

    private func handleHorizontal(_ delta: Int, key: String) {
        if key.hasPrefix("tab:") {
            let tabs = TrainingModeOverlayViewModel.TrainingTab.allCases
            guard let current = tabs.firstIndex(where: { FocusKey.tab($0) == key }) else { return }
            let next = (current + delta + tabs.count) % tabs.count
            viewModel.selectedTab = tabs[next]
            syncFocus(to: FocusKey.tab(tabs[next]))
        } else if key == FocusKey.p2Join {
            viewModel.triggerP2Join()
        } else if key == FocusKey.controlMode {
            cycle(viewModel.controlMode, by: delta) { viewModel.controlMode = $0 }
        } else if key == FocusKey.stance {
            cycle(viewModel.stance, by: delta) { viewModel.stance = $0 }
        } else if key == FocusKey.guardMode {
            cycle(viewModel.guardMode, by: delta) { viewModel.guardMode = $0 }
        } else if key == FocusKey.facing {
            viewModel.p2FacesRight = delta > 0
        } else if key == FocusKey.genesisThreeButton {
            viewModel.genesisThreeButtonMode = delta > 0
        } else if key == FocusKey.wakeUpTech {
            cycle(viewModel.wakeUpTech, by: delta) { viewModel.wakeUpTech = $0 }
        } else if key == FocusKey.sequenceTrigger {
            cycle(viewModel.sequenceTrigger, by: delta) { viewModel.sequenceTrigger = $0 }
        } else if key == FocusKey.frameProfile {
            cycle(viewModel.frameProfile, by: delta) { viewModel.frameProfile = $0 }
        } else if key == FocusKey.activeTapeSlot {
            let next = min(max(viewModel.activeTapeSlot + delta, 0), TapeDeck.maxSlots - 1)
            viewModel.activeTapeSlot = next
        } else if key == FocusKey.resetPosition {
            cycle(viewModel.resetPosition, by: delta) { viewModel.resetPosition = $0 }
        } else if key == FocusKey.healthRegen {
            cycle(viewModel.healthRegen, by: delta) { viewModel.healthRegen = $0 }
        } else if key == FocusKey.superMeter {
            cycle(viewModel.superMeter, by: delta) { viewModel.superMeter = $0 }
        } else if key == FocusKey.buttonDisplayMode {
            cycle(ButtonDisplayMode.current, by: delta) { mode in
                AppSettings.set(ButtonDisplayMode.settingsKey, value: mode.rawValue)
                viewModel.onMoveListSettingsChanged?()
            }
        }
    }

    private func cycle<T: CaseIterable & Equatable>(_ current: T, by delta: Int, set: (T) -> Void) {
        let cases = Array(T.allCases)
        guard !cases.isEmpty, let currentIndex = cases.firstIndex(of: current) else { return }
        let nextIndex = (currentIndex + delta + cases.count) % cases.count
        set(cases[nextIndex])
    }

    private func activate(_ key: String) {
        switch key {
        case FocusKey.p2Join:
            viewModel.triggerP2Join()
        case FocusKey.toggleTraining:
            viewModel.toggleTraining()
        case FocusKey.close:
            viewModel.closeOverlay()
        case FocusKey.controlMode:
            cycle(viewModel.controlMode, by: 1) { viewModel.controlMode = $0 }
        case FocusKey.stance:
            cycle(viewModel.stance, by: 1) { viewModel.stance = $0 }
        case FocusKey.guardMode:
            cycle(viewModel.guardMode, by: 1) { viewModel.guardMode = $0 }
        case FocusKey.facing:
            viewModel.p2FacesRight.toggle()
        case FocusKey.genesisThreeButton:
            viewModel.genesisThreeButtonMode.toggle()
        case FocusKey.wakeUpTech:
            cycle(viewModel.wakeUpTech, by: 1) { viewModel.wakeUpTech = $0 }
        case FocusKey.reversalSelect:
            viewModel.showsReversalPicker = true
        case FocusKey.reversalClear:
            viewModel.clearReversalMove()
        case FocusKey.sequenceTrigger:
            cycle(viewModel.sequenceTrigger, by: 1) { viewModel.sequenceTrigger = $0 }
        case FocusKey.frameProfile:
            cycle(viewModel.frameProfile, by: 1) { viewModel.frameProfile = $0 }
        case FocusKey.autoInvert:
            viewModel.autoInvert.toggle()
        case FocusKey.addMove:
            viewModel.showsMovePicker = true
        case FocusKey.addDelay:
            viewModel.addSequenceCard(.delay(frames: 10))
        case FocusKey.addTape:
            viewModel.addSequenceCard(.tape(slot: viewModel.activeTapeSlot))
        case FocusKey.activeTapeSlot:
            let next = (viewModel.activeTapeSlot + 1 + TapeDeck.maxSlots) % TapeDeck.maxSlots
            viewModel.activeTapeSlot = next
        case FocusKey.record:
            viewModel.toggleRecording()
        case FocusKey.resetPosition:
            cycle(viewModel.resetPosition, by: 1) { viewModel.resetPosition = $0 }
        case FocusKey.resetNow:
            viewModel.performReset()
        case FocusKey.savePoint:
            if viewModel.resetPosition == .custom {
                viewModel.saveResetPoint()
            } else {
                viewModel.saveCornerResetPoint()
            }
        case FocusKey.overlayReset:
            viewModel.onResetOverlayPosition?()
        case FocusKey.healthRegen:
            cycle(viewModel.healthRegen, by: 1) { viewModel.healthRegen = $0 }
        case FocusKey.superMeter:
            cycle(viewModel.superMeter, by: 1) { viewModel.superMeter = $0 }
        case FocusKey.showMoveNames:
            let newValue = !AppSettings.getBool("moveListShowMoveNames", defaultValue: false)
            AppSettings.setBool("moveListShowMoveNames", value: newValue)
            viewModel.onMoveListSettingsChanged?()
        case FocusKey.buttonDisplayMode:
            cycle(ButtonDisplayMode.current, by: 1) { mode in
                AppSettings.set(ButtonDisplayMode.settingsKey, value: mode.rawValue)
                viewModel.onMoveListSettingsChanged?()
            }
        default:
            activateTabSpecific(key)
        }
    }

    private func activateTabSpecific(_ key: String) {
        if key.hasPrefix("card:") {
            let index = Int(key.dropFirst("card:".count)) ?? -1
            if index >= 0 {
                viewModel.removeSequenceCard(at: index)
            }
        } else if key.hasPrefix("tapeSlot:") {
            let slot = Int(key.dropFirst("tapeSlot:".count)) ?? -1
            if slot >= 0 {
                viewModel.clearTapeSlot(slot)
            }
        } else if key.hasPrefix("movesCharacter:") {
            let id = String(key.dropFirst("movesCharacter:".count))
            if let character = viewModel.manager.currentGameData?.characters.first(where: { $0.id == id }) {
                viewModel.selectCharacterAndShowMoves(character)
            }
        } else if key.hasPrefix("movesSet:") {
            let id = String(key.dropFirst("movesSet:".count))
            if let character = viewModel.manager.currentGameData?.characters.first(where: { $0.id == id }) {
                withAnimation(.easeInOut(duration: 0.15)) {
                    viewModel.toggleExpandCharacter(character)
                }
                syncFocus(to: key)
            }
        } else if key.hasPrefix("movesSection:") {
            let rest = String(key.dropFirst("movesSection:".count))
            guard let separatorIndex = rest.firstIndex(of: ":") else { return }
            let characterID = String(rest[..<separatorIndex])
            let section = String(rest[rest.index(after: separatorIndex)...])
            guard let character = viewModel.manager.currentGameData?.characters.first(where: { $0.id == characterID }) else { return }
            viewModel.toggleSection(characterName: character.name, section: section)
        } else if key.hasPrefix("movesEnableAll:") {
            let id = String(key.dropFirst("movesEnableAll:".count))
            if let character = viewModel.manager.currentGameData?.characters.first(where: { $0.id == id }) {
                viewModel.enableAllSections(characterName: character.name, sections: viewModel.sectionsForCharacter(character))
            }
        } else if key.hasPrefix("movesDisableAll:") {
            let id = String(key.dropFirst("movesDisableAll:".count))
            if let character = viewModel.manager.currentGameData?.characters.first(where: { $0.id == id }) {
                viewModel.disableAllSections(characterName: character.name, sections: viewModel.sectionsForCharacter(character))
            }
        } else if key.hasPrefix("movesSaveAndSelect:") {
            let id = String(key.dropFirst("movesSaveAndSelect:".count))
            if let character = viewModel.manager.currentGameData?.characters.first(where: { $0.id == id }) {
                viewModel.selectCharacterAndShowMoves(character)
            }
        }
    }

    private var headerBar: some View {
        VStack(spacing: 0) {
        HStack(spacing: 8) {
            Text(loc.localized("toolbar.fightTraining"))
                .font(.headline)
                .foregroundColor(.white)

            Spacer()

            if viewModel.isTrainingEnabled {
                Button {
                    viewModel.triggerP2Join()
                } label: {
                    if viewModel.isP2Joining {
                        HStack(spacing: 4) {
                            ProgressView()
                                .scaleEffect(0.6)
                            Text(loc.localized("training.p2Join.joining"))
                                .font(.caption)
                                .fontWeight(.semibold)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.gray.opacity(0.5))
                        .cornerRadius(6)
                        .foregroundColor(.white.opacity(0.7))
                    } else {
                        Label(loc.localized("training.p2Join"), systemImage: "person.2.fill")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
.background(AppColors.brandAccent.opacity(0.8))
                        .cornerRadius(6)
                        .foregroundColor(AppColors.textOnAccent(colorScheme))
                    }
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isP2Joining)
                .overlay {
                    if isFocused(FocusKey.p2Join) {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-2)
                    }
                }
            }

            Button {
                    viewModel.toggleTraining()
                } label: {
                    Text(viewModel.isTrainingEnabled ? loc.localized("training.disable") : loc.localized("training.enable"))
                        .font(.caption)
                        .fontWeight(.semibold)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
.background(viewModel.isTrainingEnabled ? Color.red.opacity(0.8) : AppColors.brandAccent.opacity(0.8))
                    .cornerRadius(6)
                    .foregroundColor(viewModel.isTrainingEnabled ? .white : AppColors.textOnAccent(colorScheme))
                }
                .buttonStyle(.plain)
                .overlay {
                    if isFocused(FocusKey.toggleTraining) {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-2)
                    }
                }

            Button {
                viewModel.closeOverlay()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
            }
            .buttonStyle(.plain)
            .padding(.leading, 8)
            .overlay {
                if isFocused(FocusKey.close) {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-2)
                }
            }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(AppColors.toolbarBackground(colorScheme, tinted: themeManager.tintedSurfacesEnabled))

            Divider()

            tabPicker

            Divider()
        }
    }

    private var p2JoinStatusBar: some View {
        HStack(spacing: 6) {
            ProgressView()
                .scaleEffect(0.7)
            if let statusText = viewModel.p2JoinStatusText {
                Text(statusText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(AppColors.brandAccent)
            } else {
                Text(loc.localized("training.p2Join.joining"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(AppColors.brandAccent)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(AppColors.brandAccent.opacity(0.08))
    }

    private var tabPicker: some View {
        HStack(spacing: 0) {
            ForEach(TrainingModeOverlayViewModel.TrainingTab.allCases, id: \.rawValue) { tab in
                Button {
                    viewModel.selectedTab = tab
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: tabIcon(tab))
                            .font(.system(size: 12))
                        Text(tabLabel(tab))
                            .font(.system(size: 10))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(viewModel.selectedTab == tab ? AppColors.brandAccent.opacity(0.15) : Color.clear)
                    .foregroundColor(viewModel.selectedTab == tab ? AppColors.brandAccent : AppColors.textSecondaryNeutral(colorScheme))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .id(FocusKey.tab(tab))
                .overlay {
                    if isFocused(FocusKey.tab(tab)) {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-2)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
    }

    private var tabContent: some View {
        ScrollViewReader { proxy in
            ScrollView {
                switch viewModel.selectedTab {
                case .dummy: TrainingDummyTab(viewModel: viewModel, focusedKey: focusedKey)
                case .sequence: TrainingSequenceTab(viewModel: viewModel, focusedKey: focusedKey)
                case .recording: TrainingRecordingTab(viewModel: viewModel, focusedKey: focusedKey)
                case .settings: TrainingSettingsTab(viewModel: viewModel, focusedKey: focusedKey)
                case .display: TrainingDisplayTab(viewModel: viewModel)
                case .moves: TrainingMovesTab(viewModel: viewModel, focusedKey: focusedKey)
                }
            }
            .padding(16)
            .onChange(of: focusedKey) { _, key in
                guard let key else { return }
                withAnimation(.easeInOut(duration: 0.15)) {
                    proxy.scrollTo(key, anchor: .center)
                }
            }
        }
    }

    private func tabIcon(_ tab: TrainingModeOverlayViewModel.TrainingTab) -> String {
        switch tab {
        case .dummy: return "figure.stand"
        case .sequence: return "list.number"
        case .recording: return "record.circle"
        case .settings: return "gearshape"
        case .display: return "tv"
        case .moves: return "list.bullet.rectangle"
        }
    }

    private func tabLabel(_ tab: TrainingModeOverlayViewModel.TrainingTab) -> String {
        switch tab {
        case .dummy: return loc.localized("training.tab.dummy")
        case .sequence: return loc.localized("training.tab.sequence")
        case .recording: return loc.localized("training.tab.recording")
        case .settings: return loc.localized("training.tab.settings")
        case .display: return loc.localized("training.tab.display")
        case .moves: return loc.localized("training.tab.moves")
        }
    }
}

struct TrainingDummyTab: View {
    @ObservedObject var viewModel: TrainingModeOverlayViewModel
    var focusedKey: String? = nil
    @ObservedObject private var loc = LocalizationManager.shared
    @Environment(\.colorScheme) private var colorScheme


    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            controlModeSection
            stanceSection
            guardSection
            if let blockLabel = viewModel.blockButtonLabel {
                blockButtonInfoSection(blockLabel)
            }
            if viewModel.isGenesisSystem {
                genesisThreeButtonSection
            }
            facingSection
            wakeUpTechSection
            reversalActionSection
        }
    }

    private var controlModeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc.localized("training.controlMode"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textPrimary(colorScheme))

            Picker(selection: $viewModel.controlMode) {
                ForEach(TrainingControlMode.allCases, id: \.self) { mode in
                    Text(controlModeLabel(mode)).tag(mode)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            .disabled(!viewModel.isTrainingEnabled)
            .id("controlMode")
            .overlay {
                if focusedKey == "controlMode" {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-2)
                }
            }
        }
    }

    private var stanceSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc.localized("training.stance"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textPrimary(colorScheme))

            Picker(selection: $viewModel.stance) {
                ForEach(TrainingStance.allCases, id: \.self) { s in
                    Text(stanceLabel(s)).tag(s)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            .disabled(!viewModel.isTrainingEnabled)
            .id("stance")
            .overlay {
                if focusedKey == "stance" {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-2)
                }
            }
        }
    }

    private var guardSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc.localized("training.guard"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textPrimary(colorScheme))

            Picker(selection: $viewModel.guardMode) {
                ForEach(TrainingGuard.allCases, id: \.self) { g in
                    Text(guardLabel(g)).tag(g)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            .disabled(!viewModel.isTrainingEnabled)
            .id("guard")
            .overlay {
                if focusedKey == "guard" {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-2)
                }
            }
        }
    }

    private func blockButtonInfoSection(_ label: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 11))
                .foregroundColor(AppColors.brandAccent)
            Text(loc.localized("training.guard.blockButton"))
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(AppColors.brandAccent)
            Spacer()
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .background(AppColors.brandAccent.opacity(0.06))
        .cornerRadius(6)
    }

    private var facingSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc.localized("training.facing"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textPrimary(colorScheme))

            Picker(selection: $viewModel.p2FacesRight) {
                Text(loc.localized("training.facing.left")).tag(false)
                Text(loc.localized("training.facing.right")).tag(true)
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            .disabled(!viewModel.isTrainingEnabled)
            .id("facing")
            .overlay {
                if focusedKey == "facing" {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-2)
                }
            }
        }
    }

    private var genesisThreeButtonSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc.localized("training.genesis.controller"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textPrimary(colorScheme))

            Picker(selection: $viewModel.genesisThreeButtonMode) {
                Text(loc.localized("training.genesis.6button")).tag(false)
                Text(loc.localized("training.genesis.3button")).tag(true)
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            .disabled(!viewModel.isTrainingEnabled)
            .id("genesisThreeButton")
            .overlay {
                if focusedKey == "genesisThreeButton" {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-2)
                }
            }
        }
    }

    private var wakeUpTechSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc.localized("training.wakeUpTech"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textPrimary(colorScheme))

            Picker(selection: $viewModel.wakeUpTech) {
                ForEach(TrainingWakeUpTech.allCases, id: \.self) { tech in
                    Text(wakeUpTechLabel(tech)).tag(tech)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            .disabled(!viewModel.isTrainingEnabled)
            .id("wakeUpTech")
            .overlay {
                if focusedKey == "wakeUpTech" {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-2)
                }
            }
        }
    }

    private var reversalActionSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc.localized("training.reversalAction"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textPrimary(colorScheme))

            if viewModel.reversalMoveId != nil {
                HStack {
                    Text(viewModel.reversalMoveName ?? loc.localized("training.reversalAction.selected"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(AppColors.brandAccent)
                        .lineLimit(1)

                    Spacer()

                    Button {
                        viewModel.showsReversalPicker = true
                    } label: {
                        Image(systemName: "arrow.2.squarepath")
                            .font(.system(size: 10))
                            .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
                    }
                    .buttonStyle(.plain)
                    .id("reversalSelect")
                    .overlay {
                        if focusedKey == "reversalSelect" {
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(AppColors.brandAccent, lineWidth: 2)
                                .padding(-2)
                        }
                    }

                    Button {
                        viewModel.clearReversalMove()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.red.opacity(0.7))
                    }
                    .buttonStyle(.plain)
                    .id("reversalClear")
                    .overlay {
                        if focusedKey == "reversalClear" {
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(AppColors.brandAccent, lineWidth: 2)
                                .padding(-2)
                        }
                    }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 8)
                .background(AppColors.cardBackground(colorScheme).opacity(0.5))
                .cornerRadius(6)
            } else {
                Button {
                    viewModel.showsReversalPicker = true
                } label: {
                    HStack {
                        Image(systemName: "plus.circle")
                            .foregroundColor(AppColors.brandAccent)
                        Text(loc.localized("training.reversalAction.selectMove"))
                            .font(.system(size: 12))
                            .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
                    }
                }
                .buttonStyle(.plain)
                .disabled(viewModel.availableMovesForReversal.isEmpty)
                .id("reversalSelect")
                .overlay {
                    if focusedKey == "reversalSelect" {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-2)
                    }
                }
            }
        }
        .sheet(isPresented: $viewModel.showsReversalPicker) {
            ReversalMovePickerSheet(viewModel: viewModel)
                .onDisappear { viewModel.showsReversalPicker = false }
        }
    }

    private func controlModeLabel(_ mode: TrainingControlMode) -> String {
        switch mode {
        case .standby: return loc.localized("training.control.standby")
        case .human: return loc.localized("training.control.human")
        case .stanceGuard: return loc.localized("training.control.stanceGuard")
        case .fmdSequence: return loc.localized("training.control.fmdSequence")
        }
    }

    private func stanceLabel(_ stance: TrainingStance) -> String {
        switch stance {
        case .stand: return loc.localized("training.stance.stand")
        case .crouch: return loc.localized("training.stance.crouch")
        case .jump: return loc.localized("training.stance.jump")
        }
    }

    private func guardLabel(_ guard: TrainingGuard) -> String {
        switch `guard` {
        case .noBlock: return loc.localized("training.guard.noBlock")
        case .allBlock: return loc.localized("training.guard.allBlock")
        case .randomBlock: return loc.localized("training.guard.randomBlock")
        case .firstHitBlock: return loc.localized("training.guard.firstHitBlock")
        }
    }

    private func wakeUpTechLabel(_ tech: TrainingWakeUpTech) -> String {
        switch tech {
        case .none: return loc.localized("training.wakeUp.none")
        case .quickRecovery: return loc.localized("training.wakeUp.quickRecovery")
        case .backRoll: return loc.localized("training.wakeUp.backRoll")
        }
    }
}

struct ReversalMovePickerSheet: View {
    @ObservedObject var viewModel: TrainingModeOverlayViewModel
    @ObservedObject private var loc = LocalizationManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @StateObject private var navContext = GamepadCustomNavContext(priority: 110)
    @State private var focusedKey: String?

    private enum FocusKey {
        static let close = "close"
        static let clearSearch = "clearSearch"
        static func move(_ index: Int) -> String { "move:\(index)" }
    }

    private var filteredMoves: [FightDataMove] {
        let moves = viewModel.availableMovesForReversal
        guard !searchText.isEmpty else { return moves }
        return moves.filter {
            ($0.name?.localizedCaseInsensitiveContains(searchText) ?? false) ||
            ($0.input?.localizedCaseInsensitiveContains(searchText) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(loc.localized("training.reversalAction.selectMove"))
                    .font(.headline)
                    .foregroundColor(AppColors.textPrimary(colorScheme))
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
                }
                .buttonStyle(.plain)
                .id(FocusKey.close)
                .overlay {
                    if isFocused(FocusKey.close) {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-2)
                    }
                }
            }
            .padding(16)

            HStack(spacing: 8) {
                TextField(loc.localized("training.reversalAction.search"), text: $searchText)
                    .textFieldStyle(.roundedBorder)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
                    }
                    .buttonStyle(.plain)
                    .id(FocusKey.clearSearch)
                    .overlay {
                        if isFocused(FocusKey.clearSearch) {
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(AppColors.brandAccent, lineWidth: 2)
                                .padding(-2)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)

            if filteredMoves.isEmpty {
                Text(loc.localized("training.reversalAction.noMoves"))
                    .font(.caption)
                    .foregroundColor(AppColors.textTertiary(colorScheme))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(filteredMoves.enumerated()), id: \.element.id) { index, move in
                                Button {
                                    viewModel.selectReversalMove(move)
                                    dismiss()
                                } label: {
                                    HStack {
                                        Text(move.name ?? move.input ?? "—")
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundColor(AppColors.textPrimary(colorScheme))
                                            .lineLimit(1)
                                        Spacer()
                                        if let input = move.input {
                                            Text(input)
                                                .font(.system(size: 10, design: .monospaced))
                                                .foregroundColor(AppColors.textTertiary(colorScheme))
                                                .lineLimit(1)
                                        }
                                    }
                                    .padding(.vertical, 6)
                                    .padding(.horizontal, 12)
                                    .background(
                                        viewModel.reversalMoveId == move.id
                                        ? AppColors.brandAccent.opacity(0.15)
                                        : Color.clear
                                    )
                                    .cornerRadius(4)
                                }
                                .buttonStyle(.plain)
                                .id(FocusKey.move(index))
                                .overlay {
                                    if isFocused(FocusKey.move(index)) {
                                        RoundedRectangle(cornerRadius: 4)
                                            .stroke(AppColors.brandAccent, lineWidth: 2)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                    }
                    .onChange(of: focusedKey) { _, key in
                        guard let key, key.hasPrefix("move:") else { return }
                        withAnimation(.easeInOut(duration: 0.15)) {
                            proxy.scrollTo(key, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(width: 320, height: 400)
        .background(AppColors.cardBackground(colorScheme))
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
        var items = [FocusKey.close]
        if !searchText.isEmpty { items.append(FocusKey.clearSearch) }
        items += (0..<filteredMoves.count).map { FocusKey.move($0) }
        return items
    }

    private func configureNavContext() {
        navContext.onAction = { action, index in
            handleNavAction(action, index: index)
        }
        navContext.onDismiss = { dismiss() }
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

    private func moveFocus(by delta: Int, items: [String]) {
        guard !items.isEmpty else { return }
        let next = min(max(navContext.focusIndex + delta, 0), items.count - 1)
        if next == navContext.focusIndex {
            focusedKey = items[next]
        } else {
            navContext.focusIndex = next
        }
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
        case .select:
            activate(key)
            return true
        case .cancel, .focusSearch:
            dismiss()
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

    private func activate(_ key: String) {
        if key == FocusKey.close {
            dismiss()
        } else if key == FocusKey.clearSearch {
            searchText = ""
        } else if key.hasPrefix("move:") {
            let index = Int(key.dropFirst("move:".count)) ?? -1
            guard filteredMoves.indices.contains(index) else { return }
            viewModel.selectReversalMove(filteredMoves[index])
            dismiss()
        }
    }
}

struct SequenceMovePickerSheet: View {
    @ObservedObject var viewModel: TrainingModeOverlayViewModel
    @ObservedObject private var loc = LocalizationManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var selectedCharacterName: String?
    @StateObject private var navContext = GamepadCustomNavContext(priority: 110)
    @State private var focusedKey: String?

    private enum FocusKey {
        static let close = "close"
        static let characterPicker = "characterPicker"
        static let clearSearch = "clearSearch"
        static func move(_ index: Int) -> String { "move:\(index)" }
    }

    private var characters: [FightDataCharacter] {
        viewModel.manager.currentGameData?.characters ?? []
    }

    private var selectedCharacter: FightDataCharacter? {
        if let name = selectedCharacterName {
            return characters.first { $0.name == name }
        }
        return characters.first
    }

    private var currentMoves: [FightDataMove] {
        let char = selectedCharacter ?? characters.first
        return char?.moves.filter { $0.hasInputData } ?? []
    }

    private var filteredMoves: [FightDataMove] {
        guard !searchText.isEmpty else { return currentMoves }
        return currentMoves.filter {
            ($0.name?.localizedCaseInsensitiveContains(searchText) ?? false) ||
            ($0.input?.localizedCaseInsensitiveContains(searchText) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(loc.localized("training.addFMDMove"))
                    .font(.headline)
                    .foregroundColor(AppColors.textPrimary(colorScheme))
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
                }
                .buttonStyle(.plain)
                .id(FocusKey.close)
                .overlay {
                    if isFocused(FocusKey.close) {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-2)
                    }
                }
            }
            .padding(16)

            if characters.count > 1 {
                Picker(selection: $selectedCharacterName) {
                    ForEach(characters) { char in
                        Text(char.name).tag(Optional.some(char.name))
                    }
                } label: {
                    EmptyView()
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .id(FocusKey.characterPicker)
                .overlay {
                    if isFocused(FocusKey.characterPicker) {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-2)
                    }
                }
            }

            HStack(spacing: 8) {
                TextField(loc.localized("training.reversalAction.search"), text: $searchText)
                    .textFieldStyle(.roundedBorder)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
                    }
                    .buttonStyle(.plain)
                    .id(FocusKey.clearSearch)
                    .overlay {
                        if isFocused(FocusKey.clearSearch) {
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(AppColors.brandAccent, lineWidth: 2)
                                .padding(-2)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)

            if filteredMoves.isEmpty {
                Text(loc.localized("training.reversalAction.noMoves"))
                    .font(.caption)
                    .foregroundColor(AppColors.textTertiary(colorScheme))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(filteredMoves.enumerated()), id: \.element.id) { index, move in
                                Button {
                                    addSelectedMove(move)
                                } label: {
                                    HStack {
                                        Text(move.name ?? move.input ?? "—")
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundColor(AppColors.textPrimary(colorScheme))
                                            .lineLimit(1)
                                        Spacer()
                                        if let input = move.input {
                                            Text(input)
                                                .font(.system(size: 10, design: .monospaced))
                                                .foregroundColor(AppColors.textTertiary(colorScheme))
                                                .lineLimit(1)
                                        }
                                    }
                                    .padding(.vertical, 6)
                                    .padding(.horizontal, 12)
                                    .cornerRadius(4)
                                }
                                .buttonStyle(.plain)
                                .id(FocusKey.move(index))
                                .overlay {
                                    if isFocused(FocusKey.move(index)) {
                                        RoundedRectangle(cornerRadius: 4)
                                            .stroke(AppColors.brandAccent, lineWidth: 2)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                    }
                    .onChange(of: focusedKey) { _, key in
                        guard let key, key.hasPrefix("move:") else { return }
                        withAnimation(.easeInOut(duration: 0.15)) {
                            proxy.scrollTo(key, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(width: 320, height: 400)
        .background(AppColors.cardBackground(colorScheme))
        .onAppear {
            if selectedCharacterName == nil {
                selectedCharacterName = characters.first?.name
            }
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

    private func addSelectedMove(_ move: FightDataMove) {
        let charName = selectedCharacterName ?? characters.first?.name ?? ""
        viewModel.addFMDCard(move, characterName: charName)
        dismiss()
    }

    // MARK: - Gamepad navigation

    private func isFocused(_ key: String) -> Bool {
        focusedKey == key
    }

    private var focusItems: [String] {
        var items = [FocusKey.close]
        if characters.count > 1 { items.append(FocusKey.characterPicker) }
        if !searchText.isEmpty { items.append(FocusKey.clearSearch) }
        items += (0..<filteredMoves.count).map { FocusKey.move($0) }
        return items
    }

    private func configureNavContext() {
        navContext.onAction = { action, index in
            handleNavAction(action, index: index)
        }
        navContext.onDismiss = { dismiss() }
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

    private func moveFocus(by delta: Int, items: [String]) {
        guard !items.isEmpty else { return }
        let next = min(max(navContext.focusIndex + delta, 0), items.count - 1)
        if next == navContext.focusIndex {
            focusedKey = items[next]
        } else {
            navContext.focusIndex = next
        }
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
        case .navigateLeft, .navigateRight:
            if key == FocusKey.characterPicker {
                cycleCharacter(delta: action == .navigateRight ? 1 : -1)
            }
            return true
        case .select:
            activate(key)
            return true
        case .cancel, .focusSearch:
            dismiss()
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

    private func cycleCharacter(delta: Int) {
        guard characters.count > 1 else { return }
        let currentIndex = characters.firstIndex(where: { $0.name == selectedCharacterName }) ?? 0
        let nextIndex = (currentIndex + delta + characters.count) % characters.count
        selectedCharacterName = characters[nextIndex].name
    }

    private func activate(_ key: String) {
        if key == FocusKey.close {
            dismiss()
        } else if key == FocusKey.characterPicker {
            cycleCharacter(delta: 1)
        } else if key == FocusKey.clearSearch {
            searchText = ""
        } else if key.hasPrefix("move:") {
            let index = Int(key.dropFirst("move:".count)) ?? -1
            guard filteredMoves.indices.contains(index) else { return }
            addSelectedMove(filteredMoves[index])
        }
    }
}

struct TrainingSequenceTab: View {
    @ObservedObject var viewModel: TrainingModeOverlayViewModel
    var focusedKey: String? = nil
    @ObservedObject private var loc = LocalizationManager.shared
    @Environment(\.colorScheme) private var colorScheme


    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            triggerSection
            frameProfileSection
            autoInvertSection
            cardListSection
        }
        .sheet(isPresented: $viewModel.showsMovePicker) {
            SequenceMovePickerSheet(viewModel: viewModel)
                .onDisappear { viewModel.showsMovePicker = false }
        }
    }

    private var triggerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc.localized("training.sequenceTrigger"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textPrimary(colorScheme))

            Picker(selection: $viewModel.sequenceTrigger) {
                ForEach(TrainingSequenceTrigger.allCases, id: \.self) { t in
                    Text(triggerLabel(t)).tag(t)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            .id("sequenceTrigger")
            .overlay {
                if focusedKey == "sequenceTrigger" {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-2)
                }
            }
        }
    }

    private var frameProfileSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc.localized("training.frameProfile"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textPrimary(colorScheme))

            Picker(selection: $viewModel.frameProfile) {
                ForEach(FrameProfile.allCases, id: \.self) { p in
                    Text("\(p.rawValue)f").tag(p)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            .id("frameProfile")
            .overlay {
                if focusedKey == "frameProfile" {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-2)
                }
            }
        }
    }

    private var autoInvertSection: some View {
        Toggle(isOn: $viewModel.autoInvert) {
            Text(loc.localized("training.autoInvert"))
                .font(.subheadline)
                .foregroundColor(AppColors.textPrimary(colorScheme))
        }
        .id("autoInvert")
        .overlay {
            if focusedKey == "autoInvert" {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(AppColors.brandAccent, lineWidth: 2)
                    .padding(-2)
            }
        }
    }

    private var cardListSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(loc.localized("training.sequenceCards"))
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(AppColors.textPrimary(colorScheme))

                Spacer()

        Menu {
            Button(loc.localized("training.addFMDMove")) { viewModel.showsMovePicker = true }
            Button(loc.localized("training.addDelay")) {
                viewModel.addSequenceCard(.delay(frames: 10))
            }
            Button(loc.localized("training.addTapeBlock")) {
                viewModel.addSequenceCard(.tape(slot: viewModel.activeTapeSlot))
            }
        } label: {
                    Image(systemName: "plus.circle.fill")
                        .foregroundColor(AppColors.brandAccent)
                }
                .menuStyle(.borderlessButton)
                .overlay {
                    if focusedKey == "addMove" || focusedKey == "addDelay" || focusedKey == "addTape" {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-2)
                    }
                }
            }

            if viewModel.config.sequenceCards.isEmpty {
                Text(loc.localized("training.noCards"))
                    .font(.caption)
                    .foregroundColor(AppColors.textTertiary(colorScheme))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else {
                ForEach(Array(viewModel.config.sequenceCards.enumerated()), id: \.element.id) { index, card in
                    cardRow(card)
                        .id("card:\(index)")
                        .overlay {
                            if focusedKey == "card:\(index)" {
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(AppColors.brandAccent, lineWidth: 2)
                            }
                        }
                }
            }
        }
    }

    private func cardRow(_ card: SequenceCard) -> some View {
        HStack {
            Image(systemName: cardIcon(card.cardType))
                .foregroundColor(AppColors.brandAccent)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 1) {
                Text(cardLabel(card))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(AppColors.textPrimary(colorScheme))
                if let detail = cardDetail(card) {
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
                }
            }

            Spacer()

            Button {
                if let index = viewModel.config.sequenceCards.firstIndex(where: { $0.id == card.id }) {
                    viewModel.removeSequenceCard(at: index)
                }
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 10))
                    .foregroundColor(.red.opacity(0.7))
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .background(AppColors.cardBackground(colorScheme).opacity(0.5))
        .cornerRadius(6)
    }

    private func cardIcon(_ type: SequenceCardType) -> String {
        switch type {
        case .fmd: return "flame"
        case .delay: return "clock"
        case .tape: return "cassette.tape"
        }
    }

    private func cardLabel(_ card: SequenceCard) -> String {
        switch card.cardType {
        case .fmd: return card.fmdMoveName ?? "FMD"
        case .delay: return loc.localized("training.delayCard")
        case .tape: return "\(loc.localized("training.tapeCard")) \(card.tapeSlot + 1)"
        }
    }

    private func cardDetail(_ card: SequenceCard) -> String? {
        switch card.cardType {
        case .fmd: return card.fmdCharacterName
        case .delay: return "\(card.delayFrames)f"
        case .tape: return nil
        }
    }

    private func triggerLabel(_ trigger: TrainingSequenceTrigger) -> String {
        switch trigger {
        case .continuousLoop: return loc.localized("training.trigger.loop")
        case .onBlock: return loc.localized("training.trigger.onBlock")
        case .onHit: return loc.localized("training.trigger.onHit")
        }
    }
}

struct TrainingRecordingTab: View {
    @ObservedObject var viewModel: TrainingModeOverlayViewModel
    var focusedKey: String? = nil
    @ObservedObject private var tapeDeck: TapeDeck
    @ObservedObject private var loc = LocalizationManager.shared
    @Environment(\.colorScheme) private var colorScheme

    init(viewModel: TrainingModeOverlayViewModel, focusedKey: String? = nil) {
        self.viewModel = viewModel
        self.focusedKey = focusedKey
        self.tapeDeck = viewModel.manager.tapeDeck
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            activeSlotSection
            slotGrid
            recordControls
        }
    }

    private var activeSlotSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc.localized("training.activeTapeSlot"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textPrimary(colorScheme))

            Picker(selection: $viewModel.activeTapeSlot) {
                ForEach(0..<TapeDeck.maxSlots, id: \.self) { i in
                    Text(loc.localized("training.tapeSlot") + " \(i + 1)").tag(i)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            .id("activeTapeSlot")
            .overlay {
                if focusedKey == "activeTapeSlot" {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-2)
                }
            }
        }
    }

    private var slotGrid: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc.localized("training.tapeSlots"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textPrimary(colorScheme))

            ForEach(0..<TapeDeck.maxSlots, id: \.self) { slot in
                HStack {
                    Image(systemName: tapeDeck.slots[slot] != nil ? "cassette.tape.fill" : "cassette.tape")
                        .foregroundColor(tapeDeck.slots[slot] != nil ? AppColors.brandAccent : AppColors.textTertiary(colorScheme))

                    Text(tapeDeck.slots[slot] != nil
                         ? "\(tapeDeck.slots[slot]!.frames.count)f"
                         : loc.localized("training.emptySlot"))
                        .font(.system(size: 12))
                        .foregroundColor(AppColors.textPrimary(colorScheme))

                    Spacer()

                    if tapeDeck.slots[slot] != nil {
                        Button {
                            viewModel.clearTapeSlot(slot)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 10))
                                .foregroundColor(.red.opacity(0.7))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 8)
                .background(AppColors.cardBackground(colorScheme).opacity(0.5))
                .cornerRadius(6)
                .id("tapeSlot:\(slot)")
                .overlay {
                    if focusedKey == "tapeSlot:\(slot)" {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                    }
                }
            }
        }
    }

    private var recordControls: some View {
        HStack(spacing: 12) {
            Button {
                viewModel.toggleRecording()
            } label: {
                Label(
                    tapeDeck.isRecording ? loc.localized("training.stopRecording") :
                    tapeDeck.isCountingDown ? loc.localized("training.cancelCountdown") :
                    loc.localized("training.startRecording"),
                    systemImage: tapeDeck.isRecording ? "stop.circle.fill" : "record.circle"
                )
                .foregroundColor(tapeDeck.isRecording || tapeDeck.isCountingDown ? .red : AppColors.brandAccent)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .id("record")
            .overlay {
                if focusedKey == "record" {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-2)
                }
            }

            if tapeDeck.isCountingDown {
                Text("3…2…1")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundColor(.orange)
            } else if tapeDeck.isRecording {
                Text("\(tapeDeck.recordFrameCount)f")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
            }
        }
    }
}

struct TrainingSettingsTab: View {
    @ObservedObject var viewModel: TrainingModeOverlayViewModel
    var focusedKey: String? = nil
    @ObservedObject private var loc = LocalizationManager.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            resetPositionSection
            overlayPositionSection
            healthRegenSection
            superMeterSection
            hotkeySection
            buttonDisplaySection
        }
    }

    private var buttonDisplaySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc.localized("settings.moveList.display"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textPrimary(colorScheme))

            Toggle(loc.localized("settings.moveList.showMoveNames"), isOn: Binding(
                get: { AppSettings.getBool("moveListShowMoveNames", defaultValue: false) },
                set: { newValue in
                    AppSettings.setBool("moveListShowMoveNames", value: newValue)
                    viewModel.onMoveListSettingsChanged?()
                }
            ))
            .id("showMoveNames")
            .overlay {
                if focusedKey == "showMoveNames" {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-2)
                }
            }

            Picker(loc.localized("settings.moveList.buttonDisplayMode"), selection: Binding(
                get: { ButtonDisplayMode.current },
                set: { newValue in
                    AppSettings.set(ButtonDisplayMode.settingsKey, value: newValue.rawValue)
                    viewModel.onMoveListSettingsChanged?()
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
            .tint(AppColors.brandAccent)
            .id("buttonDisplayMode")
            .overlay {
                if focusedKey == "buttonDisplayMode" {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-2)
                }
            }
            Text(loc.localized("settings.moveList.buttonDisplayModeDesc"))
                .font(.caption)
                .foregroundColor(AppColors.textTertiary(colorScheme))
        }
    }

    private var resetPositionSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc.localized("training.resetPosition"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textPrimary(colorScheme))

            Picker(selection: $viewModel.resetPosition) {
                ForEach(TrainingResetPosition.allCases, id: \.self) { r in
                    Text(resetLabel(r)).tag(r)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            .id("resetPosition")
            .overlay {
                if focusedKey == "resetPosition" {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-2)
                }
            }

        HStack(spacing: 8) {
            Button {
                viewModel.performReset()
            } label: {
                Image(systemName: "arrow.counterclockwise")
                Text(loc.localized("training.resetNow"))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .id("resetNow")
            .overlay {
                if focusedKey == "resetNow" {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-2)
                }
            }

            if viewModel.resetPosition == .custom
                || viewModel.resetPosition == .leftCorner
                || viewModel.resetPosition == .rightCorner {
                Button {
                    if viewModel.resetPosition == .custom {
                        viewModel.saveResetPoint()
                    } else {
                        viewModel.saveCornerResetPoint()
                    }
                } label: {
                    Image(systemName: "bookmark.fill")
                    Text(loc.localized("training.savePoint"))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .id("savePoint")
                .overlay {
                    if focusedKey == "savePoint" {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-2)
                    }
                }
            }
        }
        }
    }

    private var healthRegenSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc.localized("training.healthRegen"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textPrimary(colorScheme))

            Picker(selection: $viewModel.healthRegen) {
                ForEach(TrainingHealthRegen.allCases, id: \.self) { r in
                    Text(healthRegenLabel(r)).tag(r)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            .id("healthRegen")
            .overlay {
                if focusedKey == "healthRegen" {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-2)
                }
            }
        }
    }

    private var superMeterSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc.localized("training.superMeter"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textPrimary(colorScheme))

            Picker(selection: $viewModel.superMeter) {
                ForEach(TrainingSuperMeter.allCases, id: \.self) { m in
                    Text(meterLabel(m)).tag(m)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            .id("superMeter")
            .overlay {
                if focusedKey == "superMeter" {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-2)
                }
            }
        }
    }

    private func healthRegenLabel(_ regen: TrainingHealthRegen) -> String {
        switch regen {
        case .instantRefill: return loc.localized("training.regen.instant")
        case .linearRegen: return loc.localized("training.regen.linear")
        case .normal: return loc.localized("training.regen.normal")
        }
    }

    private func meterLabel(_ meter: TrainingSuperMeter) -> String {
        switch meter {
        case .alwaysMaxed: return loc.localized("training.meter.maxed")
        case .keepCurrent: return loc.localized("training.meter.keep")
        case .empty: return loc.localized("training.meter.empty")
        }
    }

    private func resetLabel(_ reset: TrainingResetPosition) -> String {
        switch reset {
        case .roundStart: return loc.localized("training.reset.roundStart")
        case .leftCorner: return loc.localized("training.reset.leftCorner")
        case .rightCorner: return loc.localized("training.reset.rightCorner")
        case .custom: return loc.localized("training.reset.custom")
        }
    }

    private var overlayPositionSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc.localized("training.overlayPosition"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textPrimary(colorScheme))

            Button {
                viewModel.onResetOverlayPosition?()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.counterclockwise")
                    Text(loc.localized("training.resetOverlayPosition"))
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .id("overlayReset")
            .overlay {
                if focusedKey == "overlayReset" {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                        .padding(-2)
                }
            }
        }
    }

    private var hotkeySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc.localized("training.hotkeys"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textPrimary(colorScheme))

            VStack(alignment: .leading, spacing: 3) {
                hotkeyRow(loc.localized("training.hotkeys.reset"))
                hotkeyRow(loc.localized("training.hotkeys.record"))
                hotkeyRow(loc.localized("training.hotkeys.playback"))
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .background(AppColors.cardBackground(colorScheme).opacity(0.5))
            .cornerRadius(6)
        }
    }

    private func hotkeyRow(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, design: .monospaced))
            .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
    }
}

struct TrainingDisplayTab: View {
    @ObservedObject var viewModel: TrainingModeOverlayViewModel
    @ObservedObject private var loc = LocalizationManager.shared
    @ObservedObject private var sequenceRunner = TrainingModeManager.shared.sequenceRunner
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            inputHistorySection
            fmdMonitorSection
            frameAdvantageSection
        }
    }

    private var inputHistorySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc.localized("training.inputDisplay"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textPrimary(colorScheme))

            if viewModel.p1InputHistory.isEmpty {
                Text(loc.localized("training.inputDisplay.noData"))
                    .font(.caption)
                    .foregroundColor(AppColors.textTertiary(colorScheme))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(viewModel.p1InputHistory.suffix(8).reversed()) { entry in
                        inputHistoryRow(entry)
                    }
                }
                .padding(8)
                .background(AppColors.cardBackground(colorScheme).opacity(0.5))
                .cornerRadius(6)
            }
        }
    }

    private func inputHistoryRow(_ entry: TrainingModeOverlayViewModel.InputHistoryEntry) -> some View {
        let dirTokens = retroButtonsToDirectionTokens(entry.directions)
        let btnTokens = retroButtonsToButtonTokens(entry.buttons, manager: viewModel.manager)

        return HStack(spacing: NotationMetrics.tokenSpacing) {
            Text("\(entry.frameIndex)")
                .font(.system(size: 8, design: .monospaced))
                .foregroundColor(AppColors.textTertiary(colorScheme))
                .frame(width: 24, alignment: .trailing)

            ForEach(Array(dirTokens.enumerated()), id: \.offset) { _, token in
                MoveNotationTokenView(token: token, isHighlighted: true, compact: true)
            }

            ForEach(Array(btnTokens.enumerated()), id: \.offset) { _, token in
                MoveNotationTokenView(token: token, isHighlighted: true, compact: true)
            }

            Spacer()
        }
        .frame(height: 18)
    }

    private func retroButtonsToDirectionTokens(_ buttons: Set<RetroButton>) -> [NotationToken] {
        guard let dir = FightDataDirection.fromRetroButtons(held: buttons) else { return [] }
        return [.direction(dir)]
    }

    private func retroButtonsToButtonTokens(_ buttons: Set<RetroButton>, manager: TrainingModeManager) -> [NotationToken] {
        let nonDirButtons = buttons.filter { !$0.isDirectional }
        guard !nonDirButtons.isEmpty else { return [] }

        let gameData = manager.currentGameData
        let layout = manager.currentArcadeLayout
        let systemID = manager.currentSystemID
        let sysCtrlMap = gameData?.systemControlMappings
        let displayMode = ButtonDisplayMode.current

        var tokens: [NotationToken] = []
        let sorted = nonDirButtons.sorted(by: { $0.rawValue < $1.rawValue })
        var first = true
        for btn in sorted {
            guard let fdKey = ArcadeButtonMapper.shared.fightDataKey(for: btn, layout: layout, systemID: systemID, systemControlMappings: sysCtrlMap) else { continue }
            if !first { tokens.append(.separator) }
            first = false
            let btnType = MoveNotationRenderer.resolveButtonType(fdKey, gameData: gameData)
            switch displayMode {
            case .symbol:
                tokens.append(.button(btnType))
            case .consoleButton:
                tokens.append(.buttonKeyLabel(btnType, keyLabel: btn.rawValue.uppercased()))
            case .inputKey:
                if let kl = ButtonKeyResolver.keyLabel(for: fdKey, systemID: systemID, layout: layout, systemControlMappings: sysCtrlMap) {
                    tokens.append(.buttonKeyLabel(btnType, keyLabel: kl))
                } else {
                    tokens.append(.button(btnType))
                }
            }
        }
        return tokens
    }

    private var fmdMonitorSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc.localized("training.fmdMonitor"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textPrimary(colorScheme))

            if sequenceRunner.isExecuting, let name = sequenceRunner.activeFMDMoveName {
                VStack(alignment: .leading, spacing: 4) {
                    Text(name)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundColor(AppColors.brandAccent)
                        .lineLimit(1)

                    if sequenceRunner.activeFMDTotalFrames > 0 {
                        ProgressView(value: Double(sequenceRunner.activeFMDFrame), total: Double(sequenceRunner.activeFMDTotalFrames))
                            .progressViewStyle(.linear)
                            .tint(AppColors.brandAccent)

                        Text("Frame \(sequenceRunner.activeFMDFrame + 1)/\(sequenceRunner.activeFMDTotalFrames)")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundColor(AppColors.textSecondaryNeutral(colorScheme))
                    }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 8)
                .background(AppColors.brandAccent.opacity(0.1))
                .cornerRadius(4)
            } else if sequenceRunner.waitingForTrigger {
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 6, height: 6)
                    Text(loc.localized("training.fmdMonitor.waiting"))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.orange)
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 8)
                .background(Color.orange.opacity(0.1))
                .cornerRadius(4)
            } else {
                Text(loc.localized("training.fmdMonitor.idle"))
                    .font(.caption)
                    .foregroundColor(AppColors.textTertiary(colorScheme))
            }
        }
    }

    private var frameAdvantageSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc.localized("training.frameAdvantage"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(AppColors.textPrimary(colorScheme))

            Text(loc.localized("training.frameAdvantage.comingSoon"))
                .font(.caption)
                .foregroundColor(AppColors.textTertiary(colorScheme))
        }
    }
}

struct TrainingMovesTab: View {
    @ObservedObject var viewModel: TrainingModeOverlayViewModel
    var focusedKey: String? = nil
    @ObservedObject private var loc = LocalizationManager.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let game = viewModel.manager.currentGameData {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(game.characters, id: \.name) { character in
                        characterRow(character)
                    }
                }
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "questionmark.folder")
                    .font(.title2)
                    .foregroundColor(AppColors.textTertiary(colorScheme))
                Text(loc.localized("training.noGameData"))
                    .font(.caption)
                    .foregroundColor(AppColors.textTertiary(colorScheme))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        }
    }

    @ViewBuilder
    private func characterRow(_ character: FightDataCharacter) -> some View {
        let isExpanded = viewModel.expandedCharacterId == character.id
        let isEnabled = viewModel.enabledCharacterName == character.name

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "person.fill")
                    .font(.system(size: 12))
                    .foregroundColor(isEnabled ? AppColors.brandAccent : AppColors.textSecondaryNeutral(colorScheme))

                Text(character.name)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundColor(isEnabled ? AppColors.brandAccent : AppColors.textPrimary(colorScheme))

                Spacer()

                if isEnabled {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(AppColors.brandAccent)
                }

                let sections = viewModel.sectionsForCharacter(character)
                let enabledCount = sections.filter { viewModel.isSectionEnabled(characterName: character.name, section: $0) }.count
                if enabledCount < sections.count && !isEnabled {
                    Text(verbatim: "\(enabledCount)/\(sections.count)")
                        .font(.caption2)
                        .foregroundColor(AppColors.textTertiary(colorScheme))
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        viewModel.toggleExpandCharacter(character)
                    }
                } label: {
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
                .allowsHitTesting(true)
                .id("movesSet:\(character.id)")
                .overlay {
                    if focusedKey == "movesSet:\(character.id)" {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-2)
                    }
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
            .onTapGesture {
                viewModel.selectCharacterAndShowMoves(character)
            }
            .background(isEnabled ? AppColors.brandAccent.opacity(0.15) : AppColors.cardBackground(colorScheme).opacity(0.3))
            .cornerRadius(6)
            .id("movesCharacter:\(character.id)")
            .overlay {
                if focusedKey == "movesCharacter:\(character.id)" {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(AppColors.brandAccent, lineWidth: 2)
                }
            }

            if isExpanded {
                characterSectionsView(character)
                    .padding(.leading, 20)
                    .padding(.top, 2)
            }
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
                            .foregroundColor(isEnabled ? AppColors.textPrimary(colorScheme) : AppColors.textTertiary(colorScheme))
                    }
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .tint(AppColors.brandAccent)
                    .id("movesSection:\(character.id):\(section)")
                    .overlay {
                        if focusedKey == "movesSection:\(character.id):\(section)" {
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(AppColors.brandAccent, lineWidth: 2)
                                .padding(-2)
                        }
                    }

                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }

            HStack(spacing: 8) {
                Button {
                    viewModel.enableAllSections(characterName: character.name, sections: sections)
                } label: {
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
                .id("movesEnableAll:\(character.id)")
                .overlay {
                    if focusedKey == "movesEnableAll:\(character.id)" {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-2)
                    }
                }

                Button {
                    viewModel.disableAllSections(characterName: character.name, sections: sections)
                } label: {
                    Text(loc.localized("movelist.disableAll"))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(AppColors.textTertiary(colorScheme))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.white.opacity(0.06))
                        )
                }
                .buttonStyle(.plain)
                .id("movesDisableAll:\(character.id)")
                .overlay {
                    if focusedKey == "movesDisableAll:\(character.id)" {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-2)
                    }
                }

                Spacer()

                Button {
                    viewModel.selectCharacterAndShowMoves(character)
                } label: {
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
                .id("movesSaveAndSelect:\(character.id)")
                .overlay {
                    if focusedKey == "movesSaveAndSelect:\(character.id)" {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(AppColors.brandAccent, lineWidth: 2)
                            .padding(-2)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - P2 Join Status Overlay (shown on game window during P2 join)

struct P2JoinStatusOverlay: View {
    let frameDriver: TrainingFramePollDriver
    let isArcadeSystem: Bool
    @ObservedObject private var loc = LocalizationManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var phase: Int = 0
    @State private var frame: Int = 0
    @State private var maxFrames: Int = 0
    @State private var timer: Timer?

    private let pollInterval: TimeInterval = 0.1

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ProgressView()
                    .scaleEffect(0.8)
                    .controlSize(.small)
                Text(loc.localized("training.p2Join.joining"))
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundColor(.white)

            Text(phaseText)
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.85))

            if maxFrames > 0 {
                ProgressView(value: min(Double(frame) / Double(maxFrames), 1.0))
                    .tint(.white)
                    .progressViewStyle(.linear)
                    .frame(width: 160)
            } else {
                ProgressView()
                    .scaleEffect(0.6)
                    .progressViewStyle(.circular)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.black.opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(.trailing, 20)
        .padding(.top, 60)
        .onAppear(perform: startPolling)
        .onDisappear(perform: stopPolling)
    }

    private var phaseText: String {
        if isArcadeSystem {
            switch phase {
            case 1: return loc.localized("training.p2Join.insertingCoin")
            case 2: return loc.localized("training.p2Join.coinReleased")
            case 3: return loc.localized("training.p2Join.pressingStart")
            case 4: return loc.localized("training.p2Join.waitingCharSelect")
            case 5: return loc.localized("training.p2Join.selectingCharacter")
            default: return ""
            }
        } else {
            switch phase {
            case 1: return loc.localized("training.p2Join.pressingStart")
            case 2: return loc.localized("training.p2Join.waitingCharSelect")
            case 3: return loc.localized("training.p2Join.selectingCharacter")
            default: return ""
            }
        }
    }

    private func startPolling() {
        phase = frameDriver.currentP2JoinPhase
        frame = frameDriver.currentP2JoinFrame
        maxFrames = frameDriver.p2JoinMaxFramesForCurrentPhase
        timer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { _ in
            Task { @MainActor in
                phase = frameDriver.currentP2JoinPhase
                frame = frameDriver.currentP2JoinFrame
                maxFrames = frameDriver.p2JoinMaxFramesForCurrentPhase
            }
        }
    }

    private func stopPolling() {
        timer?.invalidate()
        timer = nil
    }
}
