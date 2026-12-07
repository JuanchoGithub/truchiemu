import Foundation

// MARK: - Library Availability Index

/// Read-only lookups for the content-availability filter pills (move lists,
/// facing rules and adventure guides).
///
/// The library filter pipeline runs on a detached task (see
/// `LibraryViewModel.computeFilteredAndSorted`), so the @MainActor services
/// that own the same JSON files (`MoveListService`, `FacingRuleStore`,
/// `AdventureGuideMappingStore`) cannot be used here. This index loads the
/// bundled files once and only reads them afterwards.
///
/// Loading is lock-protected. The guide match cache is lock-protected too,
/// because the loose title matching is expensive and repeated filter passes
/// reuse it.
final class LibraryAvailabilityIndex: @unchecked Sendable {
    static let shared = LibraryAvailabilityIndex()

    /// Same system IDs `MoveListService` treats as arcade.
    private static let arcadeSystemIDs: Set<String> = [
        "mame", "fba", "fbneo", "arcade", "mame078", "mame2010", "mame2016"
    ]

    private let lock = NSLock()
    private var isLoaded = false

    private var moveListRomIDs: Set<String> = []
    private var moveListNames: Set<String> = []

    private var facingArcadeKeys: Set<String> = []
    private var facingConsoleKeys: Set<String> = []

    private var guideExactTitles: Set<String> = []
    private var guideTitlePrefixes: [String] = []
    private var guideMatchCache: [String: Bool] = [:]

    private init() {}

    // MARK: - Queries

    /// True when the game has bundled move-list data. Uses the same keys as
    /// `MoveListService.loadGameData`: MAME short names for arcade systems,
    /// normalized display names for everything else.
    func hasMoveList(_ rom: ROM) -> Bool {
        loadIfNeeded()
        let systemID = (rom.systemID ?? "").lowercased()
        if Self.arcadeSystemIDs.contains(systemID) {
            let shortName = rom.shortNameForMAME.lowercased()
            if !shortName.isEmpty && moveListRomIDs.contains(shortName) { return true }
            let fileName = rom.filenameWithoutExtension.lowercased()
            return !fileName.isEmpty && moveListRomIDs.contains(fileName)
        }
        let key = GameNameFormatter.normalizedComparisonKey(rom.displayName)
        return !key.isEmpty && moveListNames.contains(key)
    }

    /// True when `facing_index.json` has a rule for the game. Clones inherit
    /// the rule of their parent driver, like `FacingRuleStore`.
    func hasFacingRule(_ rom: ROM) -> Bool {
        loadIfNeeded()
        let systemID = (rom.systemID ?? "").lowercased()
        if Self.arcadeSystemIDs.contains(systemID) {
            var key = rom.shortNameForMAME.lowercased()
            for _ in 0..<3 {
                guard !key.isEmpty else { return false }
                if facingArcadeKeys.contains(key) { return true }
                guard let parent = cloneParent(of: key) else { return false }
                key = parent
            }
            return false
        }
        let key = rom.filenameWithoutExtension.lowercased()
        return !key.isEmpty && facingConsoleKeys.contains(key)
    }

    /// True when `AdventureGuideMapping.json` covers the game title. Matches an
    /// exact normalized title, or a mapping title followed by more words
    /// (region tags, subtitles). A bare substring match would match too much:
    /// e.g. the title "AGON" is inside "dragon ball z".
    func hasAdventureGuide(_ rom: ROM) -> Bool {
        loadIfNeeded()
        let key = AdventureGuideMappingStore.normalizedTitleKey(rom.displayName)
        guard !key.isEmpty else { return false }

        lock.lock()
        if let cached = guideMatchCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        var matched = guideExactTitles.contains(key)
        if !matched {
            matched = guideTitlePrefixes.contains { key.hasPrefix($0) }
        }

        lock.lock()
        guideMatchCache[key] = matched
        lock.unlock()
        return matched
    }

    // MARK: - Loading

    private func loadIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        guard !isLoaded else { return }
        isLoaded = true
        loadMoveListIndex()
        loadFacingIndex()
        loadGuideTitles()
    }

    private func loadMoveListIndex() {
        guard let url = Bundle.main.url(forResource: "fightdata_index", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let index = try? JSONDecoder().decode(FightDataIndex.self, from: data) else { return }
        for entry in index.games {
            for romID in entry.romIds {
                moveListRomIDs.insert(romID.lowercased())
            }
            moveListNames.insert(entry.normalizedName)
            for alias in entry.aliases {
                moveListNames.insert(GameNameFormatter.normalizedComparisonKey(alias))
            }
        }
    }

    private func loadFacingIndex() {
        guard let url = Bundle.main.url(forResource: "facing_index", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let index = try? JSONDecoder().decode(FacingIndex.self, from: data) else { return }
        facingArcadeKeys = Set(index.arcade.keys.map { $0.lowercased() })
        facingConsoleKeys = Set((index.console ?? [:]).keys.map { $0.lowercased() })
    }

    private func loadGuideTitles() {
        guard let url = Bundle.main.url(forResource: "AdventureGuideMapping", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let mappings = try? JSONDecoder().decode([AdventureGuideMapping].self, from: data) else { return }
        var titles: Set<String> = []
        for mapping in mappings {
            titles.insert(AdventureGuideMappingStore.normalizedTitleKey(mapping.uhsTitle))
            for alt in mapping.altTitles {
                titles.insert(AdventureGuideMappingStore.normalizedTitleKey(alt))
            }
        }
        titles.remove("")
        guideExactTitles = titles
        // Pre-joined prefixes: a ROM title that continues with another word
        // (region tag, subtitle) still belongs to the mapping entry.
        guideTitlePrefixes = titles.map { $0 + " " }
    }

    private func cloneParent(of shortName: String) -> String? {
        guard let deps = MAMEUnifiedService.shared.lookup(shortName: shortName)?.coreDeps else {
            return nil
        }
        for dep in deps.values {
            if let parent = dep.cloneOf?.lowercased(), !parent.isEmpty, parent != shortName {
                return parent
            }
        }
        return nil
    }
}
