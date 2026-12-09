// Minimal stand-ins for the app types that `SimilarGamesEngine` and
// `MetadataMergeService` use.
//
// The harness compiles the real engine files. These types keep the same API
// as the app types, so the harness measures the real behaviour.

import Foundation

struct ROMMetadata: Codable, Hashable {
    var genre: String?
    var publisher: String?
    var developer: String?
    var description: String?
    var title: String?
    var releaseDate: String?
    var players: Int = 1
    var year: String?
    var crc32: String?
    var esrbRating: String?
    var cooperative: Bool = false
    var rating: Double?
    var series: String?
    var subgenres: String?
    var tags: String?
    var igdbGameID: Int?
    var similarGameIDs: [String: [Int]]?
    var metadataSources: [String: String]?
}

struct ROM: Identifiable, Codable, Hashable, Sendable {
    var id: UUID = UUID()
    var name: String
    var path: URL
    var systemID: String?
    var isBios: Bool = false
    var isHidden: Bool = false
    var category: String = "game"
    var mameRomType: String?
    var switchContentType: String?
    var displayName: String = ""
    var metadata: ROMMetadata?
    var raGameId: Int?

    var isSwitchAddOn: Bool {
        systemID == "switch" && (switchContentType == "update" || switchContentType == "dlc")
    }
}

enum SystemType: String {
    case console
    case handheld
    case computer
    case arcade

    static func type(forSystemID id: String) -> SystemType {
        if handheldIDs.contains(id) { return .handheld }
        if arcadeIDs.contains(id) { return .arcade }
        if computerIDs.contains(id) { return .computer }
        return .console
    }

    private static let handheldIDs: Set<String> = [
        "gb", "gbc", "gba", "nds", "3ds",
        "gamegear", "lynx", "ngp", "ngpc", "wonderswan", "wonderswancolor",
        "virtual_boy", "pokemon_mini", "tamagotchi", "supervision", "segapico",
        "p2000t", "mega_duck", "J2ME", "arduboy", "ti_83", "chip_8",
        "psp", "psvita",
    ]

    private static let arcadeIDs: Set<String> = [
        "mame", "fba", "neogeo", "dice", "mess", "hbmame",
        "daphne", "laserdisc", "arcadia", "syobonaction", "jumpnbump",
        "bomberman", "redbook", "gong",
    ]

    private static let computerIDs: Set<String> = [
        "dos", "scummvm", "amiga", "commodore_amiga", "mac68k", "atari_st", "apple_ii",
        "commodore_64", "commodore_c128", "commodore_c64", "commodore_c64_supercpu",
        "commodore_c64dtv", "commodore_cbm2", "commodore_cbm5x0", "commodore_pet",
        "commodore_plus4", "commodore_vic20",
        "zx_spectrum", "zx81", "msx", "sharp_x1", "sharp_x68000",
        "pc_88", "pc_98", "pcxt", "bbcmicro", "cpc", "ep128",
        "tic80", "pico8", "uzebox", "uxn", "lowresnx", "wasm4",
        "craft", "chailove", "2048", "puzzlescript", "bgdi",
        "nxengine", "openlara", "wolfenstein3d", "doom", "doom_3",
        "quake_1", "quake_2", "quake_3", "xrick", "dinothewurm", "vircon32",
        "zmachine", "onscripter", "onsyuri", "doukutsu-rs", "sdlpal",
        "rvvm", "uw8", "cruzes", "anarch", "superbroswar", "vaporspec",
        "music", "game_music",
    ]
}
