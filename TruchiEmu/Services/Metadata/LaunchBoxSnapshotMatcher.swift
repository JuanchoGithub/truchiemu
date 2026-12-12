import Foundation

/// The matching rules of the LaunchBox snapshot.
///
/// The rules live outside the main actor, so the service and the test
/// harness use the same code.
enum LaunchBoxSnapshotMatcher {

    /// The name of a game or a platform with only letters and numbers.
    static func normalize(_ raw: String) -> String {
        raw.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// The words of a search query.
    static func searchTokens(_ raw: String) -> [String] {
        normalize(raw)
            .split(separator: " ")
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    /// The name of a game without the region tag and without the number of
    /// the disk.
    static func stripTags(_ raw: String) -> String {
        var result = raw
        let pairs: [(Character, Character)] = [("(", ")"), ("[", "]"), ("{", "}")]
        for (open, close) in pairs {
            guard let start = result.firstIndex(of: open),
                  let end = result[start...].firstIndex(of: close)
            else { continue }
            result.removeSubrange(start...end)
        }
        return result
    }

    /// The game of the snapshot that matches a name and a platform.
    ///
    /// The method looks for the exact name of the platform. The method then
    /// looks for a platform with a similar name.
    static func games(
        for platform: String,
        in index: [String: [LaunchBoxSnapshotEntry]]
    ) -> [LaunchBoxSnapshotEntry] {
        let key = normalize(platform)
        if let exact = index[key], !exact.isEmpty { return exact }

        for (name, games) in index where !games.isEmpty {
            if name.contains(key) || key.contains(name) { return games }
        }
        return []
    }

    /// The game of the snapshot that matches a name and a platform.
    static func entry(
        for name: String,
        platform: String,
        in index: [String: [LaunchBoxSnapshotEntry]]
    ) -> LaunchBoxSnapshotEntry? {
        let games = games(for: platform, in: index)
        guard !games.isEmpty else { return nil }

        let query = normalize(name)
        guard !query.isEmpty else { return nil }

        if let exact = games.first(where: { $0.normalizedName == query }) {
            return exact
        }
        // The name of the file can have a region tag. The snapshot holds the
        // name without the tag.
        let stem = normalize(stripTags(name))
        if let exact = games.first(where: { $0.normalizedName == stem }) {
            return exact
        }
        if let loose = games.first(where: { $0.normalizedName.contains(stem) || stem.contains($0.normalizedName) }) {
            return loose
        }
        // The source can write the name of a game with or without a space.
        // The comparison without the spaces finds both forms.
        let compact = stem.replacingOccurrences(of: " ", with: "")
        if let compactMatch = games.first(where: {
            $0.normalizedName.replacingOccurrences(of: " ", with: "") == compact
        }) {
            return compactMatch
        }
        return games.first { game in
            let name = game.normalizedName.replacingOccurrences(of: " ", with: "")
            return name.contains(compact) || compact.contains(name)
        }
    }
}
