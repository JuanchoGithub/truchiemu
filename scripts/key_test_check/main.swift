// Runs the key tester of every metadata source.
//
// The harness sends the same requests that the app sends when the user
// presses the test button. The harness uses wrong keys on purpose. The
// harness must show a clear failure for every source that needs a key.

import Foundation

@MainActor
func runChecks() async {
    let input = MetadataKeyTestInput(
        igdbClientID: "wrongid",
        igdbClientSecret: "wrongsecret",
        theGamesDBKey: "wrongkey",
        mobyGamesKey: "wrongkey",
        screenScraperAccount: "wrongaccount",
        screenScraperPassword: "wrongpassword",
        retroAchievementsUsername: "wronguser",
        retroAchievementsWebAPIKey: "wrongkey"
    )

    for source in MetadataSourceID.allCases {
        let result = await MetadataKeyTester.test(source, input: input)
        let state = result.isSuccess ? "OK  " : "FAIL"
        print("\(state) \(source.rawValue): \(result.message)")
    }

    print("\n--- The help of every source ---")
    for source in MetadataSourceID.allCases {
        let help = source.help
        print("\(source.rawValue): \(help.url?.absoluteString ?? "no page")")
        print("  needs key: \(help.needsKey)")
    }
}

await runChecks()
