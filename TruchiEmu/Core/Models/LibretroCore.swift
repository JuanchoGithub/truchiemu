import Foundation

// Rich metadata for known cores, used to show descriptions and recommendations in the UI.
struct CoreMetadata {
    let displayName: String
    let version: String
    let description: String
    let recommendation: String?  // e.g. "Recommended for most users"
}

enum CoreSource: String, Codable {
    case buildbot
    case custom
}

struct LibretroCore: Identifiable, Codable, Hashable {
    var id: String                    // e.g. "nestopia_libretro"
    var displayName: String
    var systemIDs: [String]
    var installedVersions: [CoreVersion]
    var activeVersionTag: String?
    var isDownloading: Bool = false
    var downloadProgress: Double = 0
    var source: CoreSource = .buildbot
    var originURL: URL? = nil

    var activeVersion: CoreVersion? {
        if let tag = activeVersionTag, let match = installedVersions.first(where: { $0.tag == tag }) {
            return match
        }
        let valid = installedVersions.filter { FileManager.default.fileExists(atPath: $0.dylibPath.path) }
        return valid.last ?? installedVersions.last
    }

    var isInstalled: Bool { !installedVersions.isEmpty }
    var isCustom: Bool { source == .custom }

    enum CodingKeys: String, CodingKey {
        case id, displayName, systemIDs, installedVersions, activeVersionTag
        case isDownloading, downloadProgress, source, originURL
    }

    init(id: String, displayName: String, systemIDs: [String], installedVersions: [CoreVersion], activeVersionTag: String? = nil, isDownloading: Bool = false, downloadProgress: Double = 0, source: CoreSource = .buildbot, originURL: URL? = nil) {
        self.id = id
        self.displayName = displayName
        self.systemIDs = systemIDs
        self.installedVersions = installedVersions
        self.activeVersionTag = activeVersionTag
        self.isDownloading = isDownloading
        self.downloadProgress = downloadProgress
        self.source = source
        self.originURL = originURL
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        displayName = try c.decode(String.self, forKey: .displayName)
        systemIDs = try c.decodeIfPresent([String].self, forKey: .systemIDs) ?? []
        installedVersions = try c.decodeIfPresent([CoreVersion].self, forKey: .installedVersions) ?? []
        activeVersionTag = try c.decodeIfPresent(String.self, forKey: .activeVersionTag)
        isDownloading = try c.decodeIfPresent(Bool.self, forKey: .isDownloading) ?? false
        downloadProgress = try c.decodeIfPresent(Double.self, forKey: .downloadProgress) ?? 0
        source = try c.decodeIfPresent(CoreSource.self, forKey: .source) ?? .buildbot
        originURL = try c.decodeIfPresent(URL.self, forKey: .originURL)
    }

    // Returns metadata for this core if available.
    var metadata: CoreMetadata {
        let baseID = id.replacingOccurrences(of: "_libretro", with: "")
        return LibretroCore.knownCoreMetadata[baseID]
            ?? CoreMetadata(displayName: displayName, version: "?", description: "Community-maintained libretro core.", recommendation: nil)
    }

    // Static lookup table of known core metadata with human-readable descriptions.
    static let knownCoreMetadata: [String: CoreMetadata] = [
        // MAME variants
        "mame2000": CoreMetadata(
            displayName: "MAME 2000 (0.37b5)",
            version: "0.37b5",
            description: "Oldest MAME snapshot. Best for older or less powerful hardware. Fewer games supported but very lightweight.",
            recommendation: nil
        ),
        "mame2003": CoreMetadata(
            displayName: "MAME 2003 (0.78)",
            version: "0.78",
            description: "Classic MAME snapshot with wide game compatibility and balanced performance. The community standard for many years.",
            recommendation: nil
        ),
        "mame2003_plus": CoreMetadata(
            displayName: "MAME 2003-Plus (0.78+)",
            version: "0.78+",
            description: "Enhanced MAME 2003 with bug fixes, improved compatibility, better accuracy, and additional game support.",
            recommendation: "Recommended for most users"
        ),
        "mame2010": CoreMetadata(
            displayName: "MAME 2010 (0.139)",
            version: "0.139",
            description: "Newer MAME snapshot supporting more games with better accuracy. Requires more powerful hardware.",
            recommendation: nil
        ),
        "mame": CoreMetadata(
            displayName: "MAME (Current)",
            version: "Latest",
            description: "The latest MAME version. Best compatibility and accuracy for rare/complex arcade games. Most demanding on hardware.",
            recommendation: "Best compatibility, requires modern hardware"
        ),
        "suyu": CoreMetadata(
            displayName: "suyu (Switch)",
            version: "Custom",
            description: "Custom Switch core. Vulkan renderer runs headless inside the core. Needs keys and firmware in the System folder.",
            recommendation: nil
        ),
    ]
}

struct CoreVersion: Codable, Hashable, Identifiable {
    var id: String { dylibPath.absoluteString }
    var version: String // e.g. "v0.5.0-nightly-20260428"
    var buildDate: String // Build date from buildbot
    var dylibPath: URL
    var downloadedAt: Date
    var remoteURL: URL?
    var isActive: Bool = false // NEW: is this the current active version

    // Backwards compatibility: compute tag for existing cores
    var tag: String {
        // Simple concatenation of version and build date
        return version + "-" + buildDate
    }
}

struct RemoteCoreInfo: Identifiable, Codable {
    var id: String { coreID }
    var coreID: String // filename without _libretro.dylib.zip suffix stripped
    var fileName: String // e.g. "nestopia_libretro.dylib.zip"
    var downloadURL: URL
    var systemIDs: [String]
    var displayName: String
    var version: String? // Parsed from .info file or build date
    /// File extensions this core supports, from libretro-core-info .info file (e.g. ["exe","com","bat"]).
    var validExtensions: [String] = []
    var source: CoreSource = .buildbot

    enum CodingKeys: String, CodingKey {
        case coreID, fileName, downloadURL, systemIDs, displayName, version, validExtensions, source
    }

    init(coreID: String, fileName: String, downloadURL: URL, systemIDs: [String], displayName: String, version: String? = nil, validExtensions: [String] = [], source: CoreSource = .buildbot) {
        self.coreID = coreID
        self.fileName = fileName
        self.downloadURL = downloadURL
        self.systemIDs = systemIDs
        self.displayName = displayName
        self.version = version
        self.validExtensions = validExtensions
        self.source = source
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        coreID = try c.decode(String.self, forKey: .coreID)
        fileName = try c.decode(String.self, forKey: .fileName)
        downloadURL = try c.decode(URL.self, forKey: .downloadURL)
        systemIDs = try c.decodeIfPresent([String].self, forKey: .systemIDs) ?? []
        displayName = try c.decode(String.self, forKey: .displayName)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        validExtensions = try c.decodeIfPresent([String].self, forKey: .validExtensions) ?? []
        source = try c.decodeIfPresent(CoreSource.self, forKey: .source) ?? .buildbot
    }

    // Returns metadata for this core if available.
    var metadata: CoreMetadata {
        let baseID = coreID.replacingOccurrences(of: "_libretro", with: "")
        return LibretroCore.knownCoreMetadata[baseID]
        ?? CoreMetadata(displayName: displayName, version: version ?? "?", description: "Community-maintained libretro core.", recommendation: nil)
    }
}
