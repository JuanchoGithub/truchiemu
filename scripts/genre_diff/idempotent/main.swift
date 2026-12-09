// Checks that the taxonomy mapping does not change a name twice.
//
// The script reads one word per line from the file that the first argument
// names. It shows the words for which the second call gives another name.
// Such a word must not be used in a migration.
//
// Usage:
//   genre_idempotent <file with one word per line>

import Foundation

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    print("Usage: genre_idempotent <word file>")
    exit(1)
}

guard let text = try? String(contentsOfFile: arguments[1], encoding: .utf8) else {
    print("Cannot read \(arguments[1])")
    exit(1)
}

var changedTier2 = 0
var changedTier1 = 0
for line in text.split(separator: "\n") {
    let word = line.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !word.isEmpty else { continue }

    let first = GameTaxonomy.tier2(for: word)
    let second = GameTaxonomy.tier2(for: first)
    if first != second {
        changedTier2 += 1
        print("tier2 not stable: '\(word)' -> '\(first)' -> '\(second)'")
    }

    let firstBroad = GameTaxonomy.tier1(for: first)
    let secondBroad = GameTaxonomy.tier1(for: firstBroad)
    if firstBroad != secondBroad {
        changedTier1 += 1
        print("tier1 not stable: '\(word)' -> '\(firstBroad)' -> '\(secondBroad)'")
    }
}
print("")
print("tier2 not stable: \(changedTier2), tier1 not stable: \(changedTier1)")
