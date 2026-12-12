# Manual Match Metadata Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** Fill missing metadata after the user applies a manual game match so that the similar-games engine can use the selected game's genre and other signals.

**Architecture:** Keep the existing manual match flow. After `ROMLibrary.applyManualMatch` stores and locks the selected candidate, use the existing local LaunchBox metadata lookup with the selected title. This lookup sends no metadata request and does not download box art because the match sheet already controls box art.

**Tech Stack:** Swift 5.9, SwiftUI, SwiftData, LaunchBox GamesDB local metadata.

**Spec:** The user request in this session.

## Global Constraints

- Do not change the manual match lock behavior.
- Do not send network requests for metadata enrichment.
- Do not download box art twice.
- Do not change the similar-games scoring rules.
- Do not change the existing uncommitted metadata work.

## Review Focus

- A DAT candidate with no genre must receive the LaunchBox genre.
- A manual match must keep the selected title and the manual match lock.
- Box art must follow the existing toggle in the match sheet.
- The change must not replace the current in-memory library row with a stale copy.

---

### Task 1: Enrich an Applied Manual Match

**Files:**
- Modify: `TruchiEmu/Views/Detail/Sections/ManualGameMatchSheet.swift`

**Interfaces:**
- Consumes: `LaunchBoxMetadataService.shared.fetchAndApplyMetadata(for:library:downloadBoxArt:persistImmediately:)`
- Produces: A manually matched ROM with metadata from the selected LaunchBox game.

- [x] **Step 1: Add the local metadata lookup after the manual match**

Call `fetchAndApplyMetadata` with `downloadBoxArt: false`. Read the updated ROM back from `library.rom(withID:)` so the sheet uses the row that contains the new metadata.

- [x] **Step 2: Verify the code path**

Confirm that the match is applied before the metadata lookup, that the lookup is inside the existing `Task`, and that the box-art branch remains separate.

- [x] **Step 3: Build the app**

Run:

```bash
xcodebuild -project TruchiEmu.xcodeproj -scheme TruchiEmu -configuration Debug build
```

Expected: The build succeeds.

### Task 2: Review the Final Change

**Files:**
- Review: `TruchiEmu/Views/Detail/Sections/ManualGameMatchSheet.swift`

- [x] **Step 1: Inspect the diff**

Confirm that the diff only changes the manual match flow and does not touch the current metadata service changes.

- [x] **Step 2: Check the behavior**

Confirm that a DAT match with no genre can now receive the LaunchBox genre, developer, publisher, description, and other local metadata values before the similar-games engine runs.
