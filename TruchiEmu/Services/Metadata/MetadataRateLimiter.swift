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
///
/// The waits stop when the user stops the run. The method `requestStop` sets
/// the signal. Every wait then ends in less than one second, so the user does
/// not wait for the end of a long backoff.
actor MetadataRateLimiter {
    static let shared = MetadataRateLimiter()

    private struct SourceState {
        var nextAllowed: Date = .distantPast
        var inFlight: Int = 0
        var backoffUntil: Date = .distantPast
        var backoffSeconds: TimeInterval = 0
        var requestsToday: Int = 0
        var counterDay: String = ""
        /// The time when the allowance of the source comes back. The value is
        /// `.distantPast` when the source is not blocked.
        var blockedUntil: Date = .distantPast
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

    /// True when the user stopped the run. Every wait ends quickly.
    private var stopped = false

    init() {}

    // MARK: - Public API

    /// The result of a wait for a request slot.
    enum AcquireResult: Equatable {
        /// The source may send the request now.
        case ok
        /// The source has no remaining allowance. It sends no request.
        case dailyCap
        /// The user stopped the run. The source sends no request.
        case stopped
    }

    /// Waits until the source may send one request.
    ///
    /// The method returns `.dailyCap` when the daily cap of the source is
    /// reached, and `.stopped` when the user stopped the run. The caller must
    /// send no request when the result is not `.ok`.
    func acquire(_ source: MetadataSourceID) async -> AcquireResult {
        if stopped { return .stopped }

        let limit = MetadataRateLimits.limit(for: source)
        guard limit.dailyCap != Int.max else { return .ok }

        await rollDayIfNeeded(source)

        if let blockedUntil = states[source]?.blockedUntil, blockedUntil > Date() {
            #if LOG_DEBUG
            LoggerService.debug(category: "MetadataRate",
                "The source \(source.rawValue) is blocked until \(blockedUntil).")
            #endif
            return .dailyCap
        }

        guard states[source]?.requestsToday ?? 0 < limit.dailyCap else {
            #if LOG_DEBUG
            LoggerService.debug(category: "MetadataRate", "Daily cap reached for \(source.rawValue)")
            #endif
            return .dailyCap
        }

        // Wait for a free slot.
        while (states[source]?.inFlight ?? 0) >= limit.maxConcurrent {
            if stopped { return .stopped }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        if stopped { return .stopped }

        // Take the slot before the wait. The method releases the actor during
        // the wait. Another request must not pass the check above while this
        // request waits. The next allowed time moves forward at the same step,
        // so two requests cannot start together.
        var reserved = states[source] ?? SourceState()
        reserved.inFlight += 1
        let now = Date()
        let waitUntil = max(reserved.nextAllowed, reserved.backoffUntil)
        reserved.nextAllowed = waitUntil.addingTimeInterval(limit.minInterval)
        states[source] = reserved

        // Wait for the minimum interval and for the end of a backoff.
        if waitUntil > now {
            let delay = waitUntil.timeIntervalSince(now)
            // A long wait is important for the user. The run looks stopped
            // when no line explains the wait.
            if delay >= 5 {
                LoggerService.info(category: "MetadataRate",
                    "The request to \(source.rawValue) waits \(Int(delay.rounded())) s. The server asked the app to slow down.")
            }
            guard await sleepCheckingStop(delay) else {
                // The user stopped the run during the wait. Give the slot back.
                var released = states[source] ?? SourceState()
                released.inFlight = max(0, released.inFlight - 1)
                states[source] = released
                return .stopped
            }
        }

        return .ok
    }

    /// Stops every wait. The run calls the method when the user stops it.
    func requestStop() {
        stopped = true
    }

    /// Clears the stop signal. The run calls the method when it starts.
    func clearStop() {
        stopped = false
    }

    /// True when the user stopped the run. A long local job, such as the read
    /// of the RetroAchievements hubs, checks the value between two steps.
    func stopRequested() -> Bool {
        stopped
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
            LoggerService.info(category: "MetadataRate",
                "The source \(source.rawValue) answered \(status ?? 0). The next request waits \(Int(state.backoffSeconds)) s.")
        case 430, 401, 403:
            // The daily allowance of the service is gone, or the service
            // refused the credentials. The app sends no more requests to the
            // service today. A wrong key must not send one request for each
            // game of the library.
            state.requestsToday = MetadataRateLimits.limit(for: source).dailyCap
            stopReasons[source] = status == 430 ? .allowance : .credentials
            LoggerService.info(category: "MetadataRate",
                "The source \(source.rawValue) answered \(status ?? 0). The app sends no more requests to it today.")
        default:
            break
        }
        states[source] = state
        await persistCount(source)
    }

    /// Stops a source until the service gives the allowance back.
    ///
    /// The method writes the time into the settings. The next runs read the
    /// time, so the app sends no request to the source before that time. A
    /// service that sends `remaining_monthly_allowance: 0` needs this method:
    /// a short backoff cannot help, because the allowance of the month is
    /// gone.
    func block(_ source: MetadataSourceID,
               reason: StopReason,
               until: Date?,
               detail: String) async {
        var state = states[source] ?? SourceState()
        state.inFlight = max(0, state.inFlight - 1)
        state.requestsToday += 1
        state.backoffSeconds = 0
        state.backoffUntil = .distantPast
        if let until {
            state.blockedUntil = until
        }
        states[source] = state
        stopReasons[source] = reason
        if let until {
            await Self.saveBlock(until, for: source)
        }
        await persistCount(source)
        LoggerService.info(category: "Metadata-\(source.rawValue)",
            "The app sends no more requests to the source. \(detail)")
    }

    /// The number of requests that the source sent today.
    func requestsToday(_ source: MetadataSourceID) async -> Int {
        await rollDayIfNeeded(source)
        return states[source]?.requestsToday ?? 0
    }

    /// True when the source may not send more requests.
    func dailyCapReached(_ source: MetadataSourceID) async -> Bool {
        let limit = MetadataRateLimits.limit(for: source)
        guard limit.dailyCap != Int.max else { return false }
        await rollDayIfNeeded(source)
        if let blockedUntil = states[source]?.blockedUntil, blockedUntil > Date() {
            return true
        }
        return (states[source]?.requestsToday ?? 0) >= limit.dailyCap
    }

    /// The reason that the source stopped, when it stopped.
    func stopReason(_ source: MetadataSourceID) async -> StopReason? {
        await rollDayIfNeeded(source)
        return stopReasons[source]
    }

    // MARK: - Waits

    /// Waits for the given time and returns false when the user stops the run.
    ///
    /// The method sleeps in short parts. A single long sleep would ignore the
    /// stop signal for its full length, and the stop button would look broken.
    private func sleepCheckingStop(_ seconds: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while true {
            if stopped { return false }
            let left = deadline.timeIntervalSinceNow
            if left <= 0 { return true }
            try? await Task.sleep(nanoseconds: UInt64(min(left, 0.25) * 1_000_000_000))
        }
    }

    // MARK: - Daily counter

    private func rollDayIfNeeded(_ source: MetadataSourceID) async {
        let today = Self.dayKey()
        var state = states[source] ?? SourceState()
        if state.counterDay != today {
            state.counterDay = today
            state.requestsToday = await storedCount(source)
            state.blockedUntil = await Self.loadBlock(source) ?? .distantPast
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

    // MARK: - Block of a source

    /// The key of the block of a source in the settings.
    private static func blockKey(_ source: MetadataSourceID) -> String {
        "metadata_blocked_\(source.rawValue)"
    }

    /// The time when the allowance of the source comes back.
    ///
    /// The value is nil when the settings hold no block, or when the block is
    /// over. A block that is over no longer stops the source.
    static func loadBlock(_ source: MetadataSourceID) async -> Date? {
        let key = blockKey(source)
        let data = await MainActor.run { AppSettings.getData(key) }
        guard let data,
              let block = try? JSONDecoder().decode(Block.self, from: data),
              block.until > Date()
        else { return nil }
        return block.until
    }

    /// Writes the time when the allowance of the source comes back.
    private static func saveBlock(_ until: Date, for source: MetadataSourceID) async {
        guard let data = try? JSONEncoder().encode(Block(until: until)) else { return }
        let key = blockKey(source)
        await MainActor.run { AppSettings.setData(key, value: data) }
    }

    private struct Block: Codable {
        var until: Date
    }

    private static func dayKey() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        return formatter.string(from: Date())
    }
}
