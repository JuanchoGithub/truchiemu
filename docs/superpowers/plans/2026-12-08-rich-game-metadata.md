# Rich Game Metadata Implementation Plan

> **For agentic workers:** Implement task-by-task. Each task ends with a green build:
> `xcodebuild -project TruchiEmu.xcodeproj -scheme TruchiEmu -configuration Debug build`
> The project has **no test target**, so verification is by build plus a runtime check.

**Goal:** Give every game a rich, sourced metadata record (sub-genre, series, tags, year, players, rating, ESRB) from several free sources, without hammering any API.

**Architecture:**
- One metadata model carries the values plus the **source of each value**.
- Each source is a small provider that returns a `MetadataPatch`. A merge service applies the patch.
- A shared rate limiter gives every provider a request budget, a concurrency cap, and backoff on `429`.
- One taxonomy normalizes the genre words of every source into the same two levels, so the filters, the smart categories, and the similar-games engine all read the same words.

**Tech Stack:** Swift 5.9, SwiftUI, SwiftData, URLSession, actor-based rate limiting.

**Spec:** Investigation report in the session of 2026-12-08 (metadata quality).

## Global Constraints

- Never send more than the allowed request rate to any source. The limits are in `MetadataRateLimits`.
- Every source is **off by default** except LaunchBox, which ships inside the app.
- The app must work with **no API key**. Each source works alone.
- New user-visible strings go into `en.json`, `es.json`, `pt.json`, and `ja.json`.
- New source files go under `TruchiEmu/` or `TruchiEmu/Resources/`. No `project.yml` change is needed.
- No file in `TruchiEmu/Library/`.

## Review Focus

- A provider must never write over a value that a better source already wrote.
- A provider must never write a value when the user has no key for it.
- A `429` must cause backoff, not a retry storm.
- A stored value must keep the name of the source that wrote it.
- The first launch must not start 10 parallel requests to 5 different servers.

---

### Task 1: Metadata model with source tracking

**Files:**
- Modify: `TruchiEmu/Features/Library/Models/ROM.swift:407-471` (`struct ROMMetadata`)
- Modify: `TruchiEmu/Shared/Models/SwiftDataModels.swift:155-238` (`ROMMetadataEntry`)
- Modify: `TruchiEmu/Core/Models/LibraryMetadataStore.swift:12-192` (`ROMMetadataRecord`, both mapping directions)

**Interfaces:**
- Produces on `ROMMetadata`: `releaseDate: String?`, `rating: Double?`, `series: String?`, `subgenres: String?`, `tags: String?`, `similarGameIDs: [Int]`, `metadataSources: [String: String]`.
- Produces on `ROMMetadataEntry`: `releaseDate`, `series`, `subgenres`, `tags`, `similarGameIDsJSON`, `metadataSourcesJSON`. `rating` already exists.
- Produces on `ROMMetadataRecord`: the same names.

- [ ] Add the fields to `ROMMetadata` with default values so old JSON still decodes.
- [ ] Add the columns to `ROMMetadataEntry`. All columns must be optional.
- [ ] Map the fields in `ROMMetadataRecord.init(from:)` and `applying(to:)`.
- [ ] Map the fields in `ROMMetadataEntry.from(pathKey:record:)` and `toRecord()`.
- [ ] Map the fields in `ROMRepository.map(entry:)` and the save path (`ROMRepository.swift:432,458,530`).
- [ ] Build. The SwiftData store must migrate with the new optional columns.

### Task 2: Provider framework, merge rules, and rate limits

**Files:**
- Create: `TruchiEmu/Services/Metadata/MetadataSourceID.swift`
- Create: `TruchiEmu/Services/Metadata/MetadataPatch.swift`
- Create: `TruchiEmu/Services/Metadata/MetadataProvider.swift`
- Create: `TruchiEmu/Services/Metadata/MetadataMergeService.swift`
- Create: `TruchiEmu/Services/Metadata/MetadataRateLimiter.swift`
- Create: `TruchiEmu/Services/Metadata/MetadataRateLimits.swift`

**Interfaces:**
- `enum MetadataSourceID: String, CaseIterable` — `launchbox, libretro, screenScraper, igdb, theGamesDB, wikidata, retroAchievements, mame`.
- `struct MetadataPatch` — optional `genre`, `subgenres`, `series`, `tags`, `developer`, `publisher`, `year`, `releaseDate`, `players`, `rating`, `esrb`, `cooperative`, `description`, `similarGameIDs`.
- `protocol MetadataProvider` — `var id: MetadataSourceID`, `var isConfigured: Bool`, `func fetch(for rom: ROM) async -> MetadataPatch?`.
- `enum MetadataMergeService` — `static func apply(_ patch: MetadataPatch, from source: MetadataSourceID, to rom: ROM, overwrite: Bool) -> ROM`.
- `actor MetadataRateLimiter` — `func acquire(_ source: MetadataSourceID) async`, `func noteSuccess(_ source: MetadataSourceID)`, `func noteFailure(_ source: MetadataSourceID, status: Int?)`.
- `enum MetadataRateLimits` — per source: `minInterval`, `maxConcurrent`, `dailyCap`.

**Field priority (highest first):** `screenScraper, igdb, theGamesDB, retroAchievements, wikidata, launchbox, libretro, mame`.
The merge service keeps the first value for a field and writes the source name beside it.

- [ ] Create the source list with the priority order.
- [ ] Create the patch type.
- [ ] Create the protocol.
- [ ] Create the merge service. It fills empty fields only, unless `overwrite` is true.
- [ ] Create the rate limiter. It sleeps between requests, caps concurrency, and sleeps longer after a `429`.
- [ ] Create the limits table.
- [ ] Build.

### Task 3: ScreenScraper provider

**Files:**
- Create: `TruchiEmu/Services/Metadata/ScreenScraperMetadataProvider.swift`
- Modify: `TruchiEmu/Services/BoxArtService.swift:40-145` (share the credentials and the HTTP helper)

**Interfaces:**
- Consumes: `MetadataProvider`, `MetadataRateLimiter`.
- Produces: `ScreenScraperMetadataProvider.shared`, `func fetchGameInfo(systemID: String, rom: ROM) async -> ScreenScraperGameInfo?`.

- [ ] Read the game with `jeuInfos.php` by CRC, then by ROM name.
- [ ] Map `genres[]` to `genre` (main genre) and `subgenres` (the other genres).
- [ ] Map `familles[]` to `series`.
- [ ] Map `modes[]` and `themes[]` to `tags`.
- [ ] Map `joueurs` to `players`, `note` to `rating`, `dates[]` to `releaseDate`, `classifications[]` to `esrb`.
- [ ] Map `synopsis[]` to `description`, `editeur` to `publisher`, `developpeur` to `developer`.
- [ ] Use the rate limiter. Stop after the daily cap of the source.
- [ ] Build.

### Task 4: IGDB provider

**Files:**
- Create: `TruchiEmu/Services/Metadata/IGDBMetadataProvider.swift`
- Create: `TruchiEmu/Services/Metadata/IGDBAuth.swift`

**Interfaces:**
- Produces: `IGDBAuth.shared`, `func accessToken() async throws -> String`, `var isConfigured: Bool`.
- Produces: `IGDBMetadataProvider.shared`.

- [ ] Get an app access token with the Twitch client credentials flow. Cache the token until it is close to expiry.
- [ ] Search the game by name and platform filter.
- [ ] Map `genres`, `themes`, `game_modes`, `multiplayer_modes` to `genre`, `subgenres`, and `tags`.
- [ ] Map `franchise.name` to `series`, `summary` to `description`, `first_release_date` to `releaseDate`, `total_rating` to `rating`.
- [ ] Map `similar_games` to `similarGameIDs`.
- [ ] Use the rate limiter. The limit is 4 requests per second.
- [ ] Build.

### Task 5: TheGamesDB and Wikidata providers

**Files:**
- Create: `TruchiEmu/Services/Metadata/TheGamesDBMetadataProvider.swift`
- Create: `TruchiEmu/Services/Metadata/WikidataMetadataProvider.swift`

**Interfaces:**
- Produces: `TheGamesDBMetadataProvider.shared`, `WikidataMetadataProvider.shared`.

- [ ] TheGamesDB: read the platform list, then the game by name. Map genres, players, coop, release date, rating, and overview.
- [ ] Wikidata: search the item, then read the claims `P136` genre, `P179` series, `P178` developer, `P123` publisher, `P577` release date.
- [ ] Use the rate limiter for both. Wikidata uses a short interval and a descriptive user agent.
- [ ] Build.

### Task 6: RetroAchievements provider and the CRC fix

**Files:**
- Create: `TruchiEmu/Services/Metadata/RetroAchievementsMetadataProvider.swift`
- Modify: `TruchiEmu/Services/RetroAchievementsService.swift:1780-1826` (parse genre, developer, publisher, released date from the response)
- Modify: `TruchiEmu/Features/Library/Services/ROMLibrary.swift:847-872` (keep the file CRC and the DAT CRC apart)

**Interfaces:**
- Produces: `RetroAchievementsMetadataProvider.shared`.
- `ROM` gains `fileCRC32: String?` and `datCRC32: String?`.

- [ ] Parse the RA response into the metadata model.
- [ ] Store the file CRC in `fileCRC32` and the DAT CRC in `datCRC32`.
- [ ] Use `fileCRC32` first and `datCRC32` as the second choice for the libretro lookup.
- [ ] Fetch the RA game info with at most 2 requests at the same time.
- [ ] Build.

### Task 7: LaunchBox inside the app

**Files:**
- Create: `scripts/build_launchbox_snapshot.py`
- Create: `TruchiEmu/Services/Metadata/LaunchBoxSnapshotService.swift`
- Modify: `TruchiEmu/Services/LaunchBoxMetadataService.swift:715-776` (apply max players, community rating, release date, and the year from the release date)
- Modify: `TruchiEmu/Services/LaunchBoxGamesDBService.swift:29-42` (the source is on by default, the download is not)

**Interfaces:**
- Produces: `LaunchBoxSnapshotService.shared`, `func installBundledSnapshotIfNeeded() async`, `func refreshFullDatabase() async throws`, `var snapshotDate: Date?`, `var hasFullDatabase: Bool`.
- The bundled file is `TruchiEmu/Resources/LaunchBox/launchbox-metadata.zlib`.

- [ ] Write the script. It reads `Metadata.zip` and writes one compressed file with the name, platform, genres, developer, publisher, year, players, cooperative, ESRB, rating, release date, and one box-front image reference of each game.
- [ ] Install the snapshot on the first launch. Write it to the Application Support folder.
- [ ] Keep the full download as a user action only. Show the size. Refuse a second refresh within 30 days.
- [ ] Apply the fields that the app throws away today.
- [ ] Build.

### Task 8: One taxonomy for all sources

**Files:**
- Create: `TruchiEmu/Services/Metadata/GameTaxonomy.swift`
- Modify: `TruchiEmu/Features/Library/Services/GenreManager.swift:289-691` (use the shared normalizer)
- Modify: `TruchiEmu/Features/Library/Services/SimilarGamesEngine.swift:263-298` (use the shared normalizer)

**Interfaces:**
- Produces: `enum GameTaxonomy` with `static func tier1(for raw: String) -> String`, `static func tier2(for raw: String) -> String`, `static func tags(for raw: String) -> [String]`.

- [ ] Map the words of RA, IGDB, ScreenScraper, TheGamesDB, and LaunchBox into the existing two levels.
- [ ] Put the sport words in the right place. `Snowboarding`, `Skiing`, and `Skateboarding` must not fall into `Team Sports`.
- [ ] Make the library filters and the smart categories use the same words.
- [ ] Build.

### Task 9: The similar-games engine uses the new fields

**Files:**
- Modify: `TruchiEmu/Features/Library/Services/SimilarGamesEngine.swift`

**Interfaces:**
- The engine reads `series`, `subgenres`, `tags`, `year`, `players`, `developer`, `publisher`, and the RA/IGDB similar game IDs.

- [ ] Use the series field when it is not empty. Use the title words only as a second choice.
- [ ] Use the sub-genre and the tags with a higher weight than the main genre.
- [ ] Use the year, the player count, and the cooperative flag.
- [ ] Use the similar game IDs from IGDB and from RA as a strong signal.
- [ ] Keep the engine offline. It must not make a network call.
- [ ] Build.

### Task 10: Keys in the onboarding and in the settings

**Files:**
- Modify: `TruchiEmu/Services/SetupWizardState.swift` (a new wizard step for the metadata sources)
- Modify: `TruchiEmu/Features/Settings/Views/Settings/BoxArtSettingsView.swift:77-104` (the metadata source section)
- Modify: `TruchiEmu/Features/Settings/Views/Settings/SettingsView.swift:35-110` (a new settings page)
- Create: `TruchiEmu/Features/Settings/Views/Settings/MetadataSourcesSettingsView.swift`
- Modify: `TruchiEmu/Features/Settings/Search/SettingsCatalog.swift`
- Modify: `TruchiEmu/Resources/Translations/en.json`, `es.json`, `pt.json`, `ja.json`

**Interfaces:**
- Produces: `enum MetadataCredentials` with `static func save(...)`, `static func load(...)` for each source.
- Produces: `MetadataSourceSettings` with the on/off state of each source in `AppSettings`.

- [ ] Add a wizard step. The step shows the three key fields and the on/off switch of each source. The user can skip it.
- [ ] Add a settings page. It shows one row per source, the key field, the on/off switch, the last use, the request count, and a test button.
- [ ] Save the keys with `AppSettings`. Never write a key into a log file.
- [ ] Add the strings to all four translation files.
- [ ] Build.

### Task 11: The metadata report

**Files:**
- Create: `TruchiEmu/Services/Metadata/MetadataQualityReport.swift`
- Modify: `TruchiEmu/Features/Settings/Views/Settings/MetadataSourcesSettingsView.swift`

**Interfaces:**
- Produces: `struct MetadataQualityReport` with the counts of the games that lack a year, a sub-genre, a series, a player count, and a rating.

- [ ] Count the coverage of each field over the library.
- [ ] Show the counts in the settings page.
- [ ] Build.

---

## Self-review

- **Spec coverage:** All five answers from the user are covered. Task 3, 4, 5, 6 cover answer 1. Task 7 covers answer 2. Task 1 covers answer 3. Answer 4 (description text) is out of scope on purpose. Task 8 and 9 cover answer 5.
- **Step scan:** Every step names one file and one result.
- **Type consistency:** `MetadataPatch`, `MetadataSourceID`, and `MetadataProvider` are used by every provider task.
- **Review focus:** Each risk has a task that owns it. Task 2 owns the rate limits and the merge rules. Task 6 owns the CRC split.
- **Proportion:** The plan is shorter than the code it describes.
