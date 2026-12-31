import Foundation
import CryptoKit

@MainActor
class SlangPresetDiscoveryService: ObservableObject {
    static let shared = SlangPresetDiscoveryService()

    /// Presets under libretro's curated `presets/` folder (fully-composed, console-ready looks).
    /// These are surfaced first in the picker as the "Curated" set.
    static let curatedFolderPath = "presets"

    /// Relative paths of `.slangp` files that the discovery service does NOT
    /// surface in the picker. These are reference fragments or build-block
    /// presets that fail to parse standalone (they resolve shader paths
    /// relative to a different directory than they live in, expecting to be
    /// pulled in by a parent preset that overrides their `shaderN` lines).
    /// Surfacing them only produces silent errors when the user taps the row.
    private static let excludedRelativePaths: Set<String> = [
        // crt/crt-effects/ fragments: paths resolve wrong relative to their
        // own location (e.g. `../stock.slang` resolves to `crt/stock.slang`
        // which does not exist; the real file is at the slang-shaders root).
        "crt/crt-effects/glow_trails.slangp",
        "crt/crt-effects/ray_traced_curvature.slangp",
        "crt/crt-effects/royale-curve-append.slangp",
    ]

    /// Returns true if `relPath` (relative to `slang-shaders/`) should be
    /// excluded from the picker.
    private static nonisolated func isExcludedSlangp(relPath: String) -> Bool {
        if excludedRelativePaths.contains(relPath) { return true }
        // Everything under `bezel/uborder/base_presets/` is a #reference
        // fragment — top-level user-loadable uborder presets live one
        // directory up (under `bezel/uborder/`) and pull these in via
        // `#reference "base_presets/..."`. Surfacing fragments standalone
        // in the picker only produces silent parse failures.
        if relPath.hasPrefix("bezel/uborder/base_presets/") { return true }
        return false
    }

    @Published private(set) var presets: [SlangPreset] = []
    @Published private(set) var categories: [String] = []
    /// True while the background directory scan is still running. The picker
    /// shows a loading row instead of "no shaders found" in that window.
    @Published private(set) var isScanning = true

    // MARK: - Derived caches
    // The bundled tree holds ~2,500 .slangp presets. Views call curatedPresets /
    // presetsByGroup() multiple times PER RENDER, so these are rebuilt once after
    // each scan instead of being recomputed with path-component parsing per call.
    private var cachedCuratedPresets: [SlangPreset] = []
    private var cachedGroups: [(group: String, presets: [SlangPreset])] = []
    private var indexByPath: [String: SlangPreset] = [:]
    private var indexByRelPath: [String: SlangPreset] = [:]

    private init() {
        // The bundled slang-shaders tree holds 5,000+ files. Enumerating it on
        // the main thread froze the shader picker for seconds on first open;
        // the scan now runs detached and publishes when done.
        Task.detached(priority: .userInitiated) { [weak self] in
            var allPresets: [SlangPreset] = []
            if let bundled = Self.scanBundledSlangShaders() {
                allPresets.append(contentsOf: bundled)
            }
            allPresets.append(contentsOf: Self.scanUserSlangPresets())
            let categories = Array(Set(allPresets.map { $0.category })).sorted()

            await MainActor.run {
                guard let self else { return }
                self.presets = allPresets
                self.categories = categories
                self.rebuildDerivedCaches()
                self.isScanning = false
            }
        }
    }

    /// Rebuilds all derived lookups in ONE pass over the preset list.
    /// Called only when `presets` is assigned, never per render.
    private func rebuildDerivedCaches() {
        var curated: [SlangPreset] = []
        curated.reserveCapacity(presets.count / 4)
        var byPath: [String: SlangPreset] = [:]
        byPath.reserveCapacity(presets.count)
        var byRelPath: [String: SlangPreset] = [:]
        byRelPath.reserveCapacity(presets.count)

        for preset in presets {
            byPath[preset.path.path] = preset
            if let relPath = relativePath(for: preset.path) {
                byRelPath[relPath] = preset
                if relPath.hasPrefix(Self.curatedFolderPath + "/") {
                    curated.append(preset)
                }
            }
        }

        var grouped = Dictionary(grouping: presets) { $0.group }
            .map { ($0.key, $0.value) }
        grouped.sort { $0.0 < $1.0 }

        cachedCuratedPresets = curated
        cachedGroups = grouped
        indexByPath = byPath
        indexByRelPath = byRelPath
    }

    func scanForPresets() {
        // Public rescan entry point; same background-scan flow as init().
        Task.detached(priority: .userInitiated) { [weak self] in
            var allPresets: [SlangPreset] = []
            if let bundled = Self.scanBundledSlangShaders() {
                allPresets.append(contentsOf: bundled)
            }
            allPresets.append(contentsOf: Self.scanUserSlangPresets())
            let categories = Array(Set(allPresets.map { $0.category })).sorted()

            await MainActor.run {
                guard let self else { return }
                self.presets = allPresets
                self.categories = categories
                self.rebuildDerivedCaches()
                self.isScanning = false
            }
        }
    }

    var curatedPresets: [SlangPreset] {
        cachedCuratedPresets
    }

    private nonisolated func relativePath(for url: URL) -> String? {
        let components = url.pathComponents
        guard let idx = components.lastIndex(of: "slang-shaders"),
              idx + 1 < components.count else { return nil }
        return components[(idx + 1)...].joined(separator: "/")
    }

    func presetsByGroup() -> [(group: String, presets: [SlangPreset])] {
        cachedGroups
    }

    func presetsByCategory() -> [(category: String, presets: [SlangPreset])] {
        let grouped = Dictionary(grouping: presets) { $0.category }
        return grouped.map { ($0.key, $0.value) }
            .sorted { $0.category < $1.category }
    }

    func presets(for category: String) -> [SlangPreset] {
        presets.filter { $0.category == category }
    }

    /// O(1) lookup by absolute path (replaces the former O(n) `.first(where:)`
    /// scans that ran per row render in the picker and sidebar).
    func preset(forPath path: String) -> SlangPreset? {
        indexByPath[path]
    }

    /// Resolves a stored slang preset reference to a discovered preset.
    /// Selections are stored as absolute paths, which stop resolving when
    /// the app bundle moves or the bundled slang-shaders tree changes
    /// between app updates. Fall back to matching the path after the
    /// `slang-shaders` root component so the selection survives (issue #41).
    func preset(forStoredPath storedPath: String) -> SlangPreset? {
        if let exact = indexByPath[storedPath] {
            return exact
        }
        if !presets.isEmpty, let storedRelative = relativePath(for: URL(fileURLWithPath: storedPath)),
           let match = indexByRelPath[storedRelative] {
            return match
        }
        // The background scan may still be in flight (empty index) right after
        // launch — game launching and ShaderManager's default-preset activation
        // must not silently miss a slang selection because of it. If the file
        // exists on disk, build a minimal preset on the spot; the full entry
        // replaces it once the scan publishes.
        if presets.isEmpty, FileManager.default.fileExists(atPath: storedPath) {
            return Self.makeFallbackPreset(path: URL(fileURLWithPath: storedPath))
        }
        return nil
    }

    /// Minimal stand-in preset used while the background scan is still running.
    private static nonisolated func makeFallbackPreset(path: URL) -> SlangPreset {
        let basename = path.deletingPathExtension().lastPathComponent
        var hasher = SHA256()
        hasher.update(data: Data(path.path.utf8))
        let idHex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return SlangPreset(
            id: "slang-\(basename)-\(String(idHex.prefix(16)))",
            name: basename,
            path: path,
            parameters: [],
            parameterDefaults: [:],
            category: "slang",
            group: "slang",
            recommendedSystems: []
        )
    }

    private nonisolated static func scanBundledSlangShaders() -> [SlangPreset]? {
        guard let resourcePath = Bundle.main.resourcePath else {
            LoggerService.error(category: "Slang", "scanBundledSlangShaders: Bundle.main.resourcePath is nil")
            return nil
        }
        let slangDir = (resourcePath as NSString).appendingPathComponent("slang-shaders")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: slangDir, isDirectory: &isDir), isDir.boolValue else {
            LoggerService.error(category: "Slang", "scanBundledSlangShaders: bundled slang-shaders directory missing at \(slangDir) — slang presets will be empty until the submodule is restored")
            return nil
        }
        return scanSlangpFiles(in: URL(fileURLWithPath: slangDir))
    }

    private nonisolated static func scanUserSlangPresets() -> [SlangPreset] {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("TruchiEmu/SlangPresets", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            LoggerService.warning(category: "Slang", "scanUserSlangPresets: failed to create user directory at \(dir.path): \(error.localizedDescription)")
        }
        return scanSlangpFiles(in: dir)
    }

    private nonisolated static func scanSlangpFiles(in directory: URL) -> [SlangPreset] {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return []
        }
        var raw: [(url: URL, basename: String, category: String, group: String, relPath: String, recommendedSystems: [String])] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "slangp" else { continue }
            let basename = fileURL.deletingPathExtension().lastPathComponent

            let components = fileURL.pathComponents
            let category: String
            var group: String
            let relPath: String
            if let idx = components.lastIndex(of: "slang-shaders"), idx + 1 < components.count {
                category = components[idx + 1]
                relPath = components[(idx + 1)...].joined(separator: "/")
                // Skip reference fragment / build-block presets that fail to
                // parse standalone. See `isExcludedSlangp(relPath:)` for the
                // rationale. Skipping here keeps them out of the picker and
                // out of the duplicate-basename disambiguation pass below.
                if Self.isExcludedSlangp(relPath: relPath) { continue }
                let rest = components[(idx + 1)...]
                if category == Self.curatedFolderPath {
                    group = rest.count > 2 ? "presets/\(rest[rest.startIndex + 1])" : "presets"
                } else {
                    group = category
                }
            } else {
                category = "slang"
                group = "slang"
                relPath = basename
            }

            let recommendedSystems = category == Self.curatedFolderPath
                ? SlangPreset.keywordsToSystems(basename)
                : []

            raw.append((url: fileURL, basename: basename, category: category, group: group, relPath: relPath, recommendedSystems: recommendedSystems))
            // Do NOT call `enumerator.skipDescendants()` here. On a file it
            // makes the enumerator skip later entries, which hid ~840 presets
            // (for example all of `presets/pixel_transparency/`) from the picker.
        }

        // Detect bare-name collisions so we can disambiguate display names.
        // The bundled slang-shaders tree has ~429 duplicate basenames
        // (mostly `.slangp` presets under `bezel/Mega_Bezel/Presets/`),
        // which make the picker unusable without disambiguation.
        let basenameCounts = Dictionary(raw.map { ($0.basename, 1) }, uniquingKeysWith: +)

        var results: [SlangPreset] = []
        results.reserveCapacity(raw.count)
        for item in raw {
            // Use the immediate parent folder (the one inside the category
            // tree) to disambiguate, falling back to bare basename.
            let displayName: String
            if basenameCounts[item.basename, default: 0] > 1 {
                let parent = item.url.deletingLastPathComponent().lastPathComponent
                if parent == "slang-shaders" || parent.isEmpty {
                    displayName = "\(item.basename) (\(item.category))"
                } else {
                    displayName = "\(item.basename) (\(parent))"
                }
            } else {
                displayName = item.basename
            }

            // Stable id: SHA-256 of the relative path, truncated. Replaces
            // the earlier `URL.hashValue` (randomized per process) so ids
            // survive app restarts and SwiftData/SavedShaderPreset lookups.
            var hasher = SHA256()
            hasher.update(data: Data(item.relPath.utf8))
            let idHex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            let id = "slang-\(item.basename)-\(String(idHex.prefix(16)))"

            results.append(SlangPreset(
                id: id,
                name: displayName,
                path: item.url,
                parameters: [],
                parameterDefaults: [:],
                category: item.category,
                group: item.group,
                recommendedSystems: item.recommendedSystems
            ))
        }
        return results
    }
}
