import Foundation

/// Holds the access token of the IGDB service.
///
/// The service uses the Twitch account system. The app sends the client ID and
/// the client secret of the user to get a token. The token is valid for a few
/// hours. The app keeps the token until it is close to the end of its life.
actor IGDBAuth {
    static let shared = IGDBAuth()

    private var token: String?
    private var tokenExpiry: Date = .distantPast

    init() {}

    /// True when the user gave the app a client ID and a client secret.
    nonisolated var isConfigured: Bool {
        MetadataCredentials.hasIGDBCredentials
    }

    /// The access token. The method asks for a new token when the old token
    /// is close to the end of its life.
    func accessToken() async throws -> String {
        guard MetadataCredentials.hasIGDBCredentials else {
            throw IGDBAuthError.noCredentials
        }
        if let token, tokenExpiry.timeIntervalSinceNow > 300 {
            return token
        }

        var components = URLComponents(string: "https://id.twitch.tv/oauth2/token")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: MetadataCredentials.igdbClientID),
            URLQueryItem(name: "client_secret", value: MetadataCredentials.igdbClientSecret),
            URLQueryItem(name: "grant_type", value: "client_credentials")
        ]
        guard let url = components.url else { throw IGDBAuthError.noToken }

        let (data, response) = try await URLSession.shared.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newToken = json["access_token"] as? String,
              !newToken.isEmpty
        else { throw IGDBAuthError.noToken }

        let lifetime = (json["expires_in"] as? Double) ?? 3600
        token = newToken
        tokenExpiry = Date().addingTimeInterval(lifetime)
        return newToken
    }
}

enum IGDBAuthError: Error {
    case noCredentials
    case noToken
}
