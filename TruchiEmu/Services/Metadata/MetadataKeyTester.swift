import Foundation

/// The result of a key test.
///
/// The result holds the text for the user. The text comes from the translation
/// files.
enum MetadataKeyTestResult {
    case success(String)
    case failure(String)

    /// The text of the result.
    var message: String {
        switch self {
        case .success(let text), .failure(let text): return text
        }
    }

    /// True when the test worked.
    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }
}

/// The values that the user typed.
///
/// The test uses these values. The user can test a key before he saves it.
struct MetadataKeyTestInput {
    var igdbClientID: String?
    var igdbClientSecret: String?
    var theGamesDBKey: String?
    var mobyGamesKey: String?
    var screenScraperAccount: String?
    var screenScraperPassword: String?
    var retroAchievementsUsername: String?
    var retroAchievementsWebAPIKey: String?
}

/// Tests the key of a metadata source.
///
/// The tester sends one small request to the service. Every request waits for
/// the rate limiter of the source, so a test never goes over the allowance of
/// the service.
@MainActor
enum MetadataKeyTester {

    /// The answer of the service.
    private enum Answer {
        case answered(status: Int, body: String)
        case dailyCapReached
        case networkError
    }

    // MARK: - Public API

    /// Tests the key of a source.
    ///
    /// The method never changes the library. The method only reads the keys
    /// that the user gave.
    static func test(_ source: MetadataSourceID,
                     input: MetadataKeyTestInput = MetadataKeyTestInput()) async -> MetadataKeyTestResult {
        MetadataLog.info(source, "The user started the test.")
        let result: MetadataKeyTestResult
        switch source {
        case .screenScraper: result = await testScreenScraper(input)
        case .igdb: result = await testIGDB(input)
        case .theGamesDB: result = await testTheGamesDB(input)
        case .mobyGames: result = await testMobyGames(input)
        case .wikidata: result = await testWikidata()
        case .retroAchievements: result = await testRetroAchievements(input)
        case .launchbox: result = testLaunchBox()
        case .libretro: result = testLibretro()
        case .mame: result = await testMAME()
        }
        MetadataLog.info(source, "The test finished: \(result.isSuccess ? "success" : "failure") - \(result.message)")
        return result
    }

    // MARK: - ScreenScraper

    /// Tests the ScreenScraper account.
    ///
    /// The service has no key for a user. The user gives the name of the
    /// account and the password. The service checks the account with the
    /// endpoint `ssuserInfos.php`.
    private static func testScreenScraper(_ input: MetadataKeyTestInput) async -> MetadataKeyTestResult {
        // The server rejects every request while the app has no developer
        // access. The test checks the developer credentials first, so the
        // message tells the user the real problem.
        guard let developerURL = ScreenScraperAPI.url(endpoint: "ssinfraInfos.php") else {
            return .failure(text("metadata.keyTest.failed"))
        }
        MetadataLog.info(.screenScraper, "Check the developer credentials of the app.")
        switch await send(.screenScraper, URLRequest(url: developerURL)) {
        case .dailyCapReached:
            return .failure(text("metadata.keyTest.dailyCap"))
        case .networkError:
            return .failure(text("metadata.keyTest.networkError"))
        case .answered(let status, let body):
            guard (200..<300).contains(status), ScreenScraperAPI.isJSON(body) else {
                MetadataLog.info(.screenScraper, "The app has no developer access (\(status)): \(body)")
                return .failure(text("metadata.keyTest.screenScraperDeveloper"))
            }
        }

        let typedName = (input.screenScraperAccount ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let typedPassword = input.screenScraperPassword ?? ""

        let name: String
        let password: String
        if !typedName.isEmpty || !typedPassword.isEmpty {
            guard !typedName.isEmpty, !typedPassword.isEmpty else {
                return .failure(text("metadata.keyTest.missingAccount"))
            }
            name = typedName
            password = typedPassword
        } else if let account = MetadataCredentials.screenScraperAccount {
            // The user gave no account. The app uses the account of the Box
            // Art service, so the test uses the same account.
            name = account.username
            password = account.password
        } else {
            return .failure(text("metadata.keyTest.missingAccount"))
        }

        let accountURL = ScreenScraperAPI.url(
            endpoint: "ssuserInfos.php",
            query: ScreenScraperAPI.userItems(username: name, password: password)
        )
        guard let accountURL else {
            return .failure(text("metadata.keyTest.failed"))
        }

        MetadataLog.info(.screenScraper, "Check the account '\(name)'.")
        switch await send(.screenScraper, URLRequest(url: accountURL)) {
        case .dailyCapReached:
            return .failure(text("metadata.keyTest.dailyCap"))
        case .networkError:
            return .failure(text("metadata.keyTest.networkError"))
        case .answered(let status, let body):
            guard (200..<300).contains(status), ScreenScraperAPI.isJSON(body) else {
                MetadataLog.info(.screenScraper, "The account check failed with \(status): \(body)")
                return .failure(text("metadata.keyTest.screenScraperAccount"))
            }
        }
        return .success(text("metadata.keyTest.success"))
    }

    // MARK: - IGDB

    /// Tests the Twitch client ID and the client secret.
    ///
    /// The tester asks for a new access token. The token works only with the
    /// right client ID and the right client secret. The tester then sends one
    /// small query to the service of IGDB.
    private static func testIGDB(_ input: MetadataKeyTestInput) async -> MetadataKeyTestResult {
        let clientID = (input.igdbClientID ?? MetadataCredentials.igdbClientID)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let clientSecret = (input.igdbClientSecret ?? MetadataCredentials.igdbClientSecret)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty, !clientSecret.isEmpty else {
            MetadataLog.info(.igdb, "The user gave no Client ID or no Client Secret.")
            return .failure(text("metadata.keyTest.missingKey"))
        }

        let token: String
        do {
            token = try await IGDBAuth.shared.accessToken(clientID: clientID,
                                                         clientSecret: clientSecret,
                                                         forceRefresh: true)
        } catch {
            MetadataLog.info(.igdb, "The token request failed: \(error.localizedDescription)")
            return .failure(text("metadata.keyTest.igdbToken"))
        }

        var request = URLRequest(url: URL(string: "https://api.igdb.com/v4/games")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(clientID, forHTTPHeaderField: "Client-ID")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = "limit 1;".data(using: .utf8)

        switch await send(.igdb, request) {
        case .dailyCapReached:
            return .failure(text("metadata.keyTest.dailyCap"))
        case .networkError:
            return .failure(text("metadata.keyTest.networkError"))
        case .answered(let status, _):
            guard (200..<300).contains(status) else {
                return .failure(text("metadata.keyTest.rejected"))
            }
        }
        return .success(text("metadata.keyTest.success"))
    }

    // MARK: - TheGamesDB

    /// Tests the key of TheGamesDB. The list of the platforms is small.
    private static func testTheGamesDB(_ input: MetadataKeyTestInput) async -> MetadataKeyTestResult {
        let key = (input.theGamesDBKey ?? MetadataCredentials.theGamesDBKey)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            MetadataLog.info(.theGamesDB, "The user gave no API key.")
            return .failure(text("metadata.keyTest.missingKey"))
        }

        var components = URLComponents(string: "https://api.thegamesdb.net/v1/Platforms")!
        components.queryItems = [URLQueryItem(name: "apikey", value: key)]
        guard let url = components.url else {
            return .failure(text("metadata.keyTest.failed"))
        }

        switch await send(.theGamesDB, URLRequest(url: url)) {
        case .dailyCapReached:
            return .failure(text("metadata.keyTest.dailyCap"))
        case .networkError:
            return .failure(text("metadata.keyTest.networkError"))
        case .answered(let status, _):
            guard (200..<300).contains(status) else {
                return .failure(text("metadata.keyTest.rejected"))
            }
        }
        return .success(text("metadata.keyTest.success"))
    }

    // MARK: - MobyGames

    /// Tests the key of MobyGames. The list of the platforms is small.
    private static func testMobyGames(_ input: MetadataKeyTestInput) async -> MetadataKeyTestResult {
        let key = (input.mobyGamesKey ?? MetadataCredentials.mobyGamesKey)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            MetadataLog.info(.mobyGames, "The user gave no API key.")
            return .failure(text("metadata.keyTest.missingKey"))
        }

        var components = URLComponents(string: "https://api.mobygames.com/v1/platforms")!
        components.queryItems = [URLQueryItem(name: "api_key", value: key)]
        guard let url = components.url else {
            return .failure(text("metadata.keyTest.failed"))
        }

        switch await send(.mobyGames, URLRequest(url: url)) {
        case .dailyCapReached:
            return .failure(text("metadata.keyTest.dailyCap"))
        case .networkError:
            return .failure(text("metadata.keyTest.networkError"))
        case .answered(let status, _):
            guard (200..<300).contains(status) else {
                return .failure(text("metadata.keyTest.rejected"))
            }
        }
        return .success(text("metadata.keyTest.success"))
    }

    // MARK: - Wikidata

    /// Tests the connection to Wikidata. The service needs no key.
    private static func testWikidata() async -> MetadataKeyTestResult {
        var components = URLComponents(string: "https://www.wikidata.org/w/api.php")!
        components.queryItems = [
            URLQueryItem(name: "action", value: "wbgetentities"),
            URLQueryItem(name: "ids", value: "Q7889"),
            URLQueryItem(name: "props", value: "labels"),
            URLQueryItem(name: "languages", value: "en"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = components.url else {
            return .failure(text("metadata.keyTest.failed"))
        }

        switch await send(.wikidata, request(url)) {
        case .dailyCapReached:
            return .failure(text("metadata.keyTest.dailyCap"))
        case .networkError:
            return .failure(text("metadata.keyTest.networkError"))
        case .answered(let status, _):
            guard (200..<300).contains(status) else {
                return .failure(text("metadata.keyTest.rejected"))
            }
        }
        return .success(text("metadata.keyTest.success"))
    }

    // MARK: - RetroAchievements

    /// Tests the Web API key of RetroAchievements.
    ///
    /// The service needs the name of the user and the Web API key. The
    /// endpoint `API_GetUserSummary.php` checks the key.
    private static func testRetroAchievements(_ input: MetadataKeyTestInput) async -> MetadataKeyTestResult {
        let typedUser = (input.retroAchievementsUsername ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let typedKey = (input.retroAchievementsWebAPIKey ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // The user gave no values here. Use the values of the service, so the
        // test checks the same values that the app uses.
        let user = typedUser.isEmpty
            ? (RetroAchievementsService.shared.username ?? "")
            : typedUser
        let key = typedKey.isEmpty
            ? RetroAchievementsService.shared.webApiKeyValue
            : typedKey
        guard !user.isEmpty, !key.isEmpty else {
            MetadataLog.info(.retroAchievements, "The user gave no user name or no Web API key.")
            return .failure(text("metadata.keyTest.missingKey"))
        }

        var components = URLComponents(string: "https://retroachievements.org/API/API_GetUserSummary.php")!
        components.queryItems = [
            URLQueryItem(name: "u", value: user),
            URLQueryItem(name: "y", value: key),
            URLQueryItem(name: "a", value: "1")
        ]
        guard let url = components.url else {
            return .failure(text("metadata.keyTest.failed"))
        }

        switch await send(.retroAchievements, URLRequest(url: url)) {
        case .dailyCapReached:
            return .failure(text("metadata.keyTest.dailyCap"))
        case .networkError:
            return .failure(text("metadata.keyTest.networkError"))
        case .answered(let status, _):
            guard (200..<300).contains(status) else {
                return .failure(text("metadata.keyTest.rejected"))
            }
        }
        return .success(text("metadata.keyTest.success"))
    }

    // MARK: - LaunchBox

    /// Tests the metadata database of LaunchBox. The database is on the disk.
    private static func testLaunchBox() -> MetadataKeyTestResult {
        guard LaunchBoxSnapshotService.shared.isAvailable else {
            MetadataLog.info(.launchbox, "The metadata database is not on the disk.")
            return .failure(text("metadata.keyTest.launchBoxMissing"))
        }
        let count = LaunchBoxSnapshotService.shared.gameCount
        MetadataLog.info(.launchbox, "The metadata database holds \(count) games.")
        return .success(text("metadata.keyTest.launchBoxReady")
            .replacingOccurrences(of: "{count}", with: "\(count)"))
    }

    // MARK: - Libretro

    /// Tests the metadata files of Libretro. The files are on the disk.
    private static func testLibretro() -> MetadataKeyTestResult {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let folder = appSupport.appendingPathComponent("TruchiEmu/Metadat", isDirectory: true)
        let manager = FileManager.default
        guard let walker = manager.enumerator(at: folder, includingPropertiesForKeys: nil) else {
            MetadataLog.info(.libretro, "The metadata folder is missing: \(folder.path)")
            return .failure(text("metadata.keyTest.libretroMissing"))
        }
        // The files are in one folder for each type of value.
        var count = 0
        for case let url as URL in walker where url.pathExtension.lowercased() == "dat" {
            count += 1
        }
        guard count > 0 else {
            MetadataLog.info(.libretro, "The metadata folder holds no .dat file: \(folder.path)")
            return .failure(text("metadata.keyTest.libretroMissing"))
        }
        MetadataLog.info(.libretro, "The metadata folder holds \(count) .dat files.")
        return .success(text("metadata.keyTest.libretroReady")
            .replacingOccurrences(of: "{count}", with: "\(count)"))
    }

    // MARK: - MAME

    /// Tests the list of the games of MAME. The list is inside the app.
    private static func testMAME() async -> MetadataKeyTestResult {
        await MAMEUnifiedService.shared.ensureLoaded()
        let count = MAMEUnifiedService.shared.database?.metadata.totalEntries ?? 0
        guard count > 0 else {
            MetadataLog.info(.mame, "The list of the games is empty or missing.")
            return .failure(text("metadata.keyTest.mameMissing"))
        }
        MetadataLog.info(.mame, "The list of the games holds \(count) games.")
        return .success(text("metadata.keyTest.mameReady")
            .replacingOccurrences(of: "{count}", with: "\(count)"))
    }

    // MARK: - Request

    /// Sends one request and waits for the rate limiter of the source.
    ///
    /// The method writes the request and the answer into the log file. The
    /// log shows the name of a secret parameter, but never its value.
    private static func send(_ source: MetadataSourceID, _ request: URLRequest) async -> Answer {
        guard case .ok = await MetadataRateLimiter.shared.acquire(source) else {
            MetadataLog.info(source, "The test sends no request. The allowance is gone, the source is blocked, or a run is stopped.")
            return .dailyCapReached
        }

        if let url = request.url {
            MetadataLog.info(source, "\(request.httpMethod ?? "GET") \(MetadataLog.url(url))")
        }
        if let body = request.httpBody {
            MetadataLog.debug(source, "Body: \(MetadataLog.body(body))")
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let body = MetadataLog.body(data)
            if (200..<300).contains(status) {
                await MetadataRateLimiter.shared.noteSuccess(source)
                MetadataLog.info(source, "Answer \(status): \(body)")
            } else {
                await MetadataRateLimiter.shared.noteFailure(source, status: status)
                MetadataLog.info(source, "Answer \(status): \(body)")
            }
            return .answered(status: status, body: String(decoding: data, as: UTF8.self))
        } catch {
            await MetadataRateLimiter.shared.noteFailure(source)
            MetadataLog.info(source, "The request failed: \(error.localizedDescription)")
            return .networkError
        }
    }

    /// The request with the user agent that Wikimedia needs.
    private static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("TruchiEmu/1.0 (macOS; https://github.com/JuanchoGithub/truchiemu)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30
        return request
    }

    /// The text of a key of the translation files.
    private static func text(_ key: String) -> String {
        LocalizationManager.shared.localized(key)
    }
}
