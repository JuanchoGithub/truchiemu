# Genre Drill-Down Filter Implementation Plan

> **Goal:** Allow users to drill down through genre levels (Tier 1 broad → Tier 2 sub-genre → Tier 3 raw) in the genre filter picker, while always being able to select the current level genre itself (which encompasses all descendants).

**Architecture:** Add genre hierarchy derivation to `GenreManager` (using `GameTaxonomy.tier2/tier1`), rewrite `GenrePickerView` with a navigation stack for drill-down, and make `LibraryViewModel` filtering ancestor-aware so selecting a parent genre matches all descendant ROMs.

**Tech Stack:** Swift, SwiftUI, SwiftData, macOS 26+

**Spec:** User request — drill-down genre filter with selectable current-level genre at every level.

## Global Constraints

- No `project.yml` edits needed (files are in existing auto-included directories)
- Must be backward compatible: existing flat filtering behavior unchanged when no drill-down occurs
- `@MainActor ObservableObject` pattern for GenreManager
- All 4 localization JSON files must receive new keys
- `@MainActor` for UI; filter logic runs off-MainActor via `FilterInputs`

## Review Focus

1. Selecting "Action" at Tier 1 matches ROMs in Fighting, Shoot 'em Up, etc. (ancestor-aware filter)
2. Drill depth is limited: Tier 1 → Tier 2 → Tier 3 (raw), no further
3. Current level genre is selectable at every level (encompasses all children)
4. Raw genre level (Tier 3) has no children — leaf only
5. `.custom` and `.raw` grouping modes have no drill-down (flat)

---