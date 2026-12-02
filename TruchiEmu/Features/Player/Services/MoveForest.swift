import Foundation

class MoveTreeNode {
    let step: ParsedStep
    var children: [MoveTreeNode] = []
    /// moveId -> (parsed steps completed at this node, parsed step count)
    var passingMoves: [String: (completed: Int, total: Int)] = [:]
    var terminalMoves: [String: Int] = [:]

    init(step: ParsedStep) {
        self.step = step
    }
}

class MoveForest {
    private var roots: [MoveTreeNode] = []

    func build(with moves: [ResolvedMove]) {
        roots.removeAll()
        for move in moves {
            for steps in move.parsedSteps {
                guard !steps.isEmpty else { continue }
                insert(steps: steps, moveId: move.id, totalSteps: move.totalSteps)
            }
        }
    }

    private func splitStep(_ step: ParsedStep) -> [ParsedStep] {
        guard step.direction != nil, !step.buttons.isEmpty else { return [step] }

        let dirStep = ParsedStep(
            direction: step.direction,
            buttons: [],
            isCharge: step.isCharge,
            isHold: false,
            isRelease: step.isRelease,
            isRapid: false,
            isAirStep: step.isAirStep,
            isMotion360: step.isMotion360,
            isCloseRange: step.isCloseRange
        )

        let btnStep = ParsedStep(
            direction: nil,
            buttons: step.buttons,
            isCharge: false,
            isHold: step.isHold,
            isRelease: false,
            isRapid: step.isRapid,
            isAirStep: false,
            isMotion360: false,
            isCloseRange: false
        )

        return [dirStep, btnStep]
    }

    private func insert(steps: [ParsedStep], moveId: String, totalSteps: Int) {
        var current: MoveTreeNode?

        for (stepIndex, step) in steps.enumerated() {
            let subSteps = splitStep(step)
            for (subIndex, subStep) in subSteps.enumerated() {
                if current == nil {
                    if let existing = roots.first(where: { $0.step == subStep }) {
                        current = existing
                    } else {
                        let node = MoveTreeNode(step: subStep)
                        roots.append(node)
                        current = node
                    }
                } else {
                    if let child = current?.children.first(where: { $0.step == subStep }) {
                        current = child
                    } else {
                        let node = MoveTreeNode(step: subStep)
                        current?.children.append(node)
                        current = node
                    }
                }
                // A direction+button step is stored as two nodes. Only the
                // last node completes that parsed step.
                let completed = stepIndex + (subIndex == subSteps.count - 1 ? 1 : 0)
                let previous = current?.passingMoves[moveId]?.completed ?? 0
                current?.passingMoves[moveId] = (max(previous, completed), totalSteps)
            }
        }

        current?.terminalMoves[moveId] = totalSteps
    }

    func evaluate(
        inputs: [InputSequenceStep],
        controlGroups: [String: [String]]
    ) -> (inProgress: [String: (matched: Int, total: Int)], completed: [String]) {
        guard !inputs.isEmpty, !roots.isEmpty else { return ([:], []) }

        var inProgress: [String: (matched: Int, total: Int)] = [:]
        var completed: [String] = []
        var seenCompleted = Set<String>()

        for startPos in 0..<inputs.count {
            var visited: [MoveTreeNode] = []
            var frontier: [MoveTreeNode] = []
            var seen = Set<ObjectIdentifier>()

            for root in roots where stepMatches(input: inputs[startPos], step: root.step, controlGroups: controlGroups) {
                push(root, into: &frontier, seen: &seen)
                appendButtonChild(of: root, input: inputs[startPos], controlGroups: controlGroups, into: &frontier, seen: &seen)
            }
            visited.append(contentsOf: frontier)

            for offset in 1..<(inputs.count - startPos) {
                guard !frontier.isEmpty else { break }
                let userStep = inputs[startPos + offset]
                var next: [MoveTreeNode] = []
                var nextSeen = Set<ObjectIdentifier>()

                for node in frontier {
                    for child in node.children where stepMatches(input: userStep, step: child.step, controlGroups: controlGroups) {
                        push(child, into: &next, seen: &nextSeen)
                        appendButtonChild(of: child, input: userStep, controlGroups: controlGroups, into: &next, seen: &nextSeen)
                    }
                }

                guard !next.isEmpty else { break }
                visited.append(contentsOf: next)
                frontier = next
            }

            for node in visited {
                recordMoves(at: node, inProgress: &inProgress)
                // A shorter move can end in the middle of a longer path.
                // Check every node, not only the final one.
                checkTerminal(at: node, completed: &completed, seenCompleted: &seenCompleted)
            }
        }

        return (inProgress, completed)
    }

    private func push(_ node: MoveTreeNode, into frontier: inout [MoveTreeNode], seen: inout Set<ObjectIdentifier>) {
        if seen.insert(ObjectIdentifier(node)).inserted {
            frontier.append(node)
        }
    }

    /// A move step that carries a direction and a button is stored as two
    /// nodes (direction, then button). The input tracker reports that input as
    /// one step, so let the same step also satisfy the button-only child.
    private func appendButtonChild(
        of node: MoveTreeNode,
        input: InputSequenceStep,
        controlGroups: [String: [String]],
        into frontier: inout [MoveTreeNode],
        seen: inout Set<ObjectIdentifier>
    ) {
        guard node.step.direction != nil, node.step.buttons.isEmpty, !input.buttons.isEmpty else { return }
        for child in node.children where child.step.direction == nil && !child.step.buttons.isEmpty
            && stepMatches(input: input, step: child.step, controlGroups: controlGroups) {
            push(child, into: &frontier, seen: &seen)
        }
    }

    private func recordMoves(at node: MoveTreeNode, inProgress: inout [String: (matched: Int, total: Int)]) {
        for (moveId, progress) in node.passingMoves {
            let current = inProgress[moveId]?.matched ?? 0
            let matched = min(progress.completed, progress.total)
            if matched > current {
                inProgress[moveId] = (matched, progress.total)
            }
        }
    }

    private func checkTerminal(at node: MoveTreeNode, completed: inout [String], seenCompleted: inout Set<String>) {
        for (moveId, _) in node.terminalMoves {
            if !seenCompleted.contains(moveId) {
                completed.append(moveId)
                seenCompleted.insert(moveId)
            }
        }
    }

    private func stepMatches(input: InputSequenceStep, step: ParsedStep, controlGroups: [String: [String]]) -> Bool {
        let needsDir = step.direction != nil
        let needsBtns = !step.buttons.isEmpty

        if needsDir {
            guard let userDir = input.direction,
                  let moveDirVal = step.direction,
                  let _ = FightDataDirection(rawValue: moveDirVal) else {
                return false
            }
            if stepDirectionMatches(userDir, moveDirVal) != true {
                return false
            }
        }

        if needsBtns {
            guard !input.buttons.isEmpty else { return false }
            if !buttonSetsMatch(userBtns: input.buttons, moveBtns: step.buttons, controlGroups: controlGroups) {
                return false
            }
        }

        if step.isCharge && !input.isCharge {
            return false
        }

        return true
    }

    private func stepDirectionMatches(_ userDir: FightDataDirection, _ moveDirVal: Int) -> Bool {
        FightDataDirection(rawValue: moveDirVal) == userDir
    }

    private func buttonSetsMatch(userBtns: Set<String>, moveBtns: [String], controlGroups: [String: [String]]) -> Bool {
        let userNormalized = Set(userBtns.map { normalizeFightDataKey($0) })

        // Every button of a step is part of the input. A control group key
        // stands for any one of its members.
        for moveKey in moveBtns {
            let moveNorm = normalizeFightDataKey(moveKey)
            if userNormalized.contains(moveNorm) {
                continue
            }
            if let members = controlGroups[moveKey] {
                let memberNorms = Set(members.map { normalizeFightDataKey($0) })
                if !userNormalized.isDisjoint(with: memberNorms) {
                    continue
                }
            }
            return false
        }

        return true
    }

    private func normalizeFightDataKey(_ key: String) -> String {
        key.lowercased().replacingOccurrences(of: "^", with: "")
    }
}
