import Foundation
import Combine

/// One key in the TV Mode on-screen keyboard.
enum TVModeSearchKey: Hashable, Identifiable {
    case letter(Character)
    case space
    case delete
    case clear

    var id: String {
        switch self {
        case .letter(let character): return "letter-\(character)"
        case .space: return "space"
        case .delete: return "delete"
        case .clear: return "clear"
        }
    }

    var isLetter: Bool {
        if case .letter = self { return true }
        return false
    }
}

/// Focus area inside the TV Mode search overlay.
enum TVModeSearchFocusZone: Equatable {
    case keyboard
    case results
}

/// Owns the query, results, and keyboard focus for TV Mode search.
@MainActor
final class TVModeSearchModel: ObservableObject {
    enum Direction {
        case up
        case down
        case left
        case right
    }

    @Published private(set) var query: String = ""
    @Published private(set) var results: [ROM] = []
    @Published private(set) var enabledLetters: Set<Character> = []
    @Published private(set) var canAppendSpace: Bool = false
    @Published private(set) var focusedKey: TVModeSearchKey = .letter("Q")
    @Published private(set) var focusZone: TVModeSearchFocusZone = .keyboard
    @Published private(set) var selectedResultIndex: Int = 0

    private var roms: [ROM]

    private var titles: [String]

    init(roms: [ROM]) {
        self.roms = roms
        self.titles = roms.map(\.displayName)
        updateResults()
    }

    /// Replaces the collection that the search can match. The current query
    /// stays active so the user can reopen search without losing their text.
    func setRoms(_ roms: [ROM]) {
        self.roms = roms
        titles = roms.map(\.displayName)
        updateResults()
    }

    var selectedResult: ROM? {
        results.indices.contains(selectedResultIndex) ? results[selectedResultIndex] : nil
    }

    func append(character: Character) {
        let uppercased = character.uppercased()
        guard uppercased.count == 1,
              let uppercase = uppercased.first,
              enabledLetters.contains(uppercase) else { return }
        setQuery(query + String(uppercase))
    }

    func appendSpace() {
        guard canAppendSpace else { return }
        setQuery(query + " ")
    }

    func deleteBackward() {
        guard !query.isEmpty else { return }
        setQuery(String(query.dropLast()))
    }

    func clear() {
        guard !query.isEmpty else { return }
        setQuery("")
    }

    /// Handles B / Escape during search.
    ///
    /// The first press clears the query. The next press hides the search
    /// controls.
    /// - Returns: `true` when the search controls should hide.
    func handleCancel() -> Bool {
        guard !query.isEmpty else { return true }

        clear()
        return false
    }

    func activateFocusedKey() {
        activate(focusedKey)
    }

    func activate(_ key: TVModeSearchKey) {
        guard isEnabled(key) else { return }
        focusedKey = key

        switch key {
        case .letter(let character): append(character: character)
        case .space: appendSpace()
        case .delete: deleteBackward()
        case .clear: clear()
        }
    }

    func isEnabled(_ key: TVModeSearchKey) -> Bool {
        switch key {
        case .letter(let character):
            let uppercased = character.uppercased()
            guard uppercased.count == 1, let uppercase = uppercased.first else { return false }
            return enabledLetters.contains(uppercase)
        case .space:
            return canAppendSpace
        case .delete, .clear:
            return !query.isEmpty
        }
    }

    func moveFocus(_ direction: Direction) {
        switch focusZone {
        case .keyboard:
            moveKeyboardFocus(direction)
        case .results:
            switch direction {
            case .left: selectResult(offset: -1)
            case .right: selectResult(offset: 1)
            case .up, .down: focusKeyboard()
            }
        }
    }

    func focusKeyboard() {
        focusZone = .keyboard
        ensureFocusedKeyIsEnabled()
    }

    func focusResults() {
        guard !results.isEmpty else {
            focusKeyboard()
            return
        }
        focusZone = .results
    }

    func selectResult(offset: Int) {
        guard !results.isEmpty else { return }
        let newIndex = min(max(selectedResultIndex + offset, 0), results.count - 1)
        guard newIndex != selectedResultIndex else { return }
        selectedResultIndex = newIndex
        TVModeSoundPlayer.shared.play(.moveGame)
    }

    func selectResult(at index: Int) {
        guard results.indices.contains(index) else { return }
        selectedResultIndex = index
    }

    // MARK: - Keyboard layout

    static let keyboardRows: [[TVModeSearchKey]] = [
        "QWERTYUIOP".map { .letter($0) },
        "ASDFGHJKL".map { .letter($0) },
        "ZXCVBNM".map { .letter($0) },
        [.space, .delete, .clear]
    ]

    // MARK: - State updates

    private func setQuery(_ newQuery: String) {
        query = newQuery
        updateResults()
    }

    private func updateResults() {
        let selectedID = selectedResult?.id
        results = roms.filter { TVModeSearchEngine.matches(title: $0.displayName, query: query) }
        enabledLetters = TVModeSearchEngine.enabledLetters(titles: titles, query: query)
        canAppendSpace = TVModeSearchEngine.canAppendSpace(titles: titles, query: query)
        if let selectedID, let index = results.firstIndex(where: { $0.id == selectedID }) {
            selectedResultIndex = index
        } else {
            selectedResultIndex = 0
        }
        ensureFocusedKeyIsEnabled()
    }

    private func ensureFocusedKeyIsEnabled() {
        if isEnabled(focusedKey) { return }

        for row in Self.keyboardRows {
            if let replacement = row.first(where: { isEnabled($0) }) {
                focusedKey = replacement
                return
            }
        }
    }

    private func moveKeyboardFocus(_ direction: Direction) {
        guard let currentPosition = position(of: focusedKey) else { return }

        switch direction {
        case .left, .right:
            let row = Self.keyboardRows[currentPosition.row]
            let step = direction == .left ? -1 : 1
            var column = currentPosition.column + step
            while row.indices.contains(column) {
                let candidate = row[column]
                if isEnabled(candidate) {
                    focusedKey = candidate
                    return
                }
                column += step
            }
        case .up, .down:
            let rowStep = direction == .up ? -1 : 1
            var targetRow = currentPosition.row + rowStep

            while Self.keyboardRows.indices.contains(targetRow) {
                let candidates = Self.keyboardRows[targetRow].enumerated().filter { isEnabled($0.element) }
                if let nearest = candidates.min(by: {
                    let leftDistance = abs($0.offset - currentPosition.column)
                    let rightDistance = abs($1.offset - currentPosition.column)
                    if leftDistance == rightDistance {
                        return $0.offset < $1.offset
                    }
                    return leftDistance < rightDistance
                }) {
                    focusedKey = nearest.element
                    return
                }
                targetRow += rowStep
            }
        }
    }

    private func position(of key: TVModeSearchKey) -> (row: Int, column: Int)? {
        for (rowIndex, row) in Self.keyboardRows.enumerated() {
            if let column = row.firstIndex(of: key) {
                return (rowIndex, column)
            }
        }
        return nil
    }
}
