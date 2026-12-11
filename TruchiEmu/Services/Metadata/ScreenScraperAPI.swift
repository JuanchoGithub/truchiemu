import Foundation

/// The values and the URLs of the ScreenScraper Web API.
///
/// ScreenScraper needs two different sets of credentials:
/// - the developer credentials of the app (`devid`, `devpassword`),
/// - the account of the user (`ssid`, `sspassword`).
///
/// The app asks ScreenScraper for the developer credentials of the
/// application. The user gives only the account. Every request must hold the
/// developer credentials, so the server rejects every request while the app
/// has no developer access.
enum ScreenScraperAPI {

    // The developer credentials of the app. ScreenScraper gives these values
    // to the application, not to the user. A placeholder value does not work:
    // the server answers 403 "Vérifier vos identifiants développeur !".
    static let developerID = "truchiemu"
    static let developerPassword = "truchiemu_dev"
    static let softwareName = "TruchiEmu"

    /// The URL of an endpoint with the credentials of the app.
    ///
    /// The method sets the output to JSON. The caller adds the account of the
    /// user and the other parameters.
    static func url(endpoint: String,
                    query: [URLQueryItem] = []) -> URL? {
        var components = URLComponents(string: "https://api.screenscraper.fr/api2/\(endpoint)")!
        components.queryItems = developerItems + query + [URLQueryItem(name: "output", value: "json")]
        return components.url
    }

    /// The parameters of the credentials of the app.
    static var developerItems: [URLQueryItem] {
        [
            URLQueryItem(name: "devid", value: developerID),
            URLQueryItem(name: "devpassword", value: developerPassword),
            URLQueryItem(name: "softname", value: softwareName)
        ]
    }

    /// The parameters of the account of the user.
    static func userItems(username: String, password: String) -> [URLQueryItem] {
        [
            URLQueryItem(name: "ssid", value: username),
            URLQueryItem(name: "sspassword", value: password)
        ]
    }

    /// The number that the service uses for a system.
    static func systemID(for id: String) -> Int {
        let map: [String: Int] = [
            "nes": 3, "snes": 4, "n64": 14, "gba": 12, "gb": 9, "gbc": 10, "nds": 15,
            "genesis": 1, "sms": 2, "gamegear": 21, "saturn": 22, "dreamcast": 23,
            "psx": 57, "ps2": 58, "psp": 61, "mame": 75, "fba": 75,
            "atari2600": 26, "atari5200": 66, "atari7800": 41, "lynx": 28,
            "ngp": 25, "pce": 31, "pcfx": 72
        ]
        return map[id] ?? 0
    }

    /// The error text of an answer that is not JSON.
    ///
    /// The service sends some errors with the HTTP state 200. The body then
    /// holds a text line, such as "Erreur de login : ...". The method makes
    /// the error clear in the log.
    static func errorText(in data: Data) -> String? {
        guard (try? JSONSerialization.jsonObject(with: data)) == nil else { return nil }
        let text = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// True when the text is a JSON answer.
    ///
    /// The method finds the error text that the service sends with the HTTP
    /// state 200.
    static func isJSON(_ text: String) -> Bool {
        guard let data = text.data(using: .utf8) else { return false }
        return (try? JSONSerialization.jsonObject(with: data)) != nil
    }
}
