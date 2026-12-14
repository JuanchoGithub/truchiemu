import Foundation

/// The rule that finds the game of a name in a list of names.
///
/// The rule is strict. The game must have every word of the query. The game
/// must not have a number that the query does not have, because another
/// number means another game. The source can leave out the number of the
/// game. The rule then uses the name only when the name has the same words.
///
/// The rule has five steps.
///
/// 1. The number 1 names the first game of a series. The source can leave
///    out the number. The rule then uses the game with the earliest date.
///    The rule finds "The Legend of Zelda" for the name "Zelda 1". A word of
///    the name can also be the initials of the words of the game. The rule
///    then finds "Teenage Mutant Ninja Turtles" for the name "TMNT 1".
/// 2. The game must have every word of the query.
/// 3. The words of the query and the words of the game must be the same
///    without the spaces. The rule then finds "Mega Man X2" for the name
///    "Mega Man X 2".
/// 4. A word of the query can be the start of a word of the game. The rule
///    then finds "MechWarrior" for the name "MechWar".
/// 5. The name of the game can have a subtitle. The rule then uses the name
///    before the subtitle. The rule finds the game "Buriki One" for the name
///    "Buriki One: World Grapple Tournament".
///
/// The first step uses the date of the release. The date names the first game
/// of a series. The other steps use the number of the new words. The name of
/// the game has a higher rank than an alternate name. An alternate name with
/// another number than the name of the game names another game. The rule then
/// does not use that alternate name.
enum LaunchBoxNameMatcher {

    /// A name that can match a query.
    struct Candidate {
        /// The name of the game or the alternate name of the game.
        let name: String
        /// True when the name is an alternate name.
        let isAlternate: Bool
        /// The numbers of the name of the game.
        let gameNumbers: Set<Int>
        /// The date of the release of the game. The format is "YYYY-MM-DD".
        let releaseDate: String?
        /// The year of the release of the game. The source has this value
        /// when it has no full date.
        let releaseYear: String?
    }

    /// The index of the candidate for the first game of a series.
    ///
    /// The number 1 names the first game of a series. The source can leave
    /// out the number of the game. The method then uses the game with the
    /// earliest release date. The method finds "The Legend of Zelda" for the
    /// name "Zelda 1".
    static func firstGameIndex(query: String, in candidates: [Candidate]) -> Int? {
        let queryTokens = tokens(of: query)
        guard !queryTokens.isEmpty else { return nil }
        let queryNumbers = numbers(in: query)
        guard queryNumbers == [1] else { return nil }
        return bestIndex(queryTokens: queryTokens,
                         queryNumbers: queryNumbers,
                         shortTokens: [],
                         shortNumbers: [],
                         in: candidates,
                         mode: .firstGame)
    }

    /// The index of the candidate that matches the query.
    static func matchIndex(query: String, in candidates: [Candidate]) -> Int? {
        let queryTokens = tokens(of: query)
        guard !queryTokens.isEmpty else { return nil }
        let queryNumbers = numbers(in: query)
        // The name of a game can have a subtitle. The last step of the rule
        // uses the name before the subtitle.
        let shortTokens = tokens(of: shortName(of: query))
        let shortNumbers = numbers(in: shortName(of: query))

        for mode in MatchMode.allCases {
            if let index = bestIndex(queryTokens: queryTokens,
                                     queryNumbers: queryNumbers,
                                     shortTokens: shortTokens,
                                     shortNumbers: shortNumbers,
                                     in: candidates,
                                     mode: mode) {
                return index
            }
        }
        return nil
    }

    /// The name of a game without its subtitle.
    ///
    /// The method cuts the name at the first colon or slash. The name of the
    /// MAME games has a subtitle, for example "Buriki One: World Grapple
    /// Tournament".
    private static func shortName(of raw: String) -> String {
        var value = LaunchBoxSnapshotMatcher.stripAllTags(raw)
        for separator in [":", "/"] {
            if let index = value.firstIndex(of: Character(separator)) {
                value = String(value[..<index])
            }
        }
        return value
    }

    /// The steps of the rule. The rule uses the steps in this order.
    private enum MatchMode: CaseIterable {
        /// The number 1 names the first game of a series. The source can
        /// leave out the number of the game. The words of the source must
        /// then have all the words of the query. The rule finds the game
        /// "The Legend of Zelda" for the name "Zelda 1".
        case firstGame
        /// Every word of the query must be a word of the game.
        case exact
        /// The words of the query and the words of the game must be the same
        /// without the spaces.
        case compact
        /// A word of the query can be the start of a word of the game.
        case partial
        /// The game can have a name that is shorter than the name of the
        /// query. The words of the game must then be the first words of the
        /// query. The rule finds the game "Buriki One" for the name "Buriki
        /// One: World Grapple Tournament".
        case shorter
    }

    /// The index of the candidate with the highest rank.
    private static func bestIndex(queryTokens: [String],
                                   queryNumbers: Set<Int>,
                                   shortTokens: [String],
                                   shortNumbers: Set<Int>,
                                   in candidates: [Candidate],
                                   mode: MatchMode) -> Int? {
        var best: (index: Int, rank: Rank)?
        for (index, candidate) in candidates.enumerated() {
            let candidateTokens = tokens(of: candidate.name)
            guard !candidateTokens.isEmpty else { continue }
            let candidateNumbers = numbers(in: candidate.name)

            switch mode {
            case .firstGame:
                // The number 1 names the first game of a series. The source
                // can leave out the number of the game. The words of the
                // source must then have all the words of the query.
                guard queryNumbers == [1] else { continue }
                guard candidateNumbers.isEmpty else { continue }
                let queryWords = queryTokens.filter { !isNumberWord($0) }
                guard !queryWords.isEmpty else { continue }
                let hasAllWords = queryWords.allSatisfy { queryWord in
                    matchesQueryWord(queryWord, candidateTokens: candidateTokens)
                }
                guard hasAllWords else { continue }
                // A word with a digit inside names another game, for example
                // "C2". The rule then does not use the name.
                guard !candidateTokens.contains(where: { hasDigitInside($0) }) else { continue }
                // A name of a sample or of a prototype does not name the game
                // of the series.
                guard !candidateTokens.contains(where: { preReleaseWords.contains($0) }) else { continue }
            case .exact:
                guard queryTokens.allSatisfy({ candidateTokens.contains($0) }) else { continue }
            case .compact:
                guard compact(candidateTokens) == compact(queryTokens) else { continue }
            case .partial:
                // The numbers of the query have their own rule. The rule here
                // only reads the other words.
                let queryWords = queryTokens.filter { !isNumberWord($0) }
                guard !queryWords.isEmpty else { continue }
                let hasAllWords = queryWords.allSatisfy { queryWord in
                    candidateTokens.contains { candidateWord in
                        candidateWord == queryWord
                            || (queryWord.count >= 4 && candidateWord.hasPrefix(queryWord))
                    }
                }
                guard hasAllWords else { continue }
            case .shorter:
                // The name of the game can have a subtitle. The rule then
                // uses the name before the subtitle.
                guard !shortTokens.isEmpty else { continue }
                guard shortTokens.allSatisfy({ candidateTokens.contains($0) }) else { continue }
            }

            // The game must not have a number that the query does not have.
            let allowedNumbers = mode == .shorter ? shortNumbers : queryNumbers
            guard candidateNumbers.subtracting(allowedNumbers).isEmpty else { continue }
            if candidate.isAlternate {
                // An alternate name with another number than the name of the
                // game names another game.
                guard numbers(in: candidate.name) == candidate.gameNumbers else { continue }
            }
            if mode == .partial, !queryNumbers.isEmpty, candidateNumbers.isEmpty {
                // The source can leave out the number of the game. The rule
                // then uses the name only when the name has the same words.
                let queryWords = Set(queryTokens.filter { !isNumberWord($0) })
                let candidateWords = Set(candidateTokens.filter { !isNumberWord($0) })
                guard queryWords == candidateWords else { continue }
            }

            let extraWords = candidateTokens.filter { !queryTokens.contains($0) }
            let extra = extraWords.filter {
                !LaunchBoxSnapshotMatcher.releaseWords.contains($0)
            }
            // The rank depends on the step of the rule.
            //
            // The first step uses the date of the release. The date names the
            // first game of a series. The other steps use the number of the
            // new words. A long name names the game better in the last step.
            let primary: Int
            let secondary: Int
            let date: String
            switch mode {
            case .firstGame:
                // A game with the same words as the query has the best rank.
                // The date comes next. The date names the first game of the
                // series. The words of a release, such as "edition", count as
                // new words. The rule then does not use a game such as
                // "Mario Edition" for the name "Mario 1".
                primary = extraWords.isEmpty ? 0 : 1
                secondary = extraWords.count
                date = sortDate(of: candidate)
            case .shorter:
                primary = -candidateTokens.count
                secondary = 0
                date = ""
            default:
                primary = extra.count
                secondary = 0
                date = ""
            }
            let rank = Rank(primary: primary,
                            date: date,
                            secondary: secondary,
                            alternate: candidate.isAlternate ? 1 : 0)
            if let current = best {
                if rank < current.rank {
                    best = (index, rank)
                }
            } else {
                best = (index, rank)
            }
        }
        return best?.index
    }

    /// The rank of a candidate. The candidate with the lowest rank wins.
    ///
    /// The rank uses these rules in this order.
    ///
    /// 1. The main rank of the step of the rule comes first.
    /// 2. The candidate with the earliest release date comes next. The date
    ///    names the first game of a series.
    /// 3. The second rank of the step of the rule comes next.
    /// 4. The name of the game comes before an alternate name.
    private struct Rank: Comparable {
        let primary: Int
        let date: String
        let secondary: Int
        let alternate: Int

        static func < (lhs: Rank, rhs: Rank) -> Bool {
            if lhs.primary != rhs.primary { return lhs.primary < rhs.primary }
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            if lhs.secondary != rhs.secondary { return lhs.secondary < rhs.secondary }
            return lhs.alternate < rhs.alternate
        }
    }

    /// The date of the release of the game for the order of the candidates.
    ///
    /// The method gives the full date when the source has it. The method
    /// gives the first day of the year when the source has only the year.
    /// The method gives the last day when the source has no date.
    private static func sortDate(of candidate: Candidate) -> String {
        if let date = candidate.releaseDate, !date.isEmpty { return date }
        if let year = candidate.releaseYear, !year.isEmpty { return "\(year)-01-01" }
        return "9999-12-31"
    }

    /// True when a word of the query names a word of the game.
    ///
    /// The method accepts these forms.
    ///
    /// 1. The word of the query is the word of the game.
    /// 2. The word of the query is the start of the word of the game. The
    ///    word of the query must then have four letters. The method finds
    ///    "MechWarrior" for the word "MechWar".
    /// 3. The word of the query is the initials of the first words of the
    ///    game. The method finds "Teenage Mutant Ninja Turtles" for the word
    ///    "TMNT".
    private static func matchesQueryWord(_ queryWord: String,
                                         candidateTokens: [String]) -> Bool {
        if candidateTokens.contains(queryWord) { return true }
        if queryWord.count >= 4,
           candidateTokens.contains(where: { $0.hasPrefix(queryWord) }) {
            return true
        }
        if queryWord.count >= 3, queryWord.allSatisfy({ $0.isLetter }) {
            if hasInitials(queryWord, in: candidateTokens) { return true }
        }
        return false
    }

    /// True when the initials of the first words of the game are the word.
    ///
    /// The method uses the words that follow each other at the start of the
    /// name. Every word must have three letters. The method finds "Teenage
    /// Mutant Ninja Turtles" for the word "TMNT". The method does not find
    /// "Batsu & Terry: Makyou no Tetsujin Race" for the word "TMNT".
    private static func hasInitials(_ word: String, in tokens: [String]) -> Bool {
        let count = word.count
        guard count >= 2, tokens.count >= count else { return false }
        let first = tokens[0..<count]
        guard first.allSatisfy({ $0.count >= 3 }) else { return false }
        let initials = first.compactMap { $0.first }.map { String($0).lowercased() }.joined()
        return initials == word.lowercased()
    }

    /// True when the word has a digit inside. The word is not a number.
    ///
    /// The word "C2" names another game. The word "3" is a number.
    private static func hasDigitInside(_ word: String) -> Bool {
        guard word.contains(where: { $0.isNumber }) else { return false }
        return !word.allSatisfy { $0.isNumber }
    }

    /// The words that name a version before the release of the game.
    ///
    /// The name of a sample or of a prototype does not name the game of a
    /// series.
    private static let preReleaseWords: Set<String> = [
        "sample", "proto", "prototype", "beta", "demo", "rev", "revision"
    ]

    /// The words of a name, without the tags.
    static func tokens(of raw: String) -> [String] {
        LaunchBoxSnapshotMatcher.searchTokens(
            LaunchBoxSnapshotMatcher.stripAllTags(raw)
        )
    }

    /// The words of a name without the spaces.
    private static func compact(_ tokens: [String]) -> String {
        tokens.joined()
    }

    /// True when the word is a number.
    ///
    /// The word can be a number or a number in Roman letters.
    private static func isNumberWord(_ word: String) -> Bool {
        LaunchBoxSnapshotMatcher.isNumberWord(word)
    }

    /// The numbers of a name.
    ///
    /// The method reads the numbers in Arabic and in Roman letters. The
    /// method gives the same value for "4" and "IV".
    static func numbers(in name: String) -> Set<Int> {
        var result: Set<Int> = []
        for token in tokens(of: name) {
            if let value = Int(token) {
                result.insert(value)
            } else if let value = romanValues[token.lowercased()] {
                result.insert(value)
            }
        }
        return result
    }

    /// The values of the Roman numbers.
    static let romanValues: [String: Int] = [
        "i": 1, "ii": 2, "iii": 3, "iv": 4, "v": 5, "vi": 6, "vii": 7,
        "viii": 8, "ix": 9, "x": 10, "xi": 11, "xii": 12, "xiii": 13,
        "xiv": 14, "xv": 15, "xvi": 16, "xvii": 17, "xviii": 18,
        "xix": 19, "xx": 20
    ]
}
