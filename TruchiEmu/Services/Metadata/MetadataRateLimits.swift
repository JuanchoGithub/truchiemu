import Foundation

/// The request budget of each metadata source.
///
/// The values are conservative. The app must never use the full allowance of
/// a service. The daily cap stops a long run before it reaches the limit of
/// the service.
enum MetadataRateLimits {
    struct Limit {
        /// The shortest time between two requests, in seconds.
        let minInterval: TimeInterval
        /// The number of requests that may run at the same time.
        let maxConcurrent: Int
        /// The number of requests in one day. The app stops at this number.
        let dailyCap: Int

        init(minInterval: TimeInterval, maxConcurrent: Int, dailyCap: Int) {
            self.minInterval = minInterval
            self.maxConcurrent = maxConcurrent
            self.dailyCap = dailyCap
        }
    }

    static func limit(for source: MetadataSourceID) -> Limit {
        switch source {
        case .screenScraper:
            // ScreenScraper allows one request per second for each thread.
            // The daily cap is far below the allowance of a free account.
            return Limit(minInterval: 1.0, maxConcurrent: 1, dailyCap: 3_000)
        case .igdb:
            // Twitch allows four requests per second. The app uses one
            // request at a time and stops after the daily cap.
            return Limit(minInterval: 0.3, maxConcurrent: 1, dailyCap: 8_000)
        case .theGamesDB:
            // TheGamesDB uses a monthly allowance. The daily cap keeps the
            // app well below it.
            return Limit(minInterval: 0.5, maxConcurrent: 1, dailyCap: 1_500)
        case .mobyGames:
            // MobyGames allows one request per second for a free key.
            return Limit(minInterval: 1.0, maxConcurrent: 1, dailyCap: 2_000)
        case .wikidata:
            // Wikimedia asks for one request per second and for a descriptive
            // user agent.
            return Limit(minInterval: 1.0, maxConcurrent: 1, dailyCap: 3_000)
        case .retroAchievements:
            // The project rule allows two requests at the same time. The
            // server sends a 429 answer above that number.
            return Limit(minInterval: 0.4, maxConcurrent: 2, dailyCap: 5_000)
        case .launchbox, .libretro, .mame:
            // Local sources. They do not use the limiter.
            return Limit(minInterval: 0, maxConcurrent: 1, dailyCap: Int.max)
        }
    }

    /// The keys of the daily counters in the settings.
    static func counterKey(for source: MetadataSourceID) -> String {
        "metadata_requests_\(source.rawValue)"
    }
}
