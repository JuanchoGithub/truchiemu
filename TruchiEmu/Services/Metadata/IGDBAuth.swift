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
    var isConfigured: Bool {
        get async {
            await MainActor.run { MetadataCredentials.hasIGDBCredentials }
        }
    }

    /// The access token. The method asks for a new token when the old token
    /// is close to the end of its life.
    ///
    /// The method can use other values than the saved ones. The method does
    /// not keep a token of other values, because the token belongs to the
    /// client ID of the saved values.
    func accessToken(clientID: String? = nil,
                     clientSecret: String? = nil,
                     forceRefresh: Bool = false) async throws -> String {
        // The settings live on the main actor. The method reads them there.
        let saved = await MainActor.run {
            (MetadataCredentials.igdbClientID, MetadataCredentials.igdbClientSecret)
        }
        let id = (clientID ?? saved.0)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = (clientSecret ?? saved.1)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !secret.isEmpty else {
            throw IGDBAuthError.noCredentials
        }

        // Only the saved values may use the cached token.
        let useCache = clientID == nil && clientSecret == nil
        if useCache, !forceRefresh, let token, tokenExpiry.timeIntervalSinceNow > 300 {
            return token
        }

        // The service asks for a POST request with the values in the body.
        var components = URLComponents(string: "https://id.twitch.tv/oauth2/token")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: id),
            URLQueryItem(name: "client_secret", value: secret),
            URLQueryItem(name: "grant_type", value: "client_credentials")
        ]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = components.percentEncodedQuery?.data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newToken = json["access_token"] as? String,
              !newToken.isEmpty
        else { throw IGDBAuthError.noToken }

        let lifetime = (json["expires_in"] as? Double) ?? 3600
        if useCache {
            token = newToken
            tokenExpiry = Date().addingTimeInterval(lifetime)
        }
        return newToken
    }
}

enum IGDBAuthError: Error {
    case noCredentials
    case noToken
}
