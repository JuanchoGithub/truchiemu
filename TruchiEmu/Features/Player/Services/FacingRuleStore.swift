import Foundation

/// What the move list can do about player positioning for the running game.
enum FacingSupport: Equatable {
    /// The game has a rule and the active core exposes compatible RAM.
    case available
    /// The game has a rule, but the active core cannot read it.
    case needsFBNeo(installed: Bool)
    /// The game has a console rule verified on another core. `core` is the
    /// short core name to show in the notice.
    case needsCore(String)
    /// The game has no rule yet.
    case unavailable
}

/// Loads `Resources/FightData/facing_index.json` and resolves the facing rule
/// for a ROM. Arcade entries are keyed by MAME short name; console entries are
/// keyed by file name without extension.
@MainActor
final class FacingRuleStore {
    static let shared = FacingRuleStore()

    /// The core that the extracted rules were verified against.
    static let facingCoreID = "fbneo_libretro"

    /// True when the core exposes the same RAM layout as the one the rule
    /// was verified against. Arcade rules require FBNeo. A console rule
    /// names its core in `verifiedCore`.
    static func coreSupportsFacing(_ coreID: String, for rules: FacingGameRules?) -> Bool {
        let normalized = normalizedCoreID(coreID)
        guard let verified = rules?.verifiedCore, !verified.isEmpty else {
            return normalized == normalizedCoreID(facingCoreID)
        }
        return normalized == normalizedCoreID(verified)
    }

    /// Short core name for a notice, without the `_libretro` suffix.
    static func shortCoreName(_ coreID: String) -> String {
        normalizedCoreID(coreID)
    }

    private static func normalizedCoreID(_ coreID: String) -> String {
        coreID.lowercased().replacingOccurrences(of: "_libretro", with: "")
    }

    private var index: FacingIndex?
    private var didLoad = false

    private static let arcadeSystemIDs: Set<String> = [
        "mame", "fba", "fbneo", "arcade", "mame078", "mame2010", "mame2016"
    ]

    func rules(for rom: ROM) -> FacingGameRules? {
        loadIfNeeded()
        guard let index else { return nil }

        let systemID = (rom.systemID ?? "").lowercased()
        if Self.arcadeSystemIDs.contains(systemID) {
            return arcadeRules(forShortName: rom.shortNameForMAME)
        }

        guard let key = Self.consoleKey(for: rom), !key.isEmpty else { return nil }
        return index.console?[key]
    }

    /// File stem of a console ROM, lowercased. `filenameWithoutExtension`
    /// keeps extensions such as `.smc` on direct files, so use the path
    /// instead of the cached field.
    private static func consoleKey(for rom: ROM) -> String? {
        if let inner = rom.innerROMPath, !inner.isEmpty {
            return URL(fileURLWithPath: inner).deletingPathExtension().lastPathComponent.lowercased()
        }
        return rom.path.deletingPathExtension().lastPathComponent.lowercased()
    }

    /// True when a facing rule exists for the MAME short name. Used by the
    /// settings game list to filter position-compatible games.
    func hasRule(forShortName shortName: String) -> Bool {
        arcadeRules(forShortName: shortName) != nil
    }

    private func arcadeRules(forShortName shortName: String) -> FacingGameRules? {
        loadIfNeeded()
        guard let index else { return nil }
        var key = shortName.lowercased()
        // Clones share the driver and the RAM layout of their parent, so a
        // parent rule applies to a clone without its own entry.
        for _ in 0..<3 {
            guard !key.isEmpty else { return nil }
            if let rules = index.arcade[key] { return rules }
            guard let parent = cloneParent(of: key) else { return nil }
            key = parent
        }
        return nil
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

    private func loadIfNeeded() {
        guard !didLoad else { return }
        didLoad = true
        guard let url = Bundle.main.url(forResource: "facing_index", withExtension: "json"),
              let data = try? Data(contentsOf: url) else {
            #if LOG_DEBUG
            LoggerService.debug(category: "Facing", "facing_index.json not found in bundle")
            #endif
            return
        }
        do {
            index = try JSONDecoder().decode(FacingIndex.self, from: data)
        } catch {
            LoggerService.warning(category: "Facing", "Failed to decode facing_index.json: \(error)")
        }
    }
}
