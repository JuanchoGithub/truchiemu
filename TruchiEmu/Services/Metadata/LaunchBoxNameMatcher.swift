import Foundation

/// The rule that finds the game of a name in a list of names.
///
/// The rule is strict. The game must have every word of the query. The game
/// must not have a number that the query does not have, because another
/// number means another game. The source can leave out the number of the
/// game. The rule then uses the name only when the name has the same words.
///
/// The rule has four steps.
///
/// 1. The game must have every word of the query.
/// 2. The words of the query and the words of the game must be the same
///    without the spaces. The rule then finds "Mega Man X2" for the name
///    "Mega Man X 2".
/// 3. A word of the query can be the start of a word of the game. The rule
///    then finds "MechWarrior" for the name "MechWar".
/// 4. The name of the game can have a subtitle. The rule then uses the name
///    before the subtitle. The rule finds the game "Buriki One" for the name
///    "Buriki One: World Grapple Tournament".
///
/// The game with the fewest new words has the highest rank. The name of the
/// game has a higher rank than an alternate name. An alternate name with
/// another number than the name of the game names another game. The rule
/// then does not use that alternate name.
enum LaunchBoxNameMatcher {

    /// A name that can match a query.
    struct Candidate {
        /// The name of the game or the alternate name of the game.
        let name: String
        /// True when the name is an alternate name.
        let isAlternate: Bool
        /// The numbers of the name of the game.
        let gameNumbers: Set<Int>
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
        var best: (index: Int, rank: Int, alternate: Bool)?
        for (index, candidate) in candidates.enumerated() {
            let candidateTokens = tokens(of: candidate.name)
            guard !candidateTokens.isEmpty else { continue }

            switch mode {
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
            let candidateNumbers = numbers(in: candidate.name)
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

            let extra = candidateTokens.filter { token in
                !queryTokens.contains(token)
                    && !LaunchBoxSnapshotMatcher.releaseWords.contains(token)
            }
            // The game with the fewest new words has the highest rank. In the
            // last step of the rule the game with the most words has the
            // highest rank, because a long name names the game better.
            let rank = mode == .shorter ? -candidateTokens.count : extra.count
            let isBetter: Bool
            if let current = best {
                if rank != current.rank {
                    isBetter = rank < current.rank
                } else if current.alternate && !candidate.isAlternate {
                    isBetter = true
                } else {
                    isBetter = false
                }
            } else {
                isBetter = true
            }
            if isBetter {
                best = (index, rank, candidate.isAlternate)
            }
        }
        return best?.index
    }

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
