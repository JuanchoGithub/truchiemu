/// The preset tables of the genre names.
///
/// The tables never change at run time. They live outside the main actor, so
/// the shared taxonomy can read them from any thread.
///
/// The tables hold two levels. The detailed table maps the raw genre words of
/// the sources to the fine genre names. The minimal table maps the fine genre
/// names to the broad group names.
enum GenrePresetTables {
    /// Detailed preset: maps raw genre strings to Tier 2 sub-genre display names.
    static let detailedMappings: [String: String] = {
        var m: [String: String] = [:]

        // ── Action ──────────────────────────────────────────
        // Shoot 'em Up (Shmup)
        m["Shoot'em Up"]           = "Shoot 'em Up (Shmup)"
        m["Shoot 'em Up"]          = "Shoot 'em Up (Shmup)"
        m["Flying Vertical"]       = "Shoot 'em Up (Shmup)"
        m["Flying Horizontal"]     = "Shoot 'em Up (Shmup)"
        m["Misc. Vertical"]        = "Shoot 'em Up (Shmup)"
        m["Misc. Horizontal"]      = "Shoot 'em Up (Shmup)"
        m["Driving Vertical"]      = "Shoot 'em Up (Shmup)"
        m["Driving Horizontal"]    = "Shoot 'em Up (Shmup)"
        m["Driving Diagonal"]      = "Shoot 'em Up (Shmup)"

        // Run and Gun
        m["Walking"]               = "Run and Gun"
        m["Commando"]              = "Run and Gun"

        // Beat 'em Up
        m["Beat'em Up"]            = "Beat 'em Up"
        m["Beat 'em Up"]           = "Beat 'em Up"
        m["Fighter Scrolling"]     = "Beat 'em Up"
        m["Brawler"]               = "Beat 'em Up"
        m["Shooter Scrolling"]     = "Beat 'em Up"

        // Fighting
        m["Fighting"]              = "Fighting"
        m["Fighter"]               = "Fighting"
        m["Versus"]                = "Fighting"
        m["2.5D"]                  = "Fighting"
        m["2D"]                    = "Fighting"
        m["Vertical"]              = "Fighting"

        // First-Person Shooter
        m["1st Person"]            = "First-Person Shooter"
        m["Flying 1st Person"]     = "First-Person Shooter"
        m["Driving 1st Person"]    = "First-Person Shooter"

        // Hack and Slash
        m["Hack and Slash"]        = "Hack and Slash"

        // Light Gun
        m["Lightgun Shooter"]      = "Light Gun"
        m["Light Gun"]             = "Light Gun"
        m["Gun"]                   = "Light Gun"

        // Stealth
        m["Stealth"]               = "Stealth"

        // Shooter (generic libretro parent → subgenre)
        // The word names every kind of shooter. The word must not name the
        // first-person kind, because most of the shooters are not first-person.
        m["Shooter"]               = "Shooter"

        // ── Platformer ──────────────────────────────────────
        m["Platform"]              = "2D Platformer"
        m["Platformer"]            = "2D Platformer"
        m["Run Jump"]              = "2D Platformer"
        m["Run, Jump & Scrolling"] = "2D Platformer"
        m["Run Jump & Scrolling"]  = "2D Platformer"
        m["Climbing"]              = "2D Platformer"
        m["Building"]              = "2D Platformer"

        // ── RPG ─────────────────────────────────────────────
        m["Role-playing (RPG)"]    = "Turn-Based RPG"
        m["Role-Playing"]          = "Turn-Based RPG"
        m["RPG"]                   = "Turn-Based RPG"
        m["Action RPG"]            = "Action RPG"
        m["Tactical RPG"]          = "Tactical RPG"
        m["Dungeon Crawler"]       = "Dungeon Crawler"

        // ── Sports ──────────────────────────────────────────
        // Racing / Driving
        m["Racing"]                = "Racing / Driving"
        m["Driving"]               = "Racing / Driving"
        m["Race"]                  = "Racing / Driving"
        m["Race Track"]            = "Racing / Driving"
        m["Race 1st Person"]       = "Racing / Driving"
        m["Race (chase view)"]     = "Racing / Driving"
        m["Motorbike"]             = "Racing / Driving"
        m["Boat"]                  = "Racing / Driving"
        m["Demolition Derby"]      = "Racing / Driving"
        m["FireTruck Guide"]       = "Racing / Driving"

        // Combat Sports
        m["Boxing"]                = "Combat Sports"
        m["Wrestling"]             = "Combat Sports"
        m["Armwrestling"]          = "Combat Sports"
        m["Sumo"]                  = "Combat Sports"
        m["Bull Fighting"]         = "Combat Sports"

        // Team Sports
        // A plain "Sports" label says nothing about the kind of sport. It
        // stays in the general "Sports" group. It must not fall into
        // "Team Sports", because that group names a team sport.
        m["Baseball"]              = "Team Sports"
        m["Soccer"]                = "Team Sports"
        m["Football"]              = "Team Sports"
        m["Basketball"]            = "Team Sports"
        m["Hockey"]                = "Team Sports"
        m["Volleyball"]            = "Team Sports"
        m["Rugby Football"]        = "Team Sports"

        // Individual Sports
        m["Tennis"]                = "Individual Sports"
        m["Golf"]                  = "Individual Sports"
        m["Bowling"]               = "Individual Sports"
        m["Pool"]                  = "Individual Sports"
        m["Darts"]                 = "Individual Sports"
        m["Skiing"]                = "Individual Sports"
        m["Track & Field"]         = "Individual Sports"
        m["Horse Racing"]          = "Individual Sports"
        m["Fishing"]               = "Hunting and Fishing"
        m["Hunting and Fishing"]   = "Hunting and Fishing"

        // Extreme Sports
        m["Skateboarding"]         = "Extreme Sports"
        m["Hang Gliding"]          = "Extreme Sports"

        // Misc sports
        m["Sports with Animals"]   = "Individual Sports"
        m["Misc."]                 = "Team Sports"

        // ── Strategy ────────────────────────────────────────
        m["Strategy"]              = "Real-Time Strategy"
        m["Real Time Strategy"]    = "Real-Time Strategy"
        m["Real-Time Strategy"]    = "Real-Time Strategy"
        m["Turn-Based Strategy"]   = "Turn-Based Strategy"
        m["Turn Based Strategy"]   = "Turn-Based Strategy"
        m["Tactics"]               = "Tactical Strategy"
        m["Tactical Strategy"]     = "Tactical Strategy"
        m["Tower Defense"]         = "Tower Defense"
        m["Wargame"]               = "Turn-Based Strategy"

        // ── Simulation ──────────────────────────────────────
        m["Simulation"]            = "Flight / Vehicle Sim"
        m["Flight Simulator"]      = "Flight / Vehicle Sim"
        m["Vehicle Simulation"]    = "Flight / Vehicle Sim"
        m["Flight"]                = "Flight / Vehicle Sim"
        m["Life Simulation"]       = "Life / Pet Sim"
        m["Construction and Management Simulation"] = "Management / Tycoon"
        m["Management"]            = "Management / Tycoon"
        m["Management / Tycoon"]   = "Management / Tycoon"

        // ── Puzzle ──────────────────────────────────────────
        m["Puzzle"]                = "Tile-Matching / Block"
        m["Drop"]                  = "Tile-Matching / Block"
        m["Toss"]                  = "Tile-Matching / Block"
        m["Match"]                 = "Tile-Matching / Block"
        m["Outline"]               = "Tile-Matching / Block"
        m["Breakout"]              = "Tile-Matching / Block"
        m["Ball & Paddle"]         = "Tile-Matching / Block"
        m["Blocks"]                = "Tile-Matching / Block"

        m["Board Game"]            = "Card & Board"
        m["Board"]                 = "Card & Board"
        m["Card"]                  = "Card & Board"
        m["Cards"]                 = "Card & Board"
        m["Tabletop"]              = "Card & Board"
        m["Mahjong"]               = "Card & Board"
        m["Hanafuda"]              = "Card & Board"
        m["Othello - Reversi"]     = "Card & Board"
        m["Cards & Tiles"]         = "Card & Board"

        m["Maze"]                  = "Logic Puzzle"
        m["Sliding"]               = "Logic Puzzle"
        m["Reconstruction"]        = "Logic Puzzle"
        m["Misc."]                 = "Logic Puzzle"

        m["Quiz"]                  = "Trivia / Quiz"
        m["Questions in English"]  = "Trivia / Quiz"
        m["Questions in Japanese"] = "Trivia / Quiz"

        // ── Casual ──────────────────────────────────────────
        m["Action"]                = "Arcade / Single Screen"
        m["Arcade"]                = "Arcade / Single Screen"
        m["Field"]                 = "Arcade / Single Screen"
        m["Gallery"]               = "Arcade / Single Screen"
        m["Collect"]               = "Arcade / Single Screen"
        m["Collect & Put"]         = "Arcade / Single Screen"
        m["Digging"]               = "Arcade / Single Screen"
        m["Defeat Enemies"]        = "Arcade / Single Screen"
        m["Fighter"]               = "Arcade / Single Screen"
        m["Surround"]              = "Arcade / Single Screen"
        m["Escape"]                = "Arcade / Single Screen"
        m["Cross"]                 = "Arcade / Single Screen"
        m["Ladders"]               = "Arcade / Single Screen"
        m["Paint"]                 = "Arcade / Single Screen"
        m["Move and Sort"]         = "Arcade / Single Screen"
        m["Integrate"]             = "Arcade / Single Screen"
        m["Jump and Touch"]        = "Arcade / Single Screen"
        m["Change Surface"]        = "Arcade / Single Screen"

        m["Party"]                 = "Party / Minigames"
        m["Party / Minigames"]     = "Party / Minigames"
        m["Mini-Games"]            = "Party / Minigames"
        m["Multiplay"]             = "Party / Minigames"
        m["Casual"]                = "Party / Minigames"
        m["Casual Game"]           = "Party / Minigames"
        m["Casino"]                = "Party / Minigames"
        m["Gambling"]              = "Party / Minigames"

        m["Educational"]           = "Educational"
        m["Education"]             = "Educational"

        // ── Adventure ───────────────────────────────────────
        m["Adventure"]             = "Point-and-Click"
        m["Point & Click"]         = "Point-and-Click"
        m["Point-and-Click"]       = "Point-and-Click"
        m["Text Adventure"]        = "Interactive Fiction"
        m["Interactive Fiction"]   = "Interactive Fiction"

        m["Visual Novel"]          = "Visual Novel"

        // ── Others ──────────────────────────────────────────
        m["Music"]                 = "Rhythm / Music"
        m["Music / Dancing"]       = "Rhythm / Music"
        m["Music Game"]            = "Rhythm / Music"
        m["Instruments"]           = "Rhythm / Music"
        m["Dancing"]               = "Rhythm / Music"
        m["Rhythm"]                = "Rhythm / Music"

        m["Pinball"]               = "Pinball"

        m["Various"]               = "Utilities / Test ROMs"
        m["Utilities"]             = "Utilities / Test ROMs"
        m["Test"]                  = "Utilities / Test ROMs"

        // Unmapped raw genres that don't belong to a specific Tier 2 subgenre
        // are kept as-is in detailed mode (identity). This includes:
        // Compilation, Horror, MMO, Sandbox, etc.

        return m
    }()

    /// Minimal preset: maps raw genre strings to Tier 1 display names.
    static let minimalMappings: [String: String] = {
        var m: [String: String] = [:]

        // ── Action ──────────────────────────────────────────
        let action: [String] = [
            "Action", "Arcade", "Action / Platform",
            "Fighting", "Fighter", "Versus", "2.5D", "2D", "Vertical", "Field",
            "Beat'em Up", "Beat 'em Up", "Fighter Scrolling", "Shooter Scrolling", "Brawler",
            "Shooter", "Shoot'em Up", "Shoot 'em Up", "Shoot 'em Up (Shmup)",
            "Lightgun Shooter", "Light Gun", "Gun",
            "Stealth",
            "Hack and Slash",
            "Walking", "Commando", "Run and Gun",
            "First-Person Shooter", "Flying 1st Person", "Driving 1st Person",
            "Arcade / Single Screen",
            "Flying Vertical", "Flying Horizontal", "Misc. Vertical", "Misc. Horizontal",
            "Driving Vertical", "Driving Horizontal", "Driving Diagonal",
            "1st Person", "Flying 1st Person", "Driving 1st Person",
            "Flying (chase view)", "Driving (chase view)",
            "3rd Person",
            "Shooter", "Shooter Small", "Shooter Large",
            "Shooter / Flying Vertical", "Shooter / Flying Horizontal",
            "Shooter / Gallery", "Shooter / Gun", "Shooter / Field",
            "Shooter / Walking", "Shooter / Driving",
            "Shooter / 1st Person", "Shooter / 3rd Person",
            "Shooter / Flying (chase view)", "Shooter / Driving (chase view)",
            "Shooter / Misc. Vertical", "Shooter / Misc. Horizontal",
            "Shooter / Versus",
            "Fighter / Versus", "Fighter / 2.5D", "Fighter / 2D", "Fighter / Vertical",
            "Fighter / Field", "Fighter / Misc.", "Fighter / Driving Vertical",
        ]
        for g in action { m[g] = "Action" }

        // ── RPG ─────────────────────────────────────────────
        let rpg: [String] = [
            "Role-playing (RPG)", "Role-Playing", "RPG",
            "Action RPG", "Tactical RPG", "Dungeon Crawler",
            "Turn-Based RPG",
        ]
        for g in rpg { m[g] = "RPG" }

        // ── Platformer ──────────────────────────────────────
        let platformer: [String] = [
            "Platform", "Platformer", "2D Platformer",
            "Run Jump", "Run, Jump & Scrolling", "Run Jump & Scrolling",
            "Climbing", "Building",
            "Platform / Run Jump", "Platform / Run, Jump & Scrolling",
            "Platform / Shooter Scrolling", "Platform / Fighter Scrolling",
            "Platform / Shooter", "Platform / Fighter",
        ]
        for g in platformer { m[g] = "Platformer" }

        // ── Sports ──────────────────────────────────────────
        let sports: [String] = [
            "Sports", "Sports with Animals",
            "Racing", "Driving",
            "Race", "Race Track", "Race 1st Person", "Race (chase view)",
            "Motorbike", "Boat", "Demolition Derby", "FireTruck Guide",
            "Baseball", "Soccer", "Football", "Basketball", "Hockey",
            "Volleyball", "Rugby Football", "Handball",
            "Tennis", "Golf", "Bowling", "Pool", "Darts",
            "Skiing", "Skateboarding", "Track & Field", "Horse Racing",
            "Boxing", "Wrestling", "Armwrestling", "Sumo", "Bull Fighting",
            "Fishing", "Hunting and Fishing",
            "Hang Gliding",
            "Sports / Baseball", "Sports / Soccer", "Sports / Football",
            "Sports / Basketball", "Sports / Tennis", "Sports / Golf",
            "Sports / Bowling", "Sports / Wrestling", "Sports / Boxing",
            "Sports / Hockey", "Sports / Pool", "Sports / Track & Field",
            "Sports / Skiing", "Sports / Skateboarding", "Sports / Volleyball",
            "Sports / Darts", "Sports / Fishing", "Sports / Horse Racing",
            "Sports / Misc.", "Sports / Sumo", "Sports / Rugby Football",
            "Sports / Armwrestling", "Sports / Bull Fighting",
            "Driving / Race", "Driving / Race Track", "Driving / Race 1st Person",
            "Driving / Race (chase view)", "Driving / Motorbike",
            "Driving / Demolition Derby", "Driving / Misc.", "Driving / Boat",
            "Driving / FireTruck Guide",
            "Combat Sports", "Team Sports", "Individual Sports", "Extreme Sports",
            "Racing / Driving", "Hunting and Fishing",
        ]
        for g in sports { m[g] = "Sports" }

        // ── Casual ──────────────────────────────────────────
        let casual: [String] = [
            "Casual", "Casual Game",
            "Party", "Mini-Games", "Multiplay",
            "Casino", "Gambling",
            "Party / Minigames",
            "Ball & Paddle", "Breakout",
            "Jump and Touch",
            "Casino / Cards",
        ]
        for g in casual { m[g] = "Casual" }

        // ── Puzzle ──────────────────────────────────────────
        let puzzle: [String] = [
            "Puzzle", "Quiz",
            "Board Game", "Board", "Tabletop",
            "Drop", "Toss", "Match", "Outline", "Blocks", "Sliding",
            "Reconstruction", "Maze", "Digging", "Collect", "Collect & Put",
            "Defeat Enemies", "Surround", "Escape", "Cross", "Ladders",
            "Paint", "Move and Sort", "Integrate",
            "Card", "Cards", "Cards & Tiles", "Mahjong", "Hanafuda", "Othello - Reversi",
            "Puzzle / Drop", "Puzzle / Match", "Puzzle / Toss",
            "Puzzle / Maze", "Puzzle / Outline", "Puzzle / Sliding",
            "Puzzle / Reconstruction", "Puzzle / Misc.",
            "Questions in English", "Questions in Japanese",
            "Tile-Matching / Block", "Card & Board", "Logic Puzzle", "Trivia / Quiz",
            "Tabletop / Mahjong", "Tabletop / Hanafuda", "Tabletop / Othello - Reversi",
            "Tabletop / Misc.",
            "Ball & Paddle / Breakout", "Ball & Paddle / Jump and Touch",
            "Maze / Shooter Small", "Maze / Shooter Large", "Maze / Collect",
            "Maze / Collect & Put", "Maze / Surround", "Maze / Digging",
            "Maze / Driving", "Maze / Defeat Enemies", "Maze / Outline",
            "Maze / Ladders", "Maze / Escape", "Maze / Cross",
            "Maze / Paint", "Maze / Blocks", "Maze / Move and Sort",
            "Maze / Integrate", "Maze / Change Surface", "Maze / Fighter",
        ]
        for g in puzzle { m[g] = "Puzzle" }

        // ── Strategy ────────────────────────────────────────
        let strategy: [String] = [
            "Strategy",
            "Real-Time Strategy", "Real Time Strategy",
            "Turn-Based Strategy", "Turn Based Strategy",
            "Tactics", "Tactical Strategy",
            "Tower Defense", "Wargame",
        ]
        for g in strategy { m[g] = "Strategy" }

        // ── Simulation ──────────────────────────────────────
        let simulation: [String] = [
            "Simulation",
            "Flight Simulator", "Vehicle Simulation", "Flight",
            "Life Simulation", "Life / Pet Sim",
            "Construction and Management Simulation", "Management",
            "Management / Tycoon", "Flight / Vehicle Sim",
        ]
        for g in simulation { m[g] = "Simulation" }

        // ── Adventure ───────────────────────────────────────
        let adventure: [String] = [
            "Adventure",
            "Point & Click", "Point-and-Click",
            "Visual Novel",
            "Text Adventure", "Interactive Fiction",
            "Adventure / Point & Click", "Adventure / Point & Click / Education",
            "Adventure / Point & Click / Role-Playing",
        ]
        for g in adventure { m[g] = "Adventure" }

        // ── Others ──────────────────────────────────────────
        let others: [String] = [
            "Educational", "Education",
            "Compilation", "Various",
            "Music", "Music / Dancing", "Music Game", "Instruments", "Dancing", "Rhythm",
            "Pinball",
            "MMO", "Massively Multiplayer",
            "Sandbox",
            "Utilities", "Test",
            "MultiGame / Compilation", "MultiGame / Mini-Games",
            "Utilities / Test ROMs", "Rhythm / Music",
            "Electromechanical / Misc.",
        ]
        for g in others { m[g] = "Others" }

        return m
    }()
}
