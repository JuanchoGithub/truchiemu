import Foundation

/// Controls the request rate of every metadata source.
///
/// The limiter holds three rules for each source:
/// - The time between two requests is at least the minimum interval.
/// - The number of requests that run at the same time is at most the limit.
/// - The number of requests in one day is at most the daily cap.
///
/// After a `429` answer the limiter waits longer before the next request. The
/// wait time grows with each failure.
actor MetadataRateLimiter {
    static let shared = MetadataRateLimiter()

    private struct SourceState {
        var nextAllowed: Date = .distantPast
        var inFlight: Int = 0
        var backoffUntil: Date = .distantPast
        var backoffSeconds: TimeInterval = 0
        var requestsToday: Int = 0
        var counterDay: String = ""
    }

    private var states: [MetadataSourceID: SourceState] = [:]

    /// The reason that the source stopped for the day.
    enum StopReason {
        /// The source refused the credentials.
        case credentials
        /// The daily allowance of the source is gone.
        case allowance
    }

    /// The reason of each source that stopped. A source stops after a `401`,
    /// `403`, or `430` answer.
    private var stopReasons: [MetadataSourceID: StopReason] = [:]

    init() {}

    // MARK: - Public API

    /// Waits until the source may send one request.
    ///
    /// The method returns false when the daily cap of the source is reached.
    /// The caller must stop when the method returns false.
    func acquire(_ source: MetadataSourceID) async -> Bool {
        let limit = MetadataRateLimits.limit(for: source)
        guard limit.dailyCap != Int.max else { return true }

        await rollDayIfNeeded(source)

        guard states[source]?.requestsToday ?? 0 < limit.dailyCap else {
            #if LOG_DEBUG
            LoggerService.debug(category: "MetadataRate", "Daily cap reached for \(source.rawValue)")
            #endif
            return false
        }

        // Wait for a free slot.
        while (states[source]?.inFlight ?? 0) >= limit.maxConcurrent {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        // Take the slot before the wait. The method releases the actor during
        // the wait. Another request must not pass the check above while this
        // request waits.
        var reserved = states[source] ?? SourceState()
        reserved.inFlight += 1
        states[source] = reserved

        // Wait for the minimum interval and for the end of a backoff.
        let now = Date()
        let waitUntil = max(reserved.nextAllowed, reserved.backoffUntil)
        if waitUntil > now {
            let delay = waitUntil.timeIntervalSince(now)
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }

        var updated = states[source] ?? SourceState()
        updated.nextAllowed = Date().addingTimeInterval(limit.minInterval)
        states[source] = updated
        return true
    }

    /// Marks the end of a request.
    func noteSuccess(_ source: MetadataSourceID) async {
        var state = states[source] ?? SourceState()
        state.inFlight = max(0, state.inFlight - 1)
        state.requestsToday += 1
        state.backoffSeconds = 0
        state.backoffUntil = .distantPast
        states[source] = state
        await persistCount(source)
    }

    /// Marks the end of a request that failed.
    ///
    /// A failed request still uses the allowance of the service. The method
    /// counts it, so a wrong key cannot send a request for every game.
    func noteFailure(_ source: MetadataSourceID, status: Int? = nil) async {
        var state = states[source] ?? SourceState()
        state.inFlight = max(0, state.inFlight - 1)
        state.requestsToday += 1
        switch status {
        case 429, 431:
            // The server asks the app to slow down. The wait time grows with
            // each answer of this kind. The answer 431 means that the service
            // received too many names that it does not know.
            state.backoffSeconds = state.backoffSeconds == 0 ? 30 : min(state.backoffSeconds * 2, 600)
            state.backoffUntil = Date().addingTimeInterval(state.backoffSeconds)
            #if LOG_DEBUG
            LoggerService.debug(category: "MetadataRate", "\(status ?? 0) from \(source.rawValue): wait \(Int(state.backoffSeconds))s")
            #endif
        case 430, 401, 403:
            // The daily allowance of the service is gone, or the service
            // refused the credentials. The app sends no more requests to the
            // service today. A wrong key must not send one request for each
            // game of the library.
            state.requestsToday = MetadataRateLimits.limit(for: source).dailyCap
            stopReasons[source] = status == 430 ? .allowance : .credentials
            #if LOG_DEBUG
            LoggerService.debug(category: "MetadataRate", "\(status ?? 0) from \(source.rawValue): the source stops for today")
            #endif
        default:
            break
        }
        states[source] = state
        await persistCount(source)
    }

    /// The number of requests that the source sent today.
    func requestsToday(_ source: MetadataSourceID) async -> Int {
        await rollDayIfNeeded(source)
        return states[source]?.requestsToday ?? 0
    }

    /// True when the source may not send more requests today.
    func dailyCapReached(_ source: MetadataSourceID) async -> Bool {
        let limit = MetadataRateLimits.limit(for: source)
        guard limit.dailyCap != Int.max else { return false }
        await rollDayIfNeeded(source)
        return (states[source]?.requestsToday ?? 0) >= limit.dailyCap
    }

    /// The reason that the source stopped, when it stopped.
    func stopReason(_ source: MetadataSourceID) async -> StopReason? {
        await rollDayIfNeeded(source)
        return stopReasons[source]
    }

    // MARK: - Daily counter

    private func rollDayIfNeeded(_ source: MetadataSourceID) async {
        let today = Self.dayKey()
        var state = states[source] ?? SourceState()
        if state.counterDay != today {
            state.counterDay = today
            state.requestsToday = await storedCount(source)
            states[source] = state
            stopReasons[source] = nil
        }
    }

    private func persistCount(_ source: MetadataSourceID) async {
        let count = states[source]?.requestsToday ?? 0
        let key = MetadataRateLimits.counterKey(for: source)
        let day = Self.dayKey()
        let payload = DailyCounter(day: day, count: count)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        await MainActor.run {
            AppSettings.setData(key, value: data)
        }
    }

    private func storedCount(_ source: MetadataSourceID) async -> Int {
        let key = MetadataRateLimits.counterKey(for: source)
        let day = Self.dayKey()
        let data = await MainActor.run { AppSettings.getData(key) }
        guard let data,
              let payload = try? JSONDecoder().decode(DailyCounter.self, from: data),
              payload.day == day
        else { return 0 }
        return payload.count
    }

    private struct DailyCounter: Codable {
        var day: String
        var count: Int
    }

    private static func dayKey() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        return formatter.string(from: Date())
    }
}
