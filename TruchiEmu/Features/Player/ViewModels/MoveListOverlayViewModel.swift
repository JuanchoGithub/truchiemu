import Foundation
import Combine

@MainActor
class MoveListOverlayViewModel: ObservableObject {
    @Published private(set) var filteredMoves: [ResolvedMove] = []
    @Published private(set) var isOverlayVisible: Bool = false {
        didSet {
            guard oldValue != isOverlayVisible, isOverlayVisible else { return }
            startFacingTracking()
        }
    }
    @Published private(set) var needsCharacterSelection: Bool = false
    @Published private(set) var hasGameData: Bool = false
    @Published private(set) var matchedMoveName: String? = nil
    @Published private(set) var inputSteps: [InputDisplayStep] = []
    @Published private(set) var inputDirections: [FightDataDirection] = []
    @Published private(set) var inputDirectionCharges: [Bool] = []
    @Published private(set) var inputButtons: [Set<String>] = []
    @Published private(set) var pendingCharacter: FightDataCharacter? = nil
    @Published private(set) var expandedCharacterId: String? = nil
    @Published private(set) var buttonKeyLabels: [String: String] = [:]
    @Published var enabledCharacterName: String? = nil
    @Published private(set) var showMoveNames: Bool = false
    @Published private(set) var facingSupport: FacingSupport = .unavailable
    /// True when the local player (P1) faces left. The move list shows the
    /// commands in screen space, so the arrows flip with the player.
    @Published private(set) var facingLeft: Bool = false

    let moveListService: MoveListService
    let inputStateTracker: InputStateTracker
    let facingTracker = GameFacingTracker()

    private var cancellables = Set<AnyCancellable>()
    private var moveAttemptCounts: [String: Int] = [:]
    private var directionAttemptCounts: [FightDataDirection: Int] = [:]
    private var lastSequenceLength: Int = 0
    private var lastAttemptSequence: [InputSequenceStep] = []
    private var matchedMoveResetTask: Task<Void, Never>?
    private let storageService = MoveListStorageService.shared

    private let moveForest = MoveForest()
    private var lastForestCompleted: [String] = []
    private var lastForestInProgress: [String: (matched: Int, total: Int)] = [:]
    private var moveTryCounts: [String: Int] = [:]
    private var lastSlotCharacterId: String?

    // The resolved move list and its forest only change when the character,
    // game, button labels, or stored move metadata change. Rebuilding them on
    // every controller event (which is what the overlay used to do) costs
    // several milliseconds per event and stalls the render loop.
    private var cachedMoves: [ResolvedMove] = []
    private var cachedMoveById: [String: ResolvedMove] = [:]
    private var cachedMovesKey: String = ""
    private var contentRevision: Int = 0

    private var maxMovesToShow: Int { AppSettings.getInt("moveListMaxMoves", defaultValue: 5) }
    private var moveSlotOrder: [String] = []
    private var currentROM: ROM?
    private var launchCoreID: String = ""

    init(runner: EmulatorRunner) {
        self.moveListService = MoveListService()
        self.inputStateTracker = InputStateTracker(runner: runner)

        inputStateTracker.$inputSequence
            .receive(on: DispatchQueue.main)
            .sink { [weak self] sequence in
                self?.updateFilteredMoves(for: sequence)
            }
            .store(in: &cancellables)

        inputStateTracker.$detectedMotions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.updateFilteredMoves(for: self.inputStateTracker.inputSequence)
            }
            .store(in: &cancellables)

        moveListService.$selectedCharacter
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.updateFilteredMoves(for: self.inputStateTracker.inputSequence)
            }
            .store(in: &cancellables)

        moveListService.$currentGameData
            .receive(on: DispatchQueue.main)
            .sink { [weak self] data in
                self?.hasGameData = data != nil
            }
            .store(in: &cancellables)

        // The display is in screen space: when P1 crosses up, the command
        // arrows and the live input strip flip. The matcher keeps using the
        // canonical (facing-right) sequence.
        facingTracker.$p1FacesLeft
            .receive(on: DispatchQueue.main)
            .sink { [weak self] facesLeft in
                guard let self, self.facingLeft != facesLeft else { return }
                self.facingLeft = facesLeft
                self.updateFilteredMoves(for: self.inputStateTracker.inputSequence)
            }
            .store(in: &cancellables)
    }

    func activate() {
        enabledCharacterName = nil
        pendingCharacter = nil
        needsCharacterSelection = true
        isOverlayVisible = false
        showMoveNames = AppSettings.getBool("moveListShowMoveNames", defaultValue: false)
        computeButtonKeyLabels(systemID: inputStateTracker.systemID)
    }

    func selectPendingCharacter(_ character: FightDataCharacter) {
        pendingCharacter = character
    }

    func toggleCharacter(_ character: FightDataCharacter) {
        if enabledCharacterName == character.name {
            enabledCharacterName = nil
            isOverlayVisible = false
            filteredMoves = []
            inputStateTracker.clearSequence()
            inputSteps = []
            inputDirections = []
            inputDirectionCharges = []
            return
        }
        moveListService.selectCharacter(character)
        enabledCharacterName = character.name
        pendingCharacter = nil
        expandedCharacterId = nil
        needsCharacterSelection = true
        isOverlayVisible = true
        updateFilteredMoves(for: inputStateTracker.inputSequence)
        NotationTokenImageCache.shared.prepareCache(moves: filteredMoves)
    }

    func showCharacterSelection() {
        needsCharacterSelection = true
        isOverlayVisible = false
        expandedCharacterId = nil
    }

    func confirmPendingCharacter() {
        guard let character = pendingCharacter else { return }
        moveListService.selectCharacter(character)
        enabledCharacterName = character.name
        pendingCharacter = nil
        expandedCharacterId = nil
        needsCharacterSelection = false
        isOverlayVisible = true
        updateFilteredMoves(for: inputStateTracker.inputSequence)
        NotationTokenImageCache.shared.prepareCache(moves: filteredMoves)
    }

    func confirmCharacter(_ character: FightDataCharacter) {
        moveListService.selectCharacter(character)
        pendingCharacter = nil
        expandedCharacterId = nil
        enabledCharacterName = character.name
        needsCharacterSelection = false
        isOverlayVisible = true
        updateFilteredMoves(for: inputStateTracker.inputSequence)
        NotationTokenImageCache.shared.prepareCache(moves: filteredMoves)
    }

    func deactivate() {
        isOverlayVisible = false
        needsCharacterSelection = false
        enabledCharacterName = nil
        pendingCharacter = nil
        expandedCharacterId = nil
        facingTracker.stop()
        inputStateTracker.clearSequence()
        filteredMoves = []
        moveSlotOrder.removeAll()
        inputSteps = []
        inputDirections = []
        inputDirectionCharges = []
        inputButtons = []
        matchedMoveName = nil
        matchedMoveResetTask?.cancel()
        matchedMoveResetTask = nil
        moveAttemptCounts.removeAll()
        moveTryCounts.removeAll()
        directionAttemptCounts.removeAll()
        lastAttemptSequence.removeAll()
        lastForestInProgress.removeAll()
        lastSlotCharacterId = nil
        NotationTokenImageCache.shared.clear()
    }

    func loadForGame(_ rom: ROM, coreID: String) {
        currentROM = rom
        launchCoreID = coreID
        moveListService.loadGameData(for: rom)
        // refreshFacingSupport() is now lazy — called in startFacingTracking()
        // only when the move-list overlay actually activates, so it does not
        // block game launch.
        let systemID = rom.systemID ?? "default"
        inputStateTracker.systemID = systemID
        if let game = moveListService.currentGameData {
            inputStateTracker.arcadeLayout = ArcadeButtonMapper.shared.arcadeLayout(for: game)
            inputStateTracker.systemControlMappings = game.systemControlMappings
        }
        inputStateTracker.facingLeftProvider = { [weak self] in
            self?.facingTracker.p1FacesLeft ?? false
        }
        computeButtonKeyLabels(systemID: systemID)
        updateFilteredMoves(for: inputStateTracker.inputSequence)
    }

    /// Facing is only needed while the move list is active. Restarting the
    /// poller here also covers "toggle off, then toggle on again".
    private func startFacingTracking() {
        guard let currentROM else { return }
        // Lazy facing support refresh: only computed when the overlay actually
        // activates, not during game launch.
        refreshFacingSupport()
        // A rule on a core that does not expose the same RAM layout would read
        // unrelated bytes and flip the commands at random. Keep the default
        // facing in that case; the notice already tells the user to use FBNeo.
        guard facingSupport == .available else {
            facingTracker.stop()
            return
        }
        facingTracker.start(rom: currentROM)
    }

    /// Decides which direction notice the overlay shows. The tracking itself
    /// keeps the defaults when the game has no rule or the core is wrong.
    private func refreshFacingSupport() {
        defer {
            let state: String
            switch facingSupport {
            case .available: state = "available"
            case .needsFBNeo(let installed): state = "needsFBNeo(installed:\(installed))"
            case .needsCore(let core): state = "needsCore(\(core))"
            case .unavailable: state = "unavailable"
            }
            LoggerService.info(category: "Facing", "support=\(state) core=\(launchCoreID)")
        }
        guard let currentROM, let rules = FacingRuleStore.shared.rules(for: currentROM) else {
            if facingSupport != .unavailable { facingSupport = .unavailable }
            return
        }
        if FacingRuleStore.coreSupportsFacing(launchCoreID, for: rules) {
            if facingSupport != .available { facingSupport = .available }
        } else if let verified = rules.verifiedCore, !verified.isEmpty {
            let support = FacingSupport.needsCore(FacingRuleStore.shortCoreName(verified))
            if facingSupport != support { facingSupport = support }
        } else {
            let installed = CoreManager.shared.isInstalled(coreID: FacingRuleStore.facingCoreID)
            let support = FacingSupport.needsFBNeo(installed: installed)
            if facingSupport != support { facingSupport = support }
        }
    }

    func refreshButtonKeyLabels() {
        let systemID = inputStateTracker.systemID
        computeButtonKeyLabels(systemID: systemID)
        updateFilteredMoves(for: inputStateTracker.inputSequence)
    }

    var buttonDisplayMode: ButtonDisplayMode {
        ButtonDisplayMode.current
    }

    private func computeButtonKeyLabels(systemID: String) {
        defer { contentRevision &+= 1 }
        guard let game = moveListService.currentGameData else {
            buttonKeyLabels = [:]
            return
        }
        let layout = ArcadeButtonMapper.shared.arcadeLayout(for: game)
        let controlLabelKeys = Array(moveListService.controlLabels.keys)
        let controlAbbrKeys = Array(moveListService.controlAbbreviations.keys)
        let groupKeys = game.controlGroups.flatMap { Array($0.keys) } ?? []
        let uniqueKeys = Array(Set(controlLabelKeys + controlAbbrKeys + groupKeys))
        switch ButtonDisplayMode.current {
        case .symbol:
            buttonKeyLabels = [:]
        case .consoleButton:
            buttonKeyLabels = ButtonKeyResolver.allConsoleButtonLabels(
                fightDataKeys: uniqueKeys,
                systemID: systemID,
                layout: layout,
                systemControlMappings: game.systemControlMappings
            )
        case .inputKey:
            buttonKeyLabels = ButtonKeyResolver.allKeyLabels(
                fightDataKeys: uniqueKeys,
                systemID: systemID,
                layout: layout,
                systemControlMappings: game.systemControlMappings
            )
        }
    }

    func selectCharacter(_ character: FightDataCharacter) {
        moveListService.selectCharacter(character)
    }

    func toggleFavorite(moveId: String) {
        guard let gameName = gameName else { return }
        let charName = isCommonMoveId(moveId) ? "__common__" : (selectedCharacterName ?? "")
        storageService.toggleFavorite(gameName: gameName, characterName: charName, moveId: moveId)
        invalidateMoveCache()
        updateFilteredMoves(for: inputStateTracker.inputSequence)
    }

    func toggleHidden(moveId: String) {
        guard let gameName = gameName else { return }
        let charName = isCommonMoveId(moveId) ? "__common__" : (selectedCharacterName ?? "")
        storageService.toggleHidden(gameName: gameName, characterName: charName, moveId: moveId)
        invalidateMoveCache()
        updateFilteredMoves(for: inputStateTracker.inputSequence)
    }

    func isFavorite(moveId: String) -> Bool {
        guard let gameName = gameName else { return false }
        let charName = isCommonMoveId(moveId) ? "__common__" : (selectedCharacterName ?? "")
        return storageService.isFavorite(gameName: gameName, characterName: charName, moveId: moveId)
    }

    func toggleExpandCharacter(_ character: FightDataCharacter) {
        if expandedCharacterId == character.id {
            expandedCharacterId = nil
        } else {
            expandedCharacterId = character.id
        }
    }

    func sectionsForCharacter(_ character: FightDataCharacter) -> [String] {
        var sections: [String] = []
        let categoryKeys = Set(character.moves.map(\.category)).sorted()
        sections.append(contentsOf: categoryKeys)
        if let commonMoves = moveListService.currentGameData?.commonCommands, !commonMoves.isEmpty {
            sections.append(MoveListStorageService.commonSectionKey)
        }
        return sections
    }

    func sectionLabel(_ section: String) -> String {
        if section == MoveListStorageService.commonSectionKey {
            return LocalizationManager.shared.localized("movelist.commonMoves")
        }
        let gameCategories = moveListService.currentGameData?.categories ?? [:]
        return moveListService.resolveCategoryLabel(section, gameCategories: gameCategories)
    }

    func isSectionEnabled(characterName: String, section: String) -> Bool {
        guard let gName = gameName else { return section != MoveListStorageService.commonSectionKey }
        let hasEntry = storageService.hasSectionEntry(gameName: gName, characterName: characterName, section: section)
        if hasEntry {
            return !storageService.isSectionHidden(gameName: gName, characterName: characterName, section: section)
        }
        return section != MoveListStorageService.commonSectionKey
    }

    func toggleSection(characterName: String, section: String) {
        guard let gName = gameName else { return }
        storageService.toggleSectionHidden(gameName: gName, characterName: characterName, section: section)
        invalidateMoveCache()
        objectWillChange.send()
        if moveListService.selectedCharacter?.name == characterName {
            updateFilteredMoves(for: inputStateTracker.inputSequence)
        }
    }

    func enableAllSections(characterName: String, sections: [String]) {
        guard let gName = gameName else { return }
        storageService.setAllSections(gameName: gName, characterName: characterName, sections: sections, hidden: false)
        invalidateMoveCache()
        objectWillChange.send()
        if moveListService.selectedCharacter?.name == characterName {
            updateFilteredMoves(for: inputStateTracker.inputSequence)
        }
    }

    func disableAllSections(characterName: String, sections: [String]) {
        guard let gName = gameName else { return }
        storageService.setAllSections(gameName: gName, characterName: characterName, sections: sections, hidden: true)
        invalidateMoveCache()
        objectWillChange.send()
        if moveListService.selectedCharacter?.name == characterName {
            updateFilteredMoves(for: inputStateTracker.inputSequence)
        }
    }

    func confirmAndShowOverlay(character: FightDataCharacter) {
        moveListService.selectCharacter(character)
        enabledCharacterName = character.name
        pendingCharacter = nil
        expandedCharacterId = nil
        needsCharacterSelection = false
        isOverlayVisible = true
        updateFilteredMoves(for: inputStateTracker.inputSequence)
        NotationTokenImageCache.shared.prepareCache(moves: filteredMoves)
    }



    var gameName: String? {
        moveListService.currentGameData?.name
    }

    var characters: [FightDataCharacter] {
        moveListService.availableCharacters
    }

    var selectedCharacterName: String? {
        moveListService.selectedCharacter?.name
    }

    var maxDisplayMoves: Int { maxMovesToShow }

    var hasActiveInput: Bool {
        !inputSteps.isEmpty
    }

    /// Drops the memoized resolved move list and forest so the next update
    /// rebuilds them. Call this after stored move metadata changes.
    private func invalidateMoveCache() {
        contentRevision &+= 1
    }

    private func updateFilteredMoves(for sequence: [InputSequenceStep]) {
        guard let character = moveListService.selectedCharacter else {
            if !filteredMoves.isEmpty {
                filteredMoves = []
            }
            return
        }

        // Nothing displays the move list while both panels are hidden. Keep the
        // input pipeline cheap after the overlay is dismissed.
        guard isOverlayVisible || needsCharacterSelection else { return }

        let shouldShowNames = AppSettings.getBool("moveListShowMoveNames", defaultValue: false)
        if showMoveNames != shouldShowNames {
            showMoveNames = shouldShowNames
        }

        let rawDirections = inputStateTracker.rawDirectionHistory
        let motions = inputStateTracker.detectedMotions

        let directions: [FightDataDirection] = rawDirections
        let directionCharges: [Bool] = Array(repeating: false, count: rawDirections.count)
        var buttons: [Set<String>] = []
        for step in sequence {
            if !step.buttons.isEmpty {
                buttons.append(step.buttons)
            }
        }

        var steps: [InputDisplayStep] = []
        if !motions.isEmpty {
            let motionRawCounts = motions.map { (motion: DetectedMotion) -> Int in
                switch motion {
                case .quarterCircle: return 3
                case .halfCircle: return 5
                case .fullCircle: return 8
                }
            }
            let totalConsumed = motionRawCounts.reduce(0, +)
            let unconsumedCount = max(0, rawDirections.count - totalConsumed)
            var rawDirsSeen = 0
            var motionTokensInserted = false

            for step in sequence {
                if step.direction != nil {
                    rawDirsSeen += 1
                }
                if rawDirsSeen > unconsumedCount && !motionTokensInserted {
                    for motion in motions {
                        switch motion {
                        case .quarterCircle(let from):
                            steps.append(.motion(.quarterCircle(from: from)))
                        case .halfCircle(let from):
                            steps.append(.motion(.halfCircle(from: from)))
                        case .fullCircle(let direction):
                            steps.append(.motion(.fullCircle(direction: direction)))
                        }
                    }
                    motionTokensInserted = true
                }
                let dirConsumed = step.direction != nil && rawDirsSeen > unconsumedCount
                if !dirConsumed, !step.isMergedPrefix, let dir = step.direction {
                    steps.append(.direction(dir, isCharge: step.isCharge))
                }
                if !step.buttons.isEmpty {
                    steps.append(.buttons(step.buttons))
                }
            }

            if !motionTokensInserted {
                for motion in motions {
                    switch motion {
                    case .quarterCircle(let from):
                        steps.append(.motion(.quarterCircle(from: from)))
                    case .halfCircle(let from):
                        steps.append(.motion(.halfCircle(from: from)))
                    case .fullCircle(let direction):
                        steps.append(.motion(.fullCircle(direction: direction)))
                    }
                }
            }
        } else {
            for step in sequence {
                if !step.isMergedPrefix, let dir = step.direction {
                    steps.append(.direction(dir, isCharge: step.isCharge))
                }
                if !step.buttons.isEmpty {
                    steps.append(.buttons(step.buttons))
                }
            }
        }
        // `sequence` is canonical (facing right) for the matcher. Show the
        // physical direction in the input strip when P1 faces left.
        if facingLeft {
            steps = steps.map { step in
                switch step {
                case .direction(let dir, let isCharge): return .direction(dir.mirrored, isCharge: isCharge)
                case .motion(let motion):               return .motion(motion.mirrored)
                case .buttons:                          return step
                }
            }
        }
        if inputSteps != steps {
            inputSteps = steps
        }
        if inputDirections != directions {
            inputDirections = directions
        }
        if inputDirectionCharges != directionCharges {
            inputDirectionCharges = directionCharges
        }
        if inputButtons != buttons {
            inputButtons = buttons
        }

        if lastSequenceLength >= 2 && sequence.isEmpty {
            recordAttempt()
        }
        lastSequenceLength = sequence.count

        // `updateFilteredMoves` runs from three publishers. Record the
        // direction attempt only when the input sequence itself changed,
        // otherwise the same step is counted several times per event.
        if sequence != lastAttemptSequence {
            for dir in directions {
                directionAttemptCounts[dir, default: 0] += 1
            }
            lastAttemptSequence = sequence
        }

        let cacheKey = "\(gameName ?? "")|\(character.id)|\(contentRevision)"
        if cacheKey != cachedMovesKey {
            cachedMoves = collectAllMoves(for: character)
            moveForest.build(with: cachedMoves)
            cachedMoveById = Dictionary(cachedMoves.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            cachedMovesKey = cacheKey
        }

        // A different character has a different move set. Drop the sticky
        // slots so moves of the previous character do not linger.
        if lastSlotCharacterId != character.id {
            lastSlotCharacterId = character.id
            moveSlotOrder.removeAll()
        }

        let allMoves = cachedMoves
        let favoriteIds = Set(storageService.getFavorites(gameName: gameName ?? "", characterName: character.name).map(\.moveId))

        let forestResult = moveForest.evaluate(inputs: sequence, controlGroups: moveListService.currentGameData?.controlGroups ?? [:])
        let inProgress = forestResult.inProgress
        let completedMoves = forestResult.completed
        lastForestCompleted = completedMoves
        lastForestInProgress = inProgress

        if let longest = allMoves.filter({ completedMoves.contains($0.id) }).max(by: { $0.totalSteps < $1.totalSteps }) {
            if matchedMoveName != longest.name {
                matchedMoveName = longest.name
                // Reset only when the input that completed the move is still
                // the current input. A newer sequence must not be cleared.
                matchedMoveResetTask?.cancel()
                let completedSequence = sequence
                matchedMoveResetTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard !Task.isCancelled, let self else { return }
                    guard self.inputStateTracker.inputSequence == completedSequence else { return }
                    self.matchedMoveName = nil
                    self.inputStateTracker.clearSequence()
                }
            }
        } else {
            matchedMoveName = nil
        }

        let matching = filterSuffixContainedMoves(
            allMoves.filter { inProgress[$0.id] != nil },
            inProgress: inProgress
        )
        let matchingIds = Set(matching.map(\.id))
        let previousIndex: [String: Int] = Dictionary(
            moveSlotOrder.enumerated().map { ($0.element, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )

        func rank(_ move: ResolvedMove) -> Int {
            moveRank(move, isFavorite: favoriteIds.contains(move.id), hasInput: !sequence.isEmpty)
        }

        func attemptScore(_ move: ResolvedMove) -> Int {
            (moveAttemptCounts[move.id] ?? 0) * 10 + (moveTryCounts[move.id] ?? 0) * 4
        }

        // The list never empties. Matching moves stay on top. Moves that were
        // already shown stay in the list so the user can see what appeared and
        // try to repeat it. A plain button press or a two-button combination
        // cannot push a real movement out: movements always rank above them.
        var buckets: [[ResolvedMove]] = Array(repeating: [], count: 5)
        for move in allMoves {
            let isMatching = matchingIds.contains(move.id)
            let isSticky = previousIndex[move.id] != nil
            let isMove = isMovement(move)
            let tier: Int
            if isMatching {
                tier = isMove ? 4 : 2
            } else if isSticky {
                tier = isMove ? 3 : 1
            } else {
                tier = 0
            }
            buckets[tier].append(move)
        }

        let limit = maxMovesToShow
        var selected: [ResolvedMove] = []
        var selectedIds = Set<String>()
        for tier in stride(from: 4, through: 1, by: -1) {
            let sorted = buckets[tier].sorted { lhs, rhs in
                let lhsMatched = inProgress[lhs.id]?.matched ?? 0
                let rhsMatched = inProgress[rhs.id]?.matched ?? 0
                if lhsMatched != rhsMatched { return lhsMatched > rhsMatched }
                let lhsAttempts = attemptScore(lhs)
                let rhsAttempts = attemptScore(rhs)
                if lhsAttempts != rhsAttempts { return lhsAttempts > rhsAttempts }
                let lhsRank = rank(lhs)
                let rhsRank = rank(rhs)
                if lhsRank != rhsRank { return lhsRank > rhsRank }
                return (previousIndex[lhs.id] ?? Int.max) < (previousIndex[rhs.id] ?? Int.max)
            }
            for move in sorted {
                selected.append(move)
                selectedIds.insert(move.id)
                if selected.count >= limit { break }
            }
            if selected.count >= limit { break }
        }

        if selected.count < limit {
            let rest = buckets[0]
                .filter { !selectedIds.contains($0.id) }
                .sorted { rank($0) > rank($1) }
            for move in rest {
                selected.append(move)
                if selected.count >= limit { break }
            }
        }

        moveSlotOrder = selected.map(\.id)

        filteredMoves = selected.map { move in
            ResolvedMove(
                id: move.id, name: move.name, categoryLabel: move.categoryLabel,
                notation: move.notation,
                tokens: facingLeft ? move.tokens.map(\.mirrored) : move.tokens,
                hitLevels: move.hitLevels, condition: move.condition,
                parsedSteps: move.parsedSteps, isAir: move.isAir, isCharge: move.isCharge,
                isMotion360: move.isMotion360,
                matchCount: move.matchCount, totalSteps: move.totalSteps,
                matchedStepCount: inProgress[move.id]?.matched ?? 0
            )
        }
    }

    private func collectAllMoves(for character: FightDataCharacter) -> [ResolvedMove] {
        guard let gameName = gameName else { return [] }
        var moves: [ResolvedMove] = []
        let categoryLabels = moveListService.categoryLabels
        let hiddenMoveIds = Set(storageService.getHidden(gameName: gameName, characterName: character.name).map(\.moveId))

        let charSections = sectionsForCharacter(character)
        let disabledSections = Set(charSections.filter { !isSectionEnabled(characterName: character.name, section: $0) })

        for move in character.moves where move.hasInputData {
            if hiddenMoveIds.contains(move.id) { continue }
            if disabledSections.contains(move.category) { continue }
            let resolved: ResolvedMove
            if let overrideEntry = storageService.getOverride(gameName: gameName, characterName: character.name, moveId: move.id),
               let overrideData = overrideEntry.overrideJSON?.data(using: .utf8),
               let overrideMove = try? JSONDecoder().decode(FightDataMove.self, from: overrideData) {
                resolved = resolveMove(overrideMove, categoryLabels: categoryLabels)
            } else {
                resolved = resolveMove(move, categoryLabels: categoryLabels)
            }
            moves.append(resolved)
        }

        if let commonMoves = moveListService.currentGameData?.commonCommands {
            let commonSectionEnabled = !disabledSections.contains(MoveListStorageService.commonSectionKey)
            if commonSectionEnabled {
                let commonHiddenMoveIds = Set(storageService.getHidden(gameName: gameName, characterName: "__common__").map(\.moveId))
                for move in commonMoves where move.hasInputData {
                    if commonHiddenMoveIds.contains(move.id) { continue }
                    let resolved: ResolvedMove
                    if let overrideEntry = storageService.getOverride(gameName: gameName, characterName: "__common__", moveId: move.id),
                       let overrideData = overrideEntry.overrideJSON?.data(using: .utf8),
                       let overrideMove = try? JSONDecoder().decode(FightDataMove.self, from: overrideData) {
                        resolved = resolveMove(overrideMove, categoryLabels: categoryLabels)
                    } else {
                        resolved = resolveMove(move, categoryLabels: categoryLabels)
                    }
                    moves.append(resolved)
                }
            }
        }

        let customEntries = storageService.getCustomMoves(gameName: gameName, characterName: character.name)
        for entry in customEntries {
            guard let data = entry.customMoveJSON?.data(using: .utf8),
                  let move = try? JSONDecoder().decode(FightDataMove.self, from: data) else { continue }
            if disabledSections.contains(move.category) { continue }
            let resolved = resolveMove(move, categoryLabels: categoryLabels)
            moves.append(resolved)
        }

        let commonSectionEnabled = !disabledSections.contains(MoveListStorageService.commonSectionKey)
        if commonSectionEnabled {
            let commonCustomEntries = storageService.getCustomMoves(gameName: gameName, characterName: "__common__")
            for entry in commonCustomEntries {
                guard let data = entry.customMoveJSON?.data(using: .utf8),
                      let move = try? JSONDecoder().decode(FightDataMove.self, from: data) else { continue }
                let resolved = resolveMove(move, categoryLabels: categoryLabels)
                moves.append(resolved)
            }
        }

        return moves
    }

    private func resolveMove(_ move: FightDataMove, categoryLabels: [String: String]) -> ResolvedMove {
        let catLabel = moveListService.resolveCategoryLabel(move.category)
        let parsedSteps = InputParser.parse(move.input ?? "")
        let tokens = buildTokens(for: move)
        let notation = move.input?.replacingOccurrences(of: "_", with: "") ?? ""
        let hl = move.hitLevels.map { HitLevel.parse($0) } ?? []

        let isAir = parsedSteps.first?.first?.isAirStep == true
        let isCharge = parsedSteps.first?.contains(where: { $0.isCharge }) ?? false
        let isMotion360 = detectMotion360(parsedSteps)
        let totalSteps = parsedSteps.first?.count ?? 0

        return ResolvedMove(
            id: move.id, name: move.name ?? move.input ?? "", categoryLabel: catLabel,
            notation: notation, tokens: tokens,
            hitLevels: hl, condition: move.condition,
            parsedSteps: parsedSteps,
            isAir: isAir, isCharge: isCharge, isMotion360: isMotion360,
            matchCount: 0, totalSteps: totalSteps, matchedStepCount: 0
        )
    }

    private func detectMotion360(_ stepSequences: [[ParsedStep]]) -> Bool {
        guard let steps = stepSequences.first else { return false }
        if steps.contains(where: { $0.isMotion360 }) { return true }
        let dirs = steps.compactMap { $0.direction }
        return dirs.contains { ![5].contains($0) } && dirs.count >= 7
    }

    private static func isSuffixContained(_ short: ResolvedMove, of long: ResolvedMove) -> Bool {
        for shortSteps in short.parsedSteps {
            for longSteps in long.parsedSteps {
                guard shortSteps.count < longSteps.count else { continue }
                let suffixStart = longSteps.count - shortSteps.count
                var match = true
                for i in 0..<shortSteps.count {
                    let s = shortSteps[i]
                    let l = longSteps[suffixStart + i]
                    if s.direction != l.direction || s.buttons != l.buttons {
                        match = false
                        break
                    }
                }
                if match { return true }
            }
        }
        return false
    }

    private func filterSuffixContainedMoves(_ moves: [ResolvedMove], inProgress: [String: (matched: Int, total: Int)]) -> [ResolvedMove] {
        var hidden = Set<String>()
        for short in moves {
            for long in moves where long.id != short.id {
                let longMatched = inProgress[long.id]?.matched ?? 0
                guard long.totalSteps > short.totalSteps,
                      longMatched > 0,
                      Self.isSuffixContained(short, of: long) else { continue }
                hidden.insert(short.id)
                break
            }
        }
        return moves.filter { !hidden.contains($0.id) }
    }

    private func buildTokens(for move: FightDataMove) -> [NotationToken] {
        buildTokensFromString(move.input ?? "", hitLevels: move.hitLevels)
    }

    private func buildTokensFromString(_ input: String, hitLevels: String? = nil) -> [NotationToken] {
        let gameData = moveListService.currentGameData
        return MoveNotationRenderer.renderSteps(
            InputParser.parse(input),
            hitLevels: hitLevels.map { HitLevel.parse($0) },
            controls: gameData?.controls ?? [:],
            controlAbbr: moveListService.controlAbbreviations,
            controlGroups: gameData?.controlGroups ?? [:],
            keyLabels: buttonKeyLabels
        )
    }

    private func recordAttempt() {
        for moveId in lastForestCompleted.prefix(3) {
            moveAttemptCounts[moveId, default: 0] += 1
        }
        // A partial motion counts as a try, so the moves the user keeps
        // attempting rise in the list. Only real movements count: a plain
        // button press or a two-button combination is not an attempt.
        for (moveId, progress) in lastForestInProgress {
            guard progress.matched >= 2,
                  !lastForestCompleted.contains(moveId),
                  let move = cachedMoveById[moveId],
                  isMovement(move) else { continue }
            moveTryCounts[moveId, default: 0] += 1
        }
    }

    /// A real movement needs at least three input steps (or a charge/360
    /// motion). A plain two-button command is not a movement.
    private func isMovement(_ move: ResolvedMove) -> Bool {
        move.totalSteps >= 3 || move.isCharge || move.isMotion360
    }

    private func moveRank(_ move: ResolvedMove, isFavorite: Bool, hasInput: Bool) -> Int {
        var rank = 0

        if isFavorite { rank += 100 }

        let attempts = moveAttemptCounts[move.id] ?? 0
        rank += attempts * 10

        let tries = moveTryCounts[move.id] ?? 0
        rank += tries * 4

        if move.totalSteps >= 4 {
            rank += 8
        }

        if let firstDir = move.parsedSteps.first?.first?.direction,
               let startingDir = FightDataDirection(rawValue: firstDir) {
            let dirAttempts = directionAttemptCounts[startingDir] ?? 0
            let totalDirAttempts = directionAttemptCounts.values.reduce(0, +)
            if totalDirAttempts > 0 {
                let dirRatio = Double(dirAttempts) / Double(totalDirAttempts)
                if dirRatio >= 0.3 {
                    rank += 6
                }
            }
        }

        if move.categoryLabel.contains("Super") { rank += 3 }
        if move.categoryLabel.contains("Special") { rank += 2 }
        if move.categoryLabel.contains("Command") { rank += 1 }
        if move.isCharge { rank += 1 }

        return rank
    }

    private func isCommonMoveId(_ moveId: String) -> Bool {
        guard let commonMoves = moveListService.currentGameData?.commonCommands else { return false }
        return commonMoves.contains(where: { $0.id == moveId })
    }
}
