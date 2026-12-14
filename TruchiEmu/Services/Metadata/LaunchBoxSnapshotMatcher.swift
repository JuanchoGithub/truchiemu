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

    /// The name of a game without all the tags.
    ///
    /// The name of a file can hold more than one tag, for example
    /// "Strider (USA) (Sega Channel)". The method removes every tag.
    static func stripAllTags(_ raw: String) -> String {
        var result = raw
        let pairs: [(Character, Character)] = [("(", ")"), ("[", "]"), ("{", "}")]
        for (open, close) in pairs {
            while let start = result.firstIndex(of: open),
                  let end = result[start...].firstIndex(of: close) {
                result.removeSubrange(start...end)
            }
        }
        return result
    }

    /// The words that name a release and not a different game.
    ///
    /// The words name the region, the language, or the edition of a release.
    static let releaseWords: Set<String> = [
        "usa", "us", "europe", "eu", "japan", "jp", "world", "asia", "korea",
        "southkorea", "brazil", "canada", "australia", "newzealand", "uk",
        "germany", "france", "italy", "spain", "sweden", "netherlands",
        "portugal", "belgium", "switzerland", "austria", "denmark", "finland",
        "norway", "poland", "russia", "china", "hongkong", "taiwan", "india",
        "israel", "mexico", "argentina", "chile", "southafrica", "pal", "ntsc",
        "en", "english", "eng", "german", "french", "italian", "spanish",
        "sega channel", "segachannel", "virtualconsole", "vc", "edition",
        "rev", "revision", "beta", "demo", "prototype", "proto",
        "untranslated", "undub"
    ]

    /// True when the word is a number.
    ///
    /// The word can be a number or a number in Roman letters.
    static func isNumberWord(_ word: String) -> Bool {
        if word.allSatisfy(\.isNumber) { return true }
        let roman = Set(["i", "ii", "iii", "iv", "v", "vi", "vii", "viii", "ix", "x",
                         "xi", "xii", "xiii", "xiv", "xv", "xvi", "xvii", "xviii",
                         "xix", "xx"])
        return roman.contains(word)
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

        // The name of the file can have a region tag. The snapshot holds the
        // name without the tag.
        let stem = normalize(stripAllTags(name))

        // The number 1 names the first game of a series. The source can leave
        // out the number of the game. The rule then uses the game with the
        // earliest date of the release. The rule finds "The Legend of Zelda"
        // for the name "Zelda 1".
        if LaunchBoxNameMatcher.numbers(in: stem) == [1] {
            let candidates = games.map { game in
                LaunchBoxNameMatcher.Candidate(name: game.name,
                                               isAlternate: false,
                                               gameNumbers: LaunchBoxNameMatcher.numbers(in: game.name),
                                               releaseDate: game.releaseDate,
                                               releaseYear: game.releaseYear)
            }
            if let index = LaunchBoxNameMatcher.firstGameIndex(query: stem, in: candidates) {
                return games[index]
            }
        }

        if let exact = games.first(where: { $0.normalizedName == query }) {
            return exact
        }
        if let exact = games.first(where: { $0.normalizedName == stem }) {
            return exact
        }
        // The source can write the name of a game with or without a space.
        // The comparison without the spaces finds both forms.
        let compact = stem.replacingOccurrences(of: " ", with: "")
        if let compactMatch = games.first(where: {
            $0.normalizedName.replacingOccurrences(of: " ", with: "") == compact
        }) {
            return compactMatch
        }

        // The last rule compares the words of the names.
        //
        // The game must have every word of the query. The game must have every
        // number word of the query, because another number means another game.
        // The game must not have a new word, except the words of the release.
        let queryTokens = searchTokens(stem)
        guard !queryTokens.isEmpty else { return nil }
        let queryNumbers = queryTokens.filter { isNumberWord($0) }
        var best: (entry: LaunchBoxSnapshotEntry, extra: Int)?
        for game in games {
            let candidateTokens = searchTokens(stripAllTags(game.name))
            guard !candidateTokens.isEmpty else { continue }
            guard queryNumbers.allSatisfy({ candidateTokens.contains($0) }) else { continue }
            guard queryTokens.allSatisfy({ candidateTokens.contains($0) }) else { continue }
            let extra = candidateTokens.filter { !queryTokens.contains($0) }
            guard extra.allSatisfy({ releaseWords.contains($0) }) else { continue }
            if best == nil || extra.count < best!.extra {
                best = (game, extra.count)
            }
        }
        return best?.entry
    }
}
