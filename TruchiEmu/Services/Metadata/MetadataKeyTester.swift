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
        switch source {
        case .screenScraper: return await testScreenScraper(input)
        case .igdb: return await testIGDB(input)
        case .theGamesDB: return await testTheGamesDB(input)
        case .mobyGames: return await testMobyGames(input)
        case .wikidata: return await testWikidata()
        case .retroAchievements: return await testRetroAchievements(input)
        case .launchbox: return testLaunchBox()
        case .libretro: return testLibretro()
        case .mame: return await testMAME()
        }
    }

    // MARK: - ScreenScraper

    /// Tests the ScreenScraper account.
    ///
    /// The service has no key for a user. The user gives the name of the
    /// account and the password. The service checks the account with the
    /// endpoint `ssuserInfos.php`.
    private static func testScreenScraper(_ input: MetadataKeyTestInput) async -> MetadataKeyTestResult {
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

        var components = URLComponents(string: "https://api.screenscraper.fr/api2/ssuserInfos.php")!
        components.queryItems = [
            URLQueryItem(name: "devid", value: "truchiemu"),
            URLQueryItem(name: "devpassword", value: "truchiemu_dev"),
            URLQueryItem(name: "softname", value: "TruchiEmu"),
            URLQueryItem(name: "ssid", value: name),
            URLQueryItem(name: "sspassword", value: password),
            URLQueryItem(name: "output", value: "json")
        ]
        guard let url = components.url else {
            return .failure(text("metadata.keyTest.failed"))
        }

        switch await send(.screenScraper, URLRequest(url: url)) {
        case .dailyCapReached:
            return .failure(text("metadata.keyTest.dailyCap"))
        case .networkError:
            return .failure(text("metadata.keyTest.networkError"))
        case .answered(let status, _):
            guard (200..<300).contains(status) else {
                return .failure(text("metadata.keyTest.screenScraperAccount"))
            }
        }

        // The account works. The app also needs the developer access of
        // ScreenScraper. The endpoint `ssinfraInfos.php` checks it.
        var infra = URLComponents(string: "https://api.screenscraper.fr/api2/ssinfraInfos.php")!
        infra.queryItems = [
            URLQueryItem(name: "devid", value: "truchiemu"),
            URLQueryItem(name: "devpassword", value: "truchiemu_dev"),
            URLQueryItem(name: "softname", value: "TruchiEmu"),
            URLQueryItem(name: "output", value: "json")
        ]
        guard let infraURL = infra.url else {
            return .failure(text("metadata.keyTest.failed"))
        }
        switch await send(.screenScraper, URLRequest(url: infraURL)) {
        case .dailyCapReached:
            return .failure(text("metadata.keyTest.dailyCap"))
        case .networkError:
            return .failure(text("metadata.keyTest.networkError"))
        case .answered(let status, _):
            guard (200..<300).contains(status) else {
                return .failure(text("metadata.keyTest.screenScraperDeveloper"))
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
            return .failure(text("metadata.keyTest.missingKey"))
        }

        let token: String
        do {
            token = try await IGDBAuth.shared.accessToken(clientID: clientID,
                                                         clientSecret: clientSecret,
                                                         forceRefresh: true)
        } catch {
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
            return .failure(text("metadata.keyTest.launchBoxMissing"))
        }
        let count = LaunchBoxSnapshotService.shared.gameCount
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
            return .failure(text("metadata.keyTest.libretroMissing"))
        }
        // The files are in one folder for each type of value.
        var count = 0
        for case let url as URL in walker where url.pathExtension.lowercased() == "dat" {
            count += 1
        }
        guard count > 0 else {
            return .failure(text("metadata.keyTest.libretroMissing"))
        }
        return .success(text("metadata.keyTest.libretroReady")
            .replacingOccurrences(of: "{count}", with: "\(count)"))
    }

    // MARK: - MAME

    /// Tests the list of the games of MAME. The list is inside the app.
    private static func testMAME() async -> MetadataKeyTestResult {
        await MAMEUnifiedService.shared.ensureLoaded()
        let count = MAMEUnifiedService.shared.database?.metadata.totalEntries ?? 0
        guard count > 0 else {
            return .failure(text("metadata.keyTest.mameMissing"))
        }
        return .success(text("metadata.keyTest.mameReady")
            .replacingOccurrences(of: "{count}", with: "\(count)"))
    }

    // MARK: - Request

    /// Sends one request and waits for the rate limiter of the source.
    private static func send(_ source: MetadataSourceID, _ request: URLRequest) async -> Answer {
        guard await MetadataRateLimiter.shared.acquire(source) else {
            return .dailyCapReached
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) {
                await MetadataRateLimiter.shared.noteSuccess(source)
            } else {
                await MetadataRateLimiter.shared.noteFailure(source, status: status)
            }
            let body = String(data: data, encoding: .utf8) ?? ""
            return .answered(status: status, body: body)
        } catch {
            await MetadataRateLimiter.shared.noteFailure(source)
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
