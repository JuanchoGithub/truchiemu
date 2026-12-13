import Foundation

/// One game suggested for another game.
///
/// The engine returns the full `ROM` so callers can open the game info window,
/// launch the game, or draw its box art without another library lookup.
struct SimilarGameMatch: Identifiable {
    let rom: ROM
    let score: Double
    /// The strongest signal behind the match, shown to the user.
    let reason: Reason
    /// True when the match rests on a strong signal, such as the fine genre
    /// or a list of related games. A match that rests only on the broad genre
    /// is weak. The weak matches always come after the strong matches.
    let isStrong: Bool

    var id: UUID { rom.id }

    enum Reason {
        case genre
        case subgenre
        case tags
        case developer
        case series
        case publisher
        case year
        case related
    }
}

/// Offline recommendation engine.
///
/// It compares the target game with the rest of the library using metadata the
/// app already holds: the main genre, the fine genre words, the tags, the
/// series, the developer, the publisher, the release year, and the player
/// count. The engine also uses the lists of related games that IGDB and
/// RetroAchievements publish. The system family then reorders the accepted
/// matches, so a game on the same hardware comes first. There is no network
/// call and no external service, so the results work for every system and
/// never consume an API quota.
enum SimilarGamesEngine {

    // MARK: - Weights

    // The fine genre words carry the most weight. The broad genre alone is
    // too wide: every sports game shares it.
    private static let subgenreWeight = 0.34
    private static let tagsWeight = 0.16
    private static let genreWeight = 0.14
    private static let seriesWeight = 0.18
    private static let developerWeight = 0.08
    private static let publisherWeight = 0.03
    private static let yearWeight = 0.04
    private static let playersWeight = 0.03

    /// The list of related games of a source is a strong signal.
    private static let relatedWeight = 0.55

    /// The fine genre words, the series, or an exact studio match must clear
    /// this bar on their own. The broad genre, the publisher, the release
    /// year, and the player count only refine a match.
    private static let minimumScore = 0.12

    // MARK: - Public API

    static func recommendations(
        for target: ROM,
        in library: [ROM],
        limit: Int = 6
    ) -> [SimilarGameMatch] {
        guard limit > 0 else { return [] }

        let targetProfile = Profile(rom: target)
        guard targetProfile.hasSignal else { return [] }

        let targetTitle = normalizedTitle(target.displayName)
        var matches: [SimilarGameMatch] = []

        for candidate in library {
            guard candidate.id != target.id,
                  !candidate.isHidden,
                  !candidate.isBios,
                  candidate.category == "game",
                  !candidate.isSwitchAddOn,
                  candidate.mameRomType == nil || candidate.mameRomType == "game",
                  normalizedTitle(candidate.displayName) != targetTitle
            else { continue }

            let profile = Profile(rom: candidate)
            guard let match = score(target: targetProfile, candidate: profile, rom: candidate) else { continue }
            matches.append(match)
        }

        matches.sort { lhs, rhs in
            // A strong match always comes before a weak match.
            if lhs.isStrong != rhs.isStrong { return lhs.isStrong }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            // Equal scores: keep the list local to the target's system first.
            let lhsSameSystem = lhs.rom.systemID == target.systemID
            let rhsSameSystem = rhs.rom.systemID == target.systemID
            if lhsSameSystem != rhsSameSystem { return lhsSameSystem }
            return lhs.rom.displayName.localizedStandardCompare(rhs.rom.displayName) == .orderedAscending
        }

        // The list must not show the same title twice. The user sees the title
        // and not the system. Two entries with the same title are the same
        // game for the user.
        var seenTitles: Set<String> = []
        var unique: [SimilarGameMatch] = []
        for match in matches {
            let title = normalizedTitle(match.rom.displayName)
            guard title.isEmpty || seenTitles.insert(title).inserted else { continue }
            unique.append(match)
        }

        if unique.count > limit {
            unique.removeLast(unique.count - limit)
        }
        return unique
    }

    // MARK: - Scoring

    private static func score(
        target: Profile,
        candidate: Profile,
        rom: ROM
    ) -> SimilarGameMatch? {
        var total = 0.0
        // The fine genre words, the series, and an exact studio match form the
        // core of a recommendation. The broad genre, the publisher, the year,
        // and the player count only refine it.
        var coreScore = 0.0
        var contributions: [(weight: Double, reason: SimilarGameMatch.Reason)] = []

        // The fine genre words. They name the sport or the kind of game.
        //
        // The measure is the harmonic mean of the two shares. The measure
        // gives a good score when one game names a family and the other
        // names a member of that family. The measure does not give a good
        // score when the two games only share a broad word.
        let subgenreScore = f1(target.subgenres, candidate.subgenres)
        if subgenreScore > 0 {
            let weight = subgenreScore * subgenreWeight
            total += weight
            coreScore += weight
            contributions.append((weight, .subgenre))
        }

        // The tags. They name the theme, the mode, and the view.
        let tagScore = jaccard(target.tags, candidate.tags)
        if tagScore > 0 {
            let weight = tagScore * tagsWeight
            total += weight
            coreScore += weight
            contributions.append((weight, .tags))
        }

        // The broad genre.
        let genreScore = jaccard(target.genres, candidate.genres)
        if genreScore > 0 {
            let weight = genreScore * genreWeight
            total += weight
            contributions.append((weight, .genre))
        }
        if let targetDeveloper = target.developer, let candidateDeveloper = candidate.developer {
            let similarity = companySimilarity(targetDeveloper, candidateDeveloper)
            if similarity > 0 {
                let weight = similarity * developerWeight
                total += weight
                coreScore += weight
                contributions.append((weight, .developer))
            }
        }

        if let targetPublisher = target.publisher, let candidatePublisher = candidate.publisher {
            let similarity = companySimilarity(targetPublisher, candidatePublisher)
            if similarity > 0 {
                let weight = similarity * publisherWeight
                total += weight
                contributions.append((weight, .publisher))
            }
        }

        let seriesSimilarity = seriesSimilarity(target.series, candidate.series)
        if seriesSimilarity > 0 {
            let weight = seriesSimilarity * seriesWeight
            total += weight
            coreScore += weight
            contributions.append((weight, .series))
        }

        if let targetYear = target.year, let candidateYear = candidate.year {
            let difference = abs(targetYear - candidateYear)
            let similarity = max(0, 1 - Double(difference) / 8)
            if similarity > 0 {
                let weight = similarity * yearWeight
                total += weight
                contributions.append((weight, .year))
            }
        }

        total += playerSimilarity(target, candidate) * playersWeight

        // The source says that the games are similar. This signal is strong.
        let isRelated = candidate.isRelated(to: target)
        if isRelated {
            total += relatedWeight
            coreScore += relatedWeight
            contributions.append((relatedWeight, .related))
        }

        // A game of the same broad group is a weak match. The list keeps the
        // match, but the match always comes after the strong matches.
        let isStrong = coreScore >= minimumScore
        guard isStrong || genreScore > 0 else { return nil }

        // System affinity only reorders the matches above the bar. It must not
        // push a candidate over the bar on its own.
        total += systemAffinity(target: target, candidate: candidate)

        let reason = contributions.max { lhs, rhs in
            // When two signals are close, name the more specific one.
            if abs(lhs.weight - rhs.weight) < 0.02 {
                return reasonPriority(lhs.reason) < reasonPriority(rhs.reason)
            }
            return lhs.weight < rhs.weight
        }?.reason ?? .genre
        return SimilarGameMatch(rom: rom, score: total, reason: reason, isStrong: isStrong)
    }

    private static func reasonPriority(_ reason: SimilarGameMatch.Reason) -> Int {
        switch reason {
        case .related: return 6
        case .series: return 5
        case .subgenre: return 4
        case .developer: return 3
        case .tags: return 2
        case .genre: return 1
        case .publisher: return 0
        case .year: return 0
        }
    }

    /// Bonus for a candidate on related hardware. Same system wins, then the
    /// same family. An arcade system ID names the emulator set (MAME, FBNeo,
    /// Neo Geo), not the board, so every arcade entry is a peer.
    private static func systemAffinity(target: Profile, candidate: Profile) -> Double {
        guard let targetSystem = target.systemID,
              let candidateSystem = candidate.systemID,
              let targetType = target.systemType,
              let candidateType = candidate.systemType,
              targetType == candidateType
        else { return 0 }

        if targetType == .arcade { return 0.05 }
        return targetSystem == candidateSystem ? 0.08 : 0.05
    }

    private static func jaccard(_ lhs: Set<String>, _ rhs: Set<String>) -> Double {
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }
        let union = lhs.union(rhs)
        guard !union.isEmpty else { return 0 }
        return Double(lhs.intersection(rhs).count) / Double(union.count)
    }

    /// The harmonic mean of the two shares of the common words.
    ///
    /// The method gives 1 when the two sets hold the same words. The method
    /// gives a low value when the two sets share only one word of many. The
    /// method gives a middle value when one set holds the words of the other
    /// set and more words.
    private static func f1(_ lhs: Set<String>, _ rhs: Set<String>) -> Double {
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }
        let shared = Double(lhs.intersection(rhs).count)
        guard shared > 0 else { return 0 }
        let precision = shared / Double(lhs.count)
        let recall = shared / Double(rhs.count)
        let sum = precision + recall
        guard sum > 0 else { return 0 }
        return 2 * precision * recall / sum
    }

    /// Company names arrive with legal suffixes and generic words. Exact names
    /// score full; a contained name ("Nintendo" vs "Nintendo EAD") scores lower.
    private static func companySimilarity(_ lhs: String, _ rhs: String) -> Double {
        if lhs == rhs { return 1 }
        guard lhs.count >= 4, rhs.count >= 4 else { return 0 }
        let lhsWords = " \(lhs) "
        let rhsWords = " \(rhs) "
        return (lhsWords.contains(rhsWords) || rhsWords.contains(lhsWords)) ? 0.55 : 0
    }

    /// Series names are reduced to their words. Two games of one series share
    /// the words of the name of the series.
    private static func seriesSimilarity(_ lhs: [String], _ rhs: [String]) -> Double {
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }
        let shared = zip(lhs, rhs).prefix { pair in pair.0 == pair.1 }.count
        let shorterCount = min(lhs.count, rhs.count)

        if shared >= shorterCount { return 1 }
        if shared >= 2 { return 0.8 }
        if shared == 1, lhs[0] == rhs[0], lhs[0].count >= 5 { return 0.6 }
        // "Zelda" and "Legend of Zelda" share one franchise word in a different position.
        let lhsWords = Set(lhs)
        let rhsWords = Set(rhs)
        if lhsWords.isSubset(of: rhsWords) || rhsWords.isSubset(of: lhsWords) { return 0.8 }
        return 0
    }

    private static func playerSimilarity(_ lhs: Profile, _ rhs: Profile) -> Double {
        var score = 0.0
        if lhs.cooperative && rhs.cooperative { score += 0.6 }
        if lhs.players >= 2 && rhs.players >= 2 { score += 0.4 }
        return score
    }

    // MARK: - Profile

    private struct Profile {
        /// The broad genre words.
        let genres: Set<String>
        /// The fine genre words under the broad genre.
        let subgenres: Set<String>
        /// The theme, mode, and view words.
        let tags: Set<String>
        let developer: String?
        let publisher: String?
        let series: [String]
        let year: Int?
        let players: Int
        let cooperative: Bool
        let systemID: String?
        let systemType: SystemType?
        /// The IDs that the sources use for this game. The key is the source.
        let ownIDs: [String: Set<Int>]
        /// The IDs of the games that the sources call similar. The key is the
        /// source.
        let relatedIDs: [String: Set<Int>]

        init(rom: ROM) {
            let metadata = rom.metadata
            genres = Self.broadGenres(from: metadata)
            subgenres = Self.fineGenres(from: metadata)
            tags = Self.words(from: metadata?.tags)
            developer = Self.company(from: metadata?.developer)
            publisher = Self.company(from: metadata?.publisher)
            series = Self.seriesWords(from: metadata?.series, title: rom.displayName)
            year = Self.year(from: metadata?.year)
            players = metadata?.players ?? 1
            cooperative = metadata?.cooperative ?? false
            systemID = rom.systemID
            systemType = rom.systemID.map(SystemType.type(forSystemID:))

            // The IDs of the sources live in their own number space. The
            // engine must never compare the ID of one source with the ID of
            // another source.
            var own: [String: Set<Int>] = [:]
            if let igdbID = metadata?.igdbGameID {
                own[MetadataSourceID.igdb.rawValue] = [igdbID]
            }
            if let raID = rom.raGameId, raID > 0 {
                own[MetadataSourceID.retroAchievements.rawValue] = [raID]
            }
            ownIDs = own

            var related: [String: Set<Int>] = [:]
            if let map = metadata?.similarGameIDs {
                for (source, ids) in map where !ids.isEmpty {
                    related[source] = Set(ids)
                }
            }
            relatedIDs = related
        }

        var hasSignal: Bool {
            !genres.isEmpty || !subgenres.isEmpty || !tags.isEmpty ||
            developer != nil || publisher != nil || !series.isEmpty
        }

        /// True when a source says that the game is similar to the target.
        func isRelated(to target: Profile) -> Bool {
            for (source, ids) in target.relatedIDs {
                guard let own = ownIDs[source] else { continue }
                if !own.isDisjoint(with: ids) { return true }
            }
            return false
        }

        /// The broad genre words of a game.
        ///
        /// The shared taxonomy gives the same words to every source. A game of
        /// the same broad group as the target is only a weak match.
        private static func broadGenres(from metadata: ROMMetadata?) -> Set<String> {
            guard let metadata else { return [] }
            let words = GameTaxonomy.broadGenres(from: metadata.genre, subgenres: metadata.subgenres)
            return Set(words.map { normalized($0) })
        }

        /// The fine genre words of a game.
        ///
        /// The words name the kind of game, such as "Extreme Sports". They
        /// carry more weight than the broad genre.
        private static func fineGenres(from metadata: ROMMetadata?) -> Set<String> {
            guard let metadata else { return [] }
            let words = GameTaxonomy.fineGenres(from: metadata.genre, subgenres: metadata.subgenres)
            return Set(words.map { normalized($0) })
        }

        /// The words of a list of values.
        private static func words(from raw: String?) -> Set<String> {
            guard let raw, !raw.isEmpty else { return [] }
            var result = Set<String>()
            for part in raw.components(separatedBy: CharacterSet(charactersIn: ",/|;")) {
                let key = normalized(part)
                guard !key.isEmpty else { continue }
                result.insert(key)
            }
            return result
        }

        private static func company(from raw: String?) -> String? {
            guard let raw else { return nil }
            let words = normalized(raw).split(separator: " ").map(String.init)
            let kept = words.filter { !companyNoise.contains($0) }
            let name = kept.joined(separator: " ")
            return name.isEmpty ? nil : name
        }

        private static func year(from raw: String?) -> Int? {
            guard let raw, let value = Int(raw.prefix(4)), value > 1900 else { return nil }
            return value
        }

        /// The words of the series. The app uses the series of a source when a
        /// source knows the series. It uses the words of the title when no
        /// source knows the series.
        private static func seriesWords(from series: String?, title: String) -> [String] {
            if let series, !series.isEmpty {
                var words = normalized(series).split(separator: " ").map(String.init)
                words = words.filter { !$0.isEmpty }
                if !words.isEmpty { return words }
            }
            return titleSeriesWords(from: title)
        }

        /// The words of the title that name the series.
        private static func titleSeriesWords(from name: String) -> [String] {
            var words = normalized(name).split(separator: " ").map(String.init)
            words = words.filter { word in
                if word.allSatisfy(\.isNumber) { return false }
                if romanNumerals.contains(word) { return false }
                if seriesNoise.contains(word) { return false }
                return true
            }
            return words.count > 2 ? Array(words.prefix(2)) : words
        }
    }

    // MARK: - Text normalization

    private static let companyNoise: Set<String> = [
        "inc", "incorporated", "ltd", "limited", "llc", "co", "corp", "corporation",
        "company", "gmbh", "kk", "sa", "sarl", "pty", "the", "of", "and",
        "studios", "studio", "entertainment", "interactive", "software", "games", "game",
    ]

    private static let seriesNoise: Set<String> = [
        "the", "a", "an", "of", "and", "super", "ultra", "new", "vs", "versus",
        "vol", "volume", "part", "chapter", "episode",
    ]

    private static let romanNumerals: Set<String> = [
        "ii", "iii", "iv", "v", "vi", "vii", "viii", "ix", "x", "xi",
        "xii", "xiii", "xiv", "xv", "xvi", "xvii", "xviii", "xix", "xx",
    ]

    private static let tokenSeparators = CharacterSet.alphanumerics.inverted

    /// The title of a game without the region tag and in lower case.
    ///
    /// The method gives the same value for the names of one game on two
    /// systems, for example "Earthworm Jim 2 (Genesis)" and
    /// "Earthworm Jim 2 (SNES)".
    private static func normalizedTitle(_ raw: String) -> String {
        var value = raw
        let pairs: [(Character, Character)] = [("(", ")"), ("[", "]"), ("{", "}")]
        for (open, close) in pairs {
            while let start = value.firstIndex(of: open),
                  let end = value[start...].firstIndex(of: close) {
                value.removeSubrange(start...end)
            }
        }
        return value.folding(options: [.diacriticInsensitive], locale: nil)
            .lowercased()
            .components(separatedBy: tokenSeparators)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func normalized(_ raw: String) -> String {
        raw.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
            .components(separatedBy: tokenSeparators)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
