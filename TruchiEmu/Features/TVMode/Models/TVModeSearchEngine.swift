import Foundation

/// Pure title matching for the TV Mode predictive keyboard.
///
/// A query term matches the beginning of a title word. The first term can
/// match any word in a title. Later terms must match consecutive words after
/// the first match. A trailing space therefore requires another title word and
/// makes the keyboard offer the initials of those following words.
enum TVModeSearchEngine {
    static let alphabet = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ")

    /// Returns `true` when `title` can match `query`.
    static func matches(title: String, query: String) -> Bool {
        let terms = queryTerms(query)
        guard !terms.isEmpty else { return true }

        let words = normalizedWords(in: title)
        guard !words.isEmpty else { return false }

        return matchingPositions(words: words, terms: terms) != nil
    }

    /// Returns letters that can extend `query` and still match a known title.
    static func enabledLetters(titles: [String], query: String) -> Set<Character> {
        var result = Set<Character>()
        let terms = queryTerms(query)

        for title in titles {
            let words = normalizedWords(in: title)
            guard !words.isEmpty else { continue }

            if terms.isEmpty {
                for word in words {
                    guard let first = word.first,
                          let uppercase = uppercaseCharacter(first) else { continue }
                    result.insert(uppercase)
                }
                continue
            }

            for position in matchingPositions(words: words, terms: terms) ?? [] {
                guard let candidate = candidateLetter(words: words, terms: terms, position: position),
                      let uppercase = uppercaseCharacter(candidate) else { continue }
                result.insert(uppercase)
            }
        }

        return result.intersection(alphabet)
    }

    /// Returns `true` when a space can extend `query` and still match a title.
    static func canAppendSpace(titles: [String], query: String) -> Bool {
        guard !query.isEmpty else { return false }
        return titles.contains { matches(title: $0, query: query + " ") }
    }

    // MARK: - Query matching

    private static func matchingPositions(words: [String], terms: [String]) -> [Int]? {
        // A leading space does not have a preceding title word to continue.
        guard terms.first?.isEmpty == false else { return nil }

        var positions: [Int] = []
        for start in words.indices {
            var matchesTerms = true
            for offset in terms.indices {
                let wordIndex = start + offset
                guard wordIndex < words.count else {
                    matchesTerms = false
                    break
                }

                let term = terms[offset]
                if !term.isEmpty && !words[wordIndex].hasPrefix(term) {
                    matchesTerms = false
                    break
                }
            }

            if matchesTerms { positions.append(start) }
        }
        return positions.isEmpty ? nil : positions
    }

    private static func candidateLetter(words: [String], terms: [String], position: Int) -> Character? {
        let lastOffset = terms.count - 1
        let lastWordIndex = position + lastOffset
        guard lastWordIndex < words.count else { return nil }

        let lastTerm = terms[lastOffset]
        let lastWord = words[lastWordIndex]
        if lastTerm.isEmpty {
            // The query ends in a space. The candidate starts the next word.
            return lastWord.first
        }

        // The query does not end in a space. The candidate continues the word.
        return lastWord.dropFirst(lastTerm.count).first
    }

    // MARK: - Normalization

    private static func queryTerms(_ query: String) -> [String] {
        guard !query.isEmpty else { return [] }
        return query
            .split(separator: " ", omittingEmptySubsequences: false)
            .map { normalized(String($0)) }
    }

    private static func normalizedWords(in title: String) -> [String] {
        normalized(title)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }

    private static func normalized(_ value: String) -> String {
        value
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
    }

    private static func uppercaseCharacter(_ character: Character) -> Character? {
        let uppercased = character.uppercased()
        guard uppercased.count == 1 else { return nil }
        return uppercased.first
    }
}
