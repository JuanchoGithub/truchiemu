# RetroAchievements List Refresh Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** Refresh the RetroAchievements console and game lists automatically every 21 days instead of every 24 hours, while keeping manual refreshes immediate.

**Architecture:** Keep the existing file modification date as the source of truth for list freshness. Use a separate catalog refresh interval so the 24-hour achievement detail cache remains unchanged. Pass the existing force-refresh flag from the Settings actions.

**Tech Stack:** Swift 5, SwiftUI, Foundation, Xcode

**Spec:** User request from 2026-12-11: RetroAchievements catalog updates must run every few weeks, not daily or on every startup.

## Global Constraints

- The automatic catalog refresh interval is exactly 21 days.
- The achievement detail cache keeps its 24-hour background interval and 1-hour user interval.
- A missing console list must still download immediately.
- The Settings refresh actions must always download current data.
- Do not add a test target. The project has no application test target, and this change must remain surgical.

## Review Focus

- A list newer than 21 days must not cause a network request.
- A list older than 21 days must cause a network request.
- The manual refresh buttons must bypass the age check.
- Achievement detail caching must not change.
- A newly required console list must not wait 21 days.

---

### Task 1: Separate Catalog and Achievement Detail Freshness

**Files:**
- Modify: `TruchiEmu/Services/RetroAchievementsService.swift`

**Interfaces:**
- Consumes: `fetchAndCacheConsoleList(forceRefresh: Bool = false) async throws -> [RAConsole]`
- Consumes: `fetchAndCacheAllGames(forceRefresh: Bool = false) async throws`
- Produces: A private 21-day catalog freshness check.

- [x] **Step 1: Add the catalog freshness interval and helper**

Use a 21-day interval for the console and per-console game list files. Keep the current `shouldFetch` helper for achievement details.

- [x] **Step 2: Apply the catalog check to console and game list files**

Replace the 24-hour `shouldFetch` calls in the catalog methods with the new catalog freshness check.

- [x] **Step 3: Correct the startup log text**

State that the app is checking the game lists. Do not state that it is refreshing them before the freshness check runs.

- [x] **Step 4: Inspect the diff**

Verify that only the catalog paths use the 21-day interval and that the achievement detail paths still use `shouldFetch`.

### Task 2: Keep Manual Settings Refreshes Immediate

**Files:**
- Modify: `TruchiEmu/Features/Settings/Views/Settings/RetroAchievementsSettingsView.swift`

**Interfaces:**
- Consumes: `fetchAndCacheConsoleList(forceRefresh: Bool = false) async throws -> [RAConsole]`
- Consumes: `fetchAndCacheAllGames(forceRefresh: Bool = false) async throws`

- [x] **Step 1: Force the console refresh action**

Call `fetchAndCacheConsoleList(forceRefresh: true)` from the Settings action.

- [x] **Step 2: Force the game refresh action**

Call `fetchAndCacheAllGames(forceRefresh: true)` from the Settings action.

- [x] **Step 3: Inspect the diff**

Verify that automatic startup and match paths still call the methods without the force flag.

### Task 3: Build Verification

**Files:**
- No file changes expected.

- [x] **Step 1: Build the Debug app**

Run:

```bash
xcodebuild -project TruchiEmu.xcodeproj -scheme TruchiEmu -configuration Debug build
```

Expected: The build succeeds.

- [x] **Step 2: Review the final diff**

Verify that the change is limited to the catalog interval, the manual force flags, comments, logs, and this plan.
