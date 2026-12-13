# TV Mode Search Keyboard Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add controller text search to TV Mode. SELECT opens TV settings. Y opens search on browse pages. The QWERTY keyboard disables letters that cannot match a game.

**Architecture:** A pure search engine matches query words to consecutive title words. A separate observable search model owns the query, keyboard focus, and matching results. A TV search view presents the query, matching games, and the keyboard. Its gamepad context has priority above the browse context.

**Tech Stack:** Swift 5, SwiftUI, AppKit, GameController, XcodeGen, Swift Testing.

**Spec:** User request from 2026-12-12: TV Mode button changes and predictive QWERTY search.

## Global Constraints

- SELECT opens the TV settings sheet in every TV Mode page.
- Y opens search on row 1 and row 2. Y keeps the play-from-start action on the detail page.
- Search uses only the games in the current row 1 collection.
- The keyboard shows QWERTY letters, SPACE, DELETE, and CLEAR.
- A letter is enabled only when at least one current collection game can match the query with that letter.
- After a trailing space, the enabled letters are the initials of words immediately after a matching title word.
- Do not change the version number during development.
- Do not overwrite unrelated uncommitted changes.

## Review Focus

- A multiword query must match consecutive title words after the first matching word.
- A trailing space must not match a title that has no following word.
- Disabled keyboard letters must be skipped by D-pad navigation.
- The selected collection must change the available letters and results.
- Existing detail-page Y behavior must remain unchanged.

---

### Task 1: Search Engine

**Files:**
- Create: `TruchiEmu/Features/TVMode/Models/TVModeSearchEngine.swift`
- Create: `TruchiEmuTests/TVModeSearchEngineTests.swift`
- Modify: `project.yml`

**Interfaces:**
- Produces: `TVModeSearchEngine.matches(title:query:) -> Bool`
- Produces: `TVModeSearchEngine.enabledLetters(titles:query:) -> Set<Character>`
- Produces: `TVModeSearchEngine.canAppendSpace(titles:query:) -> Bool`

- [ ] **Step 1: Write failing engine tests**

Cover `MORTAL`, `MORDAGO`, `MORTAL KOMBAT`, and `The Adventures of MORIA Casan`. Test that `MOR` enables `T` and `D`, `MOR ` enables `K` and `C`, and a query without a following word does not match.

- [ ] **Step 2: Run the tests and verify that they fail**

Run: `xcodebuild -project TruchiEmu.xcodeproj -scheme TruchiEmuTests -destination 'platform=macOS' test`

Expected: FAIL because `TVModeSearchEngine` does not exist.

- [ ] **Step 3: Implement the pure matching engine**

Normalize title words and query terms. Match the first term at any title word. Match later terms against the following consecutive title words. Require a following word after a trailing space. Return possible next letters from the current word or from the word after it.

- [ ] **Step 4: Run the tests and verify that they pass**

Run the command from Step 2.

Expected: PASS.

### Task 2: Search Model and Gamepad Context

**Files:**
- Create: `TruchiEmu/Features/TVMode/Models/TVModeSearchModel.swift`

**Interfaces:**
- Consumes: `TVModeSearchEngine`
- Produces: `TVModeSearchModel` with `query`, `results`, `enabledLetters`, `focusedKey`, and keyboard movement methods.
- Produces: `TVModeSearchNavContext` with priority 90.

- [ ] **Step 1: Implement query and result state**

Store the current collection ROMs. Publish the query. Filter results with `TVModeSearchEngine.matches`. Keep the selected result valid when the query changes.

- [ ] **Step 2: Implement keyboard navigation**

Use three QWERTY rows and a special row. Skip disabled letters. Move focus to an enabled key when the current key becomes disabled.

- [ ] **Step 3: Implement gamepad actions**

Map D-pad to keyboard and result navigation. Map A to type a key or open the selected result. Map B to delete one character. Map Y to close search. Map SELECT to open settings. Map L1 and R1 to switch between the keyboard and results.

### Task 3: Search View

**Files:**
- Create: `TruchiEmu/Features/TVMode/Views/TVModeSearchView.swift`
- Create: `TruchiEmu/Features/TVMode/Views/TVModeSearchKeyboardView.swift`

**Interfaces:**
- Consumes: `TVModeSearchModel`
- Produces: `TVModeSearchView(model:onOpenResult:onDismiss:onOpenSettings:)`

- [ ] **Step 1: Build the search panel**

Show the query, result count, matching game tiles, and the keyboard. Use `TVModePalette` and `AppColors` only.

- [ ] **Step 2: Build the keyboard**

Show each letter as a key. Disable unavailable letters with reduced contrast. Show SPACE, DELETE, and CLEAR as special keys.

- [ ] **Step 3: Add physical keyboard input**

Extend the TV key monitor so letters, space, and backspace reach the active search context.

### Task 4: TV Mode Integration

**Files:**
- Modify: `TruchiEmu/Features/TVMode/Views/TVModeView.swift`
- Modify: `TruchiEmu/Features/TVMode/Models/TVModeViewModel.swift`
- Modify: `TruchiEmu/Features/TVMode/Views/TVModeHeroPanel.swift`
- Modify: `TruchiEmu/Features/TVMode/Views/TVModeGameDetailView.swift`
- Modify: `TruchiEmu/Features/TVMode/Views/TVModeSettingsView.swift`

**Interfaces:**
- Consumes: `TVModeSearchView`
- Produces: `TVModeViewModel.focusGame(_:)`

- [ ] **Step 1: Add the search overlay**

Show it above the browse layer. Pass `viewModel.games` as the current collection. Open a selected result on the detail page.

- [ ] **Step 2: Change the button actions**

Map SELECT to the TV settings sheet. Map Y to search on row 1 and row 2. Keep Y as play from start on the detail page.

- [ ] **Step 3: Update the hints**

Show Y as Search and SELECT as Settings on browse pages. Show SELECT as Settings on the detail page. Keep the existing Y play-from-start hint.

### Task 5: Localization and Verification

**Files:**
- Modify: `TruchiEmu/Resources/Translations/en.json`
- Modify: `TruchiEmu/Resources/Translations/es.json`
- Modify: `TruchiEmu/Resources/Translations/pt.json`
- Modify: `TruchiEmu/Resources/Translations/ja.json`

- [ ] **Step 1: Add all translation keys**

Add the same keys to all four files. Translate the English values.

- [ ] **Step 2: Regenerate the project**

Run: `xcodegen generate`

Expected: The new TV Mode source files and the test target are in the project.

- [ ] **Step 3: Run the tests**

Run: `xcodebuild -project TruchiEmu.xcodeproj -scheme TruchiEmuTests -destination 'platform=macOS' test`

Expected: PASS.

- [ ] **Step 4: Build the app**

Run: `xcodebuild -project TruchiEmu.xcodeproj -scheme TruchiEmu -configuration Debug build`

Expected: BUILD SUCCEEDED.
