// Compares the old genre lookup with the new taxonomy.
//
// The script reads the raw genre words of the library. It reads one word per
// line from the file that the first argument names. It shows the words for
// which the new taxonomy gives another display name.
//
// Usage:
//   genre_diff <file with one genre word per line>

import Foundation

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    print("Usage: genre_diff <genre file>")
    exit(1)
}

guard let text = try? String(contentsOfFile: arguments[1], encoding: .utf8) else {
    print("Cannot read \(arguments[1])")
    exit(1)
}

var changed = 0
var same = 0
for line in text.split(separator: "\n") {
    let word = line.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !word.isEmpty else { continue }
    // The old rule: the detailed table only. The new rule: the taxonomy.
    let old = GenrePresetTables.detailedMappings[word] ?? word
    let new = GameTaxonomy.tier2(for: word)
    if old != new {
        changed += 1
        print("changed: '\(word)' -> old '\(old)' new '\(new)'")
    } else {
        same += 1
    }
}
print("")
print("same: \(same), changed: \(changed)")
