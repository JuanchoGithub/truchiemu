import Foundation

/// Helpers for the logs of the metadata sources.
///
/// The helpers keep the secret values out of the log file. A log line may
/// show the name of a secret parameter, but never its value.
enum MetadataLog {

    /// The query parameters that hold a secret.
    private static let secretNames: Set<String> = [
        "sspassword", "devpassword", "apikey", "api_key",
        "client_secret", "client_id", "y", "token", "key"
    ]

    /// The category of the log lines of a source.
    static func category(_ source: MetadataSourceID) -> String {
        "Metadata-\(source.rawValue)"
    }

    /// Writes an important event of a source. The line is in every log level
    /// that holds info.
    static func info(_ source: MetadataSourceID, _ message: String) {
        LoggerService.info(category: category(source), message)
    }

    /// Writes the details of a source. The line is only in a debug or extreme
    /// log level.
    ///
    /// The message is an autoclosure, so a Release build never builds the
    /// text of a detail line.
    static func debug(_ source: MetadataSourceID, _ message: @autoclosure () -> String) {
        #if LOG_DEBUG
        LoggerService.debug(category: category(source), message())
        #endif
    }

    /// The URL with the secret values replaced by three stars.
    ///
    /// The method also removes the user and the password of the URL itself.
    static func url(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        components.user = nil
        components.password = nil
        components.queryItems = components.queryItems?.map { item in
            guard secretNames.contains(item.name.lowercased()) else { return item }
            return URLQueryItem(name: item.name, value: "***")
        }
        return components.string ?? url.absoluteString
    }

    /// The start of the body of an answer.
    ///
    /// The method removes the line breaks. The default limit keeps the log
    /// file small. A server error is usually one short line.
    static func body(_ data: Data, limit: Int = 400) -> String {
        let text = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "..."
    }
}
