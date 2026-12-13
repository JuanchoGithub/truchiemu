import Foundation

/// One vocabulary for the genre words of every metadata source.
///
/// Each source uses its own words. The libretro database says "Skiing". The
/// RetroAchievements service says "Extreme Sports - Snowboarding". The IGDB
/// says "Sports" with the theme "Snowboarding". This enum maps the words of
/// every source to the same two levels, so the library filters, the smart
/// categories, and the similar-games engine all read the same words.
///
/// Level 1 is the broad group, such as "Sports". Level 2 is the fine group,
/// such as "Extreme Sports" or "Snowboarding".
enum GameTaxonomy {

    // MARK: - Public API

    /// Splits a raw genre string into words.
    ///
    /// The separators are comma, slash, pipe, semicolon, and parenthesis.
    ///
    /// A dash separates two words only when a space stands next to it. The
    /// RetroAchievements service writes "Extreme Sports - Snowboarding", and
    /// that string holds two words. A dash without a space is part of the
    /// word: "First-Person Shooter", "Turn-Based RPG", and "Collect-a-thon"
    /// each hold one word. A split at every dash turns those names into
    /// fragments such as "First" and "Person Shooter".
    static func words(from raw: String?) -> [String] {
        guard let raw, !raw.isEmpty else { return [] }
        var result: [String] = []
        var part = ""
        let chars = Array(raw)

        func flush() {
            let word = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if !word.isEmpty { result.append(word) }
            part = ""
        }

        for (index, char) in chars.enumerated() {
            if char == "," || char == "/" || char == "|" || char == ";" ||
                char == "(" || char == ")" {
                flush()
                continue
            }
            if char == "-" || char == "–" || char == "—" {
                let spaceBefore = index > 0 && chars[index - 1].isWhitespace
                let spaceAfter = index + 1 < chars.count && chars[index + 1].isWhitespace
                if spaceBefore || spaceAfter {
                    flush()
                    continue
                }
            }
            part.append(char)
        }
        flush()
        return result
    }

    /// The level 2 name of a word from any source.
    ///
    /// A word that the tables do not know keeps its own name.
    ///
    /// Some entries of the tables point to a word that the tables also name.
    /// The method follows the chain until the name does not change. The
    /// method then always gives the same name for the same word.
    static func tier2(for word: String) -> String {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        var current = trimmed
        // The limit stops the method when the tables hold a cycle.
        for _ in 0..<4 {
            let next = mappedTier2(current)
            guard next != current else { return current }
            current = next
        }
        return current
    }

    /// The level 2 name of a word. The method does not follow a chain.
    private static func mappedTier2(_ word: String) -> String {
        if let known = GenrePresetTables.detailedMappings[word] { return known }
        if let known = GenrePresetTables.detailedMappings[word.lowercased()] { return known }
        if let known = sourceMappings[word] { return known }
        if let known = sourceMappings[word.lowercased()] { return known }
        return word
    }

    /// The level 1 name of a level 2 name.
    static func tier1(for tier2Name: String) -> String {
        let trimmed = tier2Name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let known = GenrePresetTables.minimalMappings[trimmed] { return known }
        if let known = GenrePresetTables.minimalMappings[trimmed.lowercased()] { return known }
        if let known = tier1ByTier2[trimmed] { return known }
        if let known = tier1ByTier2[trimmed.lowercased()] { return known }
        return trimmed
    }

    /// The genre string that the app stores for a game.
    ///
    /// The result holds the level 2 words of the source, joined with "; ".
    /// The first word is the main genre.
    static func canonicalGenre(from raw: String?) -> String? {
        let mapped = uniqueWords(words(from: raw).map { tier2(for: $0) })
        guard !mapped.isEmpty else { return nil }
        return mapped.joined(separator: "; ")
    }

    /// The fine genre words that a source reports under the main genre.
    ///
    /// The result holds the level 2 words of the source, joined with "; ".
    static func canonicalSubgenres(from raw: String?) -> String? {
        let mapped = uniqueWords(words(from: raw).map { tier2(for: $0) })
        guard !mapped.isEmpty else { return nil }
        return mapped.joined(separator: "; ")
    }

    /// The level 1 name of a raw genre string.
    ///
    /// The result holds the broad groups of the source, joined with "; ".
    static func canonicalTier1(from raw: String?) -> String? {
        let mapped = uniqueWords(words(from: raw).map { tier1(for: tier2(for: $0)) })
        guard !mapped.isEmpty else { return nil }
        return mapped.joined(separator: "; ")
    }

    /// The fine genre words of a game.
    ///
    /// The words come from the stored genre and from the stored subgenres.
    /// Every source uses the same words, so two games with the same kind of
    /// game share the same words.
    ///
    /// A word that names only a broad group, such as "Sports", holds no fine
    /// information. The method drops such a word. The word then only counts
    /// as a broad group.
    ///
    /// The catch-all word "Arcade / Single Screen" names no kind of game. The
    /// method drops the word when the game has another fine word. The word
    /// stays only for a game that has no other fine word.
    static func fineGenres(from genre: String?, subgenres: String? = nil) -> [String] {
        var result: [String] = []
        for raw in [genre, subgenres] {
            for word in storedWords(from: raw) {
                let fine = tier2(for: word)
                guard !result.contains(fine) else { continue }
                guard tier1(for: fine) != fine else { continue }
                result.append(fine)
            }
        }
        if result.count > 1 {
            result.removeAll { $0 == catchAllGenre }
        }
        return result
    }

    /// The broad genre words of a game.
    ///
    /// The words come from every genre word of the game. Two games of the same
    /// broad group share the words.
    static func broadGenres(from genre: String?, subgenres: String? = nil) -> [String] {
        var result: [String] = []
        for raw in [genre, subgenres] {
            for word in storedWords(from: raw) {
                let broad = tier1(for: tier2(for: word))
                guard !result.contains(broad) else { continue }
                result.append(broad)
            }
        }
        return result
    }

    /// The tag string for a game.
    ///
    /// The result holds the known tags of the source, joined with "; ". A tag
    /// that the table does not know is dropped, because an unknown word adds
    /// noise to the comparison.
    static func canonicalTags(from raw: String?) -> String? {
        var result: [String] = []
        for word in words(from: raw) {
            let tag = knownTags[word] ?? knownTags[word.lowercased()]
            guard let tag, !result.contains(tag) else { continue }
            result.append(tag)
        }
        guard !result.isEmpty else { return nil }
        return result.joined(separator: "; ")
    }

    /// True when the word is a known tag.
    static func isKnownTag(_ word: String) -> Bool {
        knownTags[word] != nil || knownTags[word.lowercased()] != nil
    }

    /// True when the vocabulary of the app knows the word.
    ///
    /// The word can name a narrow kind of game or a broad group. A word that
    /// the app does not know never matches the other games.
    static func isKnownGenreWord(_ word: String) -> Bool {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if tier2(for: trimmed) != trimmed { return true }
        if tier1(for: trimmed) != trimmed { return true }
        if GenrePresetTables.minimalMappings[trimmed] != nil { return true }
        if GenrePresetTables.minimalMappings[trimmed.lowercased()] != nil { return true }
        return false
    }

    // MARK: - Helpers

    /// The word that names no kind of game.
    ///
    /// The LaunchBox source says "Action" for many games. The app maps 18 raw
    /// words to this one word. The word then has the weight of a narrow kind
    /// of game, but it names no kind of game.
    private static let catchAllGenre = "Arcade / Single Screen"

    /// The words of a stored genre string.
    ///
    /// The app stores the canonical names of the taxonomy. A canonical name
    /// can hold a slash, for example "Tile-Matching / Block". The method
    /// keeps such a name as one word. The method then maps the name again
    /// and finds the same name.
    ///
    /// A raw string of a source holds words that the slash separates, for
    /// example "Platform / Shooter". The method splits such a string.
    static func storedWords(from raw: String?) -> [String] {
        guard let raw, !raw.isEmpty else { return [] }
        var result: [String] = []
        for part in raw.components(separatedBy: CharacterSet(charactersIn: ";|,")) {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if isCanonicalName(trimmed) {
                result.append(trimmed)
            } else {
                result.append(contentsOf: words(from: trimmed))
            }
        }
        return result
    }

    /// True when the string is a canonical name of the taxonomy.
    private static func isCanonicalName(_ raw: String) -> Bool {
        let name = tier2(for: raw)
        guard name == raw else { return false }
        return tier1(for: name) != name
    }

    private static func uniqueWords(_ words: [String]) -> [String] {
        var result: [String] = []
        for word in words where !result.contains(word) {
            result.append(word)
        }
        return result
    }

    // MARK: - Tables

    /// The words of the sources that the libretro tables do not know.
    ///
    /// The key is the word of the source. The value is the level 2 name.
    static let sourceMappings: [String: String] = [
        // RetroAchievements
        "Extreme Sports": "Extreme Sports",
        "Snowboarding": "Snowboarding",
        "Skateboarding": "Extreme Sports",
        "Surfing": "Extreme Sports",
        "Skiing": "Individual Sports",
        "Ski": "Individual Sports",
        "Snowboarding - Extreme Sports": "Extreme Sports",
        "2D Platforming": "2D Platformer",
        "2D Fighting": "Fighting",
        "3D Fighting": "Fighting",
        "Arena Fighting": "Fighting",
        "Action Platform": "Action / Platform",
        "Action Adventure": "Action Adventure",
        "Arcade Racing": "Racing / Driving",
        "Arcade": "Arcade / Single Screen",
        "Beat 'em Up": "Beat 'em Up",
        "Board Game": "Card & Board",
        "Card Game": "Card & Board",
        "First-Person Shooter": "First-Person Shooter",
        "Gambling": "Party / Minigames",
        "Horror": "Horror",
        "Music": "Rhythm / Music",
        "Puzzle": "Puzzle",
        "Quiz": "Trivia / Quiz",
        "Racing": "Racing / Driving",
        "Role-Playing": "Turn-Based RPG",
        "Sandbox": "Sandbox",
        "Shoot 'em Up": "Shoot 'em Up (Shmup)",
        "Shooter": "Shooter",
        "Simulation": "Simulation",
        "Sports": "Sports",
        "Strategy": "Strategy",
        "Trivia": "Trivia / Quiz",
        "Visual Novel": "Visual Novel",
        "Educational": "Educational",
        "Indie": "Indie",
        "Roguelike": "Roguelike",
        "Metroidvania": "Metroidvania",
        "Stealth": "Stealth",
        "Survival": "Survival",
        "Open World": "Open World",
        "Time Management": "Time Management",
        "Rhythm": "Rhythm / Music",
        "Tower Defense": "Tower Defense",
        "Real-time strategy (RTS)": "Real-Time Strategy",
        "Turn-based strategy": "Turn-Based Strategy",
        "Role-playing (RPG)": "Turn-Based RPG",
        "Action role-playing (Action RPG)": "Action RPG",
        "Tactical role-playing (TRPG)": "Tactical RPG",
        "Massively multiplayer online (MMO)": "MMO",
        "Clicker": "Casual",
        "Idle": "Casual",

        // IGDB genres
        "Simulator": "Simulation",
        "Card & Board Game": "Card & Board",
        "Role-Playing (RPG)": "Turn-Based RPG",

        // IGDB game modes
        "Single player": "Single Player",
        "Multiplayer": "Multiplayer",
        "Split screen": "Split Screen",
        "Co-operative": "Co-operative",
        "Massively Multiplayer": "MMO",
        "Battle Royale": "Battle Royale",
        "Party": "Party / Minigames",

        // IGDB player perspectives
        "First-Person": "First-Person Shooter",
        "Third-Person": "Third-Person",
        "Side view": "Side View",
        "Isometric": "Isometric",
        "Virtual Reality": "Virtual Reality",
        "Text": "Text",

        // ScreenScraper genres
        "Sport": "Sports",
        "Rally": "Racing / Driving",
        "Basket": "Team Sports",
        "Driving": "Racing / Driving",
        "Fighting": "Fighting",
        "Beat'em up": "Beat 'em Up",
        "Shoot'em up": "Shoot 'em Up (Shmup)",
        "RPG": "Turn-Based RPG",
        "Adventure": "Adventure",
        "Pinball": "Pinball",
        "Card game": "Card & Board",
        "Board game": "Card & Board",
        "Compilation": "Compilation",
        "Sport - Ski": "Individual Sports",
        "Sport - Snowboard": "Snowboarding",
        "Sport - Surf": "Extreme Sports",
        "Sport - Skateboard": "Extreme Sports",
        "Sport - Tennis": "Individual Sports",
        "Sport - Golf": "Individual Sports",
        "Sport - Football": "Team Sports",
        "Sport - Basketball": "Team Sports",
        "Sport - Horse racing": "Individual Sports",
        "Sport - Athletics": "Individual Sports",
        "Sport - Motorsport": "Racing / Driving",

        // ScreenScraper modes
        "Single Player": "Single Player",
        "Multi Player": "Multiplayer",
        "Co-Op": "Co-operative",
        "Versus": "Multiplayer",
        "Split screen (2-4)": "Split Screen",
        "Split screen (2-6)": "Split Screen",
        "Several players": "Multiplayer",

        // ScreenScraper themes
        "Fantasy": "Fantasy",
        "Prehistoric": "Prehistoric",

        // TheGamesDB
        "Education": "Educational",
        "Adult": "Adult",
        "Platform": "2D Platformer",
        "Action": "Action",

        // The words of Wikidata. The source writes the name of the item of
        // Wikidata. The key is in lower case, so the rule also reads the word
        // when the source writes it with other letters.
        "adventure video game": "Point-and-Click",
        "point-and-click adventure": "Point-and-Click",
        "graphic adventure game": "Point-and-Click",
        "adventure game": "Point-and-Click",
        "visual novel adventure": "Visual Novel",
        "interactive fiction": "Interactive Fiction",
        "role-playing video game": "Turn-Based RPG",
        "role-playing game": "Turn-Based RPG",
        "action role-playing game": "Action RPG",
        "tactical role-playing game": "Tactical RPG",
        "computer role-playing game": "Dungeon Crawler",
        "dungeon crawl": "Dungeon Crawler",
        "turn-based strategy video game": "Turn-Based Strategy",
        "real-time strategy video game": "Real-Time Strategy",
        "real time tactics": "Real-Time Strategy",
        "platform game": "2D Platformer",
        "2d platform game": "2D Platformer",
        "3d platform game": "3D Platformer",
        "fighting game": "Fighting",
        "puzzle video game": "Tile-Matching / Block",
        "tile-matching video game": "Tile-Matching / Block",
        "shoot 'em up": "Shoot 'em Up (Shmup)",
        "shoot 'em up video game": "Shoot 'em Up (Shmup)",
        "first-person shooter": "First-Person Shooter",
        "third-person shooter": "Third-Person Shooter",
        "tactical shooter": "Shooter",
        "tactical shooting": "Shooter",
        "science fiction video game": "Action Adventure",
        "post-apocalyptic video game": "Survival",
        "video game with lgbt character": "Action Adventure",
        "massively multiplayer online game": "MMO",
        "sports video game": "Sports",
        "racing video game": "Racing / Driving",
        "athletics video game": "Individual Sports",
        "business simulation": "Management / Tycoon",
        "action puzzle": "Tile-Matching / Block",
        "action-puzzle": "Tile-Matching / Block",
        "sliding puzzle": "Logic Puzzle",
        "chess": "Card & Board",
        "light-phaser game": "Light Gun",
        "platform fighting": "Fighting",
        "survival horror": "Survival Horror",
        "vehicle simulation game": "Flight / Vehicle Sim",

        // The words of the other sources that the app did not know.
        "action-adventure": "Action Adventure",
        "action-platforming": "2D Platformer",
        "action-strategy": "Real-Time Strategy",
        "platforming": "2D Platformer",
        "2.5d platforming": "2D Platformer",
        "3d platforming": "3D Platformer",
        "puzzle platforming": "2D Platformer",
        "cinematic platforming": "2D Platformer",
        "run & gun": "Run and Gun",
        "run and gun": "Run and Gun",
        "hack & slash": "Hack and Slash",
        "crpg": "Dungeon Crawler",
        "collect-a-thon": "Tile-Matching / Block",
        "maze chase": "Maze Chase",
        "falling block puzzle": "Tile-Matching / Block",
        "tile matching": "Tile-Matching / Block",
        "brick breakers": "Brick Breakers",
        "grid-based": "Logic Puzzle",
        "defined path": "Logic Puzzle",
        "open path": "Logic Puzzle",
        "digging & jewel collecting": "Tile-Matching / Block",
        "single screen non-scrolling": "Arcade / Single Screen",
        "rail shooter": "Rail Shooter",
        "gallery shooter": "Gallery Shooter",
        "twin stick shooter": "Twin Stick Shooter",
        "space combat": "Shooter",
        "isometric shooter": "Shooter",
        "vehicular combat": "Racing / Driving",
        "kart racing": "Racing / Driving",
        "rally racing": "Racing / Driving",
        "space flight simulation": "Flight / Vehicle Sim",
        "combat flight simulation": "Flight / Vehicle Sim",
        "racing simulation": "Racing / Driving",
        "management simulation": "Management / Tycoon",
        "dodgeball": "Team Sports",
        "billiards": "Individual Sports",
        "american football": "Team Sports",
        "ping pong": "Individual Sports",
        "motocross": "Extreme Sports",
        "trampoline": "Individual Sports",
        "artillery": "Turn-Based Strategy",
        "grand strategy": "Turn-Based Strategy",
        "4x": "Turn-Based Strategy",
        // The source writes "Role - Playing". The splitter of the words gives
        // the two words "Role" and "Playing". Both words name the same kind.
        "role": "Turn-Based RPG",
        "playing": "Turn-Based RPG",
    ]

    /// The level 1 name of the level 2 names that the new tables add.
    static let tier1ByTier2: [String: String] = [
        "Extreme Sports": "Sports",
        "Snowboarding": "Sports",
        "Individual Sports": "Sports",
        "Team Sports": "Sports",
        "Combat Sports": "Sports",
        "Racing / Driving": "Sports",
        "Hunting and Fishing": "Sports",
        "2D Platformer": "Platformer",
        "3D Platformer": "Platformer",
        "Action / Platform": "Action",
        "Action Adventure": "Adventure",
        "First-Person Shooter": "Action",
        "Third-Person Shooter": "Action",
        "Rail Shooter": "Action",
        "Gallery Shooter": "Action",
        "Twin Stick Shooter": "Action",
        "Maze Chase": "Action",
        "Third-Person": "Action",
        "Side View": "Platformer",
        "Isometric": "Strategy",
        "Virtual Reality": "Action",
        "Text": "Adventure",
        "Fantasy": "Adventure",
        "Prehistoric": "Adventure",
        "Sandbox": "Casual",
        "Survival": "Action",
        "Open World": "Adventure",
        "Time Management": "Casual",
        "Metroidvania": "Platformer",
        "Roguelike": "Action",
        "Battle Royale": "Action",
        "Indie": "Others",
        "Horror": "Adventure",
        "Survival Horror": "Horror",
        "Brick Breakers": "Puzzle",
        "Single Player": "Others",
        "Multiplayer": "Others",
        "Split Screen": "Others",
        "Co-operative": "Others",
        "Adult": "Others",
    ]

    /// The tags that the app keeps. The key is the word of the source. The
    /// value is the tag of the app.
    static let knownTags: [String: String] = [
        // Sports and themes
        "Snowboarding": "Snowboarding",
        "Skateboarding": "Skateboarding",
        "Surfing": "Surfing",
        "Skiing": "Skiing",
        "Ski": "Skiing",
        "Winter Sports": "Winter Sports",
        "Extreme Sports": "Extreme Sports",
        "Tennis": "Tennis",
        "Golf": "Golf",
        "Baseball": "Baseball",
        "Basketball": "Basketball",
        "Football": "Football",
        "Soccer": "Soccer",
        "Hockey": "Hockey",
        "Volleyball": "Volleyball",
        "Rally": "Rally",
        "Motorsport": "Motorsport",
        "Cycling": "Cycling",
        "Wrestling": "Wrestling",
        "Boxing": "Boxing",
        "Martial Arts": "Martial Arts",
        "Sailing": "Sailing",
        "Fishing": "Fishing",
        "Hunting": "Hunting",
        "Horse Racing": "Horse Racing",
        "Track & Field": "Track & Field",
        "Swimming": "Swimming",
        "Cricket": "Cricket",
        "Rugby": "Rugby",
        "Bowling": "Bowling",
        "Darts": "Darts",
        "Pool": "Pool",
        "Skydiving": "Skydiving",
        "Hang Gliding": "Hang Gliding",
        "Parachuting": "Parachuting",
        "BMX": "BMX",
        "Snowboard": "Snowboarding",

        // Modes and views
        "Single player": "Single Player",
        "Single Player": "Single Player",
        "Multiplayer": "Multiplayer",
        "Multi Player": "Multiplayer",
        "Split screen": "Split Screen",
        "Split Screen": "Split Screen",
        "Split screen (2-4)": "Split Screen",
        "Split screen (2-6)": "Split Screen",
        "Co-operative": "Co-operative",
        "Co-Op": "Co-operative",
        "Coop": "Co-operative",
        "Co-op": "Co-operative",
        "Versus": "Multiplayer",
        "Battle Royale": "Battle Royale",
        "Massively Multiplayer": "Massively Multiplayer",
        "Massively multiplayer online (MMO)": "Massively Multiplayer",
        "First-Person": "First-Person",
        "Third-Person": "Third-Person",
        "Side view": "Side View",
        "Isometric": "Isometric",
        "Virtual Reality": "Virtual Reality",
        "Text": "Text",
        "Top-down": "Top-Down",

        // Themes
        "Fantasy": "Fantasy",
        "Horror": "Horror",
        "Prehistoric": "Prehistoric",
        "Sci-Fi": "Sci-Fi",
        "Anime": "Anime",
        "Manga": "Anime",
        "Cartoon": "Cartoon",
        "Comic": "Comic",
        "Mystery": "Mystery",
        "Crime": "Crime",
        "War": "War",
        "Western": "Western",
        "Pirate": "Pirate",
        "Ninja": "Ninja",
        "Robot": "Robot",
        "Dinosaur": "Dinosaur",
        "Cuisine": "Cuisine",
        "Nature": "Nature",
    ]
}
