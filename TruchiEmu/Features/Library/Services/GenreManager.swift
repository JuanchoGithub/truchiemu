import Foundation
import SwiftUI

@MainActor
final class GenreManager: ObservableObject {
    static let shared = GenreManager()

    private let settingsKey = "genreMappings"
    private let tier2Key = "genreTier2Overrides"
    private let tier1Key = "genreTier1Overrides"
    private let hiddenGenresKey = "hiddenGenreDisplayNames"
    private let groupingKey = "genreGrouping"

    /// Detailed preset: maps raw genre strings to Tier 2 sub-genre display names.
    static var detailedMappings: [String: String] { GenrePresetTables.detailedMappings }

    /// Minimal preset: maps raw genre strings to Tier 1 display names.
    static var minimalMappings: [String: String] { GenrePresetTables.minimalMappings }

    /// Full effective mapping (preset + overrides), kept for backward‑compat consumers.
    @Published private(set) var mappings: [String: String] = [:]
    @Published private(set) var tier2Overrides: [String: String] = [:]
    @Published private(set) var tier1Overrides: [String: String] = [:]
    @Published private(set) var hiddenGenres: Set<String> = []

    @Published var genreGrouping: GenreGrouping = .raw {
        didSet {
            AppSettings.set(groupingKey, value: genreGrouping.rawValue)
        }
    }

    private init() {
        genreGrouping = loadGrouping()
        loadAllMappings()
        loadHiddenGenres()
    }



    /// Separators that indicate a raw genre string contains multiple genres:
    /// comma, slash, pipe, semicolon.
    private static let genreSeparators = CharacterSet(charactersIn: ",/|;")

    /// Splits a raw multi-genre string into individual components.
    func splitGenreString(_ raw: String) -> [String] {
        raw.components(separatedBy: Self.genreSeparators)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Returns display names for a raw genre string.
    /// Splits on separators (`,`, `/`, `|`, `;`) and maps each component.
    /// In minimal mode, chains through detailed mappings first (Tier 3 → Tier 2 → Tier 1).
    /// Uses the preset as fallback; user overrides in `mappings` take precedence.
    func effectiveDisplayNames(for original: String?) -> [String] {
        guard let genre = original, !genre.isEmpty else { return ["Unknown"] }
        let components = splitGenreString(genre)
        if components.isEmpty { return [resolveDisplay(for: genre)] }
        var results: [String] = []
        for comp in components {
            results.append(resolveDisplay(for: comp))
        }
        return results.isEmpty ? [genre] : Array(Set(results)).sorted()
    }

    /// Resolves a single genre component through the mapping chain.
    /// - `.minimal`:  user Tier 2 override → preset detailed → identity (Tier 2 name)
    ///                → user Tier 1 override → preset minimal → identity
    /// - `.detailed`: user Tier 2 override → preset detailed → identity
    /// - `.raw`:      identity
    /// - `.custom`:   same chain as minimal (overrides + presets)
    private func resolveDisplay(for comp: String) -> String {
        switch genreGrouping {
        case .minimal, .custom:
            let tier2 = tier2Overrides[comp] ?? GameTaxonomy.tier2(for: comp)
            return tier1Overrides[tier2] ?? GameTaxonomy.tier1(for: tier2)
        case .detailed:
            return tier2Overrides[comp] ?? GameTaxonomy.tier2(for: comp)
        case .raw:
            return comp
        }
    }

    /// Convenience: flattened string for legacy callers that expect a single display name.
    func effectiveDisplayName(for original: String?) -> String {
        effectiveDisplayNames(for: original).joined(separator: " / ")
    }

    /// Returns the Tier 2 (detailed) display name for a raw genre component.
    /// Considers user overrides first, then preset detailed mappings.
    /// In detailed/raw modes, returns the original as-is.
    func subGenreDisplayName(for original: String) -> String {
        switch genreGrouping {
        case .minimal:
            tier2Overrides[original] ?? GameTaxonomy.tier2(for: original)
        default:
            original
        }
    }

    func getAllDisplayGenres(from roms: [ROM]) -> [String] {
        let names = roms.flatMap { effectiveDisplayNames(for: $0.metadata?.genre) }
        return Array(Set(names)).sorted()
    }

    /// Counts games per display genre for the given ROM subset
    /// (e.g. the system-scoped subset for a system view).
    /// Hidden ROMs are excluded so the count matches what the grid shows.
    func countPerGenre(from roms: [ROM]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for rom in roms where !rom.isHidden {
            for name in effectiveDisplayNames(for: rom.metadata?.genre) {
                counts[name, default: 0] += 1
            }
        }
        return counts
    }

    func getVisibleDisplayGenres(from roms: [ROM]) -> [String] {
        getAllDisplayGenres(from: roms).filter { !hiddenGenres.contains($0) }
    }

    /// Resolves a ROM's effective display genres for filtering.
    func displayGenres(for rom: ROM) -> [String] {
        effectiveDisplayNames(for: rom.metadata?.genre)
    }

    var allMappings: [(original: String, display: String)] {
        var seen: Set<String> = []
        var result: [(String, String)] = []
        for (k, v) in tier2Overrides { result.append((k, v)); seen.insert(k) }
        for (k, v) in tier1Overrides where !seen.contains(k) { result.append((k, v)); seen.insert(k) }
        for (k, v) in GenrePresetTables.detailedMappings where !seen.contains(k) { result.append((k, v)) }
        // Only include minimal preset entries for .minimal mode
        if genreGrouping == .minimal {
            for (k, v) in GenrePresetTables.minimalMappings where !seen.contains(k) { result.append((k, v)) }
        }
        return result
    }

    /// Merges raw genre components into a display group.
    /// In minimal/detailed modes, adds a Tier 2 override.
    /// In custom mode, stores a flat mapping in `mappings`.
    func mergeGenres(from originals: Set<String>, to display: String) {
        if genreGrouping == .custom {
            for original in originals {
                mappings[original] = display
            }
        } else {
            for original in originals {
                tier2Overrides[original] = display
            }
        }
        saveAllMappings()
        objectWillChange.send()
    }

    /// Merges a Tier 2 sub‑group into a different Tier 1 group (minimal mode only).
    func mergeTier2Into(_ tier2Name: String, tier1Name: String) {
        tier1Overrides[tier2Name] = tier1Name
        saveAllMappings()
        objectWillChange.send()
    }

    func removeMapping(for original: String) {
        if genreGrouping == .custom {
            mappings.removeValue(forKey: original)
        } else if tier2Overrides.keys.contains(original) || tier1Overrides.keys.contains(original) {
            // User had an explicit override → remove it (restore preset or identity).
            tier2Overrides.removeValue(forKey: original)
            tier1Overrides.removeValue(forKey: original)
        } else {
            // Genre is grouped purely by a preset → opt out via identity override.
            tier2Overrides[original] = original
        }
        saveAllMappings()
        objectWillChange.send()
    }

    func isHidden(_ displayName: String) -> Bool {
        hiddenGenres.contains(displayName)
    }

    func toggleHidden(_ displayName: String) {
        if hiddenGenres.contains(displayName) {
            hiddenGenres.remove(displayName)
        } else {
            hiddenGenres.insert(displayName)
        }
        saveHiddenGenres()
    }

    var hiddenDisplayNames: [String] {
        hiddenGenres.sorted()
    }

    /// Switches to a grouping mode without clearing user overrides.
    /// Call `resetOverrides()` if the user wants to start fresh.
    func applyGrouping(_ grouping: GenreGrouping) {
        genreGrouping = grouping
        if grouping == .custom {
            // Load the old flat mapping; if none exists, start empty.
            if let loaded: [String: String] = AppSettings.get(settingsKey, type: [String: String].self) {
                mappings = loaded
            } else {
                mappings = [:]
            }
        } else {
            mappings = [:]
        }
        objectWillChange.send()
    }

    /// True only when the user explicitly picked the Custom mode.
    var isCustom: Bool {
        genreGrouping == .custom
    }

    /// True when the user has made overrides while in a preset mode.
    var hasOverrides: Bool {
        !tier2Overrides.isEmpty || !tier1Overrides.isEmpty
    }

    /// Clears all user overrides but keeps the current grouping mode.
    func resetOverrides() {
        tier2Overrides = [:]
        tier1Overrides = [:]
        mappings = [:]
        saveAllMappings()
        objectWillChange.send()
    }

    // MARK: - Persistence

    private func loadGrouping() -> GenreGrouping {
        if let raw: String = AppSettings.get(groupingKey, type: String.self),
           let g = GenreGrouping(rawValue: raw) {
            return g
        }
        return .detailed
    }

    /// Loads all mapping data, with backward compatibility for the old single‑dict format.
    private func loadAllMappings() {
        // Try new two‑dict format first.
        if let t2: [String: String] = AppSettings.get(tier2Key, type: [String: String].self) {
            tier2Overrides = t2
        }
        if let t1: [String: String] = AppSettings.get(tier1Key, type: [String: String].self) {
            tier1Overrides = t1
        }

        // Legacy: load old flat mappings.
        if let old: [String: String] = AppSettings.get(settingsKey, type: [String: String].self) {
            // If new overrides exist, old format is a leftover — ignore it.
            if tier2Overrides.isEmpty && tier1Overrides.isEmpty {
                if genreGrouping == .custom {
                    mappings = old
                }
                // For preset modes, ignore the old preset dump (the presets themselves are the source).
            }
        }

    }

    private func saveAllMappings() {
        AppSettings.set(tier2Key, value: tier2Overrides)
        AppSettings.set(tier1Key, value: tier1Overrides)
    }

    private func loadHiddenGenres() {
        if let loaded: [String] = AppSettings.get(hiddenGenresKey, type: [String].self) {
            hiddenGenres = Set(loaded)
        }
    }

    private func saveHiddenGenres() {
        AppSettings.set(hiddenGenresKey, value: Array(hiddenGenres))
    }
}

// MARK: - Genre Grouping

enum GenreGrouping: String, Codable {
    case minimal
    case detailed
    case raw
    case custom
}

// MARK: - Genre Hierarchy (drill-down support)

/// The three levels of genre resolution used for drill-down filtering.
enum GenreLevel: Int, Codable, CaseIterable, Sendable {
    case tier1 = 1   // Broad groups (minimal): Action, RPG, Sports...
    case tier2 = 2   // Sub-genres (detailed): Fighting, Shoot 'em Up...
    case tier3 = 3   // Raw/original metadata strings
}

extension GenreGrouping {
    /// The `GenreLevel` this grouping displays at the root of the picker.
    var genreLevel: GenreLevel {
        switch self {
        case .minimal: return .tier1
        case .detailed: return .tier2
        case .raw:     return .tier3
        case .custom:  return .tier3  // custom is flat — no children
        }
    }
}

// MARK: - Hierarchy queries

extension GenreManager {
    /// All Tier 1 (broad) genre names present in the given ROMs.
    func tier1Genres(from roms: [ROM]) -> [String] {
        var result: Set<String> = []
        for rom in roms where !rom.isHidden {
            guard let genre = rom.metadata?.genre else { continue }
            for raw in splitGenreString(genre) {
                let tier2 = GameTaxonomy.tier2(for: raw)
                let tier1 = GameTaxonomy.tier1(for: tier2)
                result.insert(tier1)
            }
        }
        return result.sorted()
    }

    /// All Tier 2 (sub-genre) names under the given Tier 1 genre, present in the ROMs.
    func tier2Subgenres(for tier1: String, from roms: [ROM]) -> [String] {
        var result: Set<String> = []
        for rom in roms where !rom.isHidden {
            guard let genre = rom.metadata?.genre else { continue }
            for raw in splitGenreString(genre) {
                let tier2 = GameTaxonomy.tier2(for: raw)
                guard tier2 != raw else { continue }
                if GameTaxonomy.tier1(for: tier2) == tier1 {
                    result.insert(tier2)
                }
            }
        }
        return result.sorted()
    }

    /// All raw (Tier 3) genre names under the given Tier 2 sub-genre, present in the ROMs.
    func tier3RawGenres(for tier2: String, from roms: [ROM]) -> [String] {
        var result: Set<String> = []
        for rom in roms where !rom.isHidden {
            guard let genre = rom.metadata?.genre else { continue }
            for raw in splitGenreString(genre) {
                if GameTaxonomy.tier2(for: raw) == tier2 {
                    result.insert(raw)
                }
            }
        }
        return result.sorted()
    }

    /// Count of ROMs belonging to a Tier 1 genre (including all descendants).
    func countTier1(_ name: String, from roms: [ROM]) -> Int {
        roms.reduce(0) { count, rom in
            guard !rom.isHidden, let genre = rom.metadata?.genre else { return count }
            var matched = false
            for raw in splitGenreString(genre) {
                let tier2 = GameTaxonomy.tier2(for: raw)
                if GameTaxonomy.tier1(for: tier2) == name {
                    matched = true
                    break
                }
            }
            return count + (matched ? 1 : 0)
        }
    }

    /// Count of ROMs belonging to a Tier 2 sub-genre (including all raw descendants).
    func countTier2(_ name: String, from roms: [ROM]) -> Int {
        roms.reduce(0) { count, rom in
            guard !rom.isHidden, let genre = rom.metadata?.genre else { return count }
            var matched = false
            for raw in splitGenreString(genre) {
                if GameTaxonomy.tier2(for: raw) == name {
                    matched = true
                    break
                }
            }
            return count + (matched ? 1 : 0)
        }
    }

    /// Count of ROMs with the given raw genre.
    func countRaw(_ name: String, from roms: [ROM]) -> Int {
        roms.reduce(0) { count, rom in
            guard !rom.isHidden, let genre = rom.metadata?.genre else { return count }
            return count + (splitGenreString(genre).contains(name) ? 1 : 0)
        }
    }

    /// Returns rom counts per genre name at the given level, for every name in
    /// `candidates`. Single pass through roms — far faster than calling the
    /// per-name `count*` methods once per genre.
    func counts(for candidates: [String], at level: GenreLevel, from roms: [ROM]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for c in candidates { counts[c] = 0 }
        for rom in roms where !rom.isHidden {
            guard let genre = rom.metadata?.genre else { continue }
            for raw in splitGenreString(genre) {
                switch level {
                case .tier1:
                    let tier2 = GameTaxonomy.tier2(for: raw)
                    let tier1 = GameTaxonomy.tier1(for: tier2)
                    if counts[tier1] != nil { counts[tier1, default: 0] += 1 }
                case .tier2:
                    let tier2 = GameTaxonomy.tier2(for: raw)
                    if counts[tier2] != nil { counts[tier2, default: 0] += 1 }
                case .tier3:
                    if counts[raw] != nil { counts[raw, default: 0] += 1 }
                }
            }
        }
        return counts
    }

    /// All genres in the hierarchy path from a raw genre, from specific to broad.
    /// Result is `[raw, tier2?, tier1?]` with nils omitted. Unknown genres return `[raw]`.
    /// Used for ancestor-aware filtering: selecting a parent genre matches all descendants.
    func hierarchyAncestors(for raw: String) -> [String] {
        var path: [String] = [raw]
        let tier2 = GameTaxonomy.tier2(for: raw)
        if tier2 != raw {
            path.append(tier2)
            let tier1 = GameTaxonomy.tier1(for: tier2)
            if tier1 != tier2 {
                path.append(tier1)
            }
        } else {
            let tier1 = GameTaxonomy.tier1(for: raw)
            if tier1 != raw {
                path.append(tier1)
            }
        }
        return path
    }
}
