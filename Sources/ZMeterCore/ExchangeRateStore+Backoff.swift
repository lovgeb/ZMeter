import Foundation

/// Persisted exponential failure backoff state and scheduling for `ExchangeRateStore`.
/// Stores only consecutive failure counts and retry deadline timestamps in `UserDefaults`
/// — never URLs, headers, or response bodies.
public extension ExchangeRateStore {
    struct FailureBackoffEntry: Codable, Equatable, Hashable, Sendable {
        public let consecutiveFailureCount: Int
        public let retryAfterDeadline: Date

        public init(consecutiveFailureCount: Int, retryAfterDeadline: Date) {
            self.consecutiveFailureCount = consecutiveFailureCount
            self.retryAfterDeadline = retryAfterDeadline
        }
    }

    static let backoffDefaultsKey = "exchangeRateFailureBackoffV1"
    static let baseBackoffSeconds: TimeInterval = 60
    static let maxBackoffSeconds: TimeInterval = 3600

    /// Computes exponential backoff (60s, 120s, 240s, 480s, 960s, 1920s, capped at 3600s).
    static func backoffDelay(consecutiveFailureCount: Int) -> TimeInterval {
        let clampedCount = max(1, consecutiveFailureCount)
        let exponent = min(clampedCount - 1, 10)
        return min(maxBackoffSeconds, baseBackoffSeconds * pow(2.0, Double(exponent)))
    }

    func failureBackoffEntry() -> FailureBackoffEntry? {
        lock.lock()
        defer { lock.unlock() }
        return backoffEntry
    }

    func remainingFailureBackoff(now: Date = Date()) -> TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = backoffEntry else { return nil }
        let remaining = entry.retryAfterDeadline.timeIntervalSince(now)
        if !remaining.isFinite || remaining <= 0 {
            return nil
        }
        if remaining > Self.maxBackoffSeconds {
            clearFailureBackoffLocked()
            return nil
        }
        return remaining
    }

    func isInFailureBackoff(now: Date = Date()) -> Bool {
        remainingFailureBackoff(now: now) != nil
    }
}

extension ExchangeRateStore {
    static func backoffDefaultsKey(for tableKey: String) -> String {
        tableKey == defaultsKey ? backoffDefaultsKey : "\(tableKey).failureBackoffV1"
    }

    static func loadBackoffEntry(from defaults: UserDefaults, key: String) -> FailureBackoffEntry? {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode(FailureBackoffEntry.self, from: data),
              decoded.consecutiveFailureCount > 0,
              decoded.retryAfterDeadline.timeIntervalSince1970.isFinite else { return nil }
        return decoded
    }

    @discardableResult
    func recordFailure(at now: Date) -> FailureBackoffEntry {
        lock.lock()
        defer { lock.unlock() }
        let priorCount: Int
        if let existing = backoffEntry {
            let remaining = existing.retryAfterDeadline.timeIntervalSince(now)
            priorCount = (!remaining.isFinite || remaining > Self.maxBackoffSeconds)
                ? 0
                : existing.consecutiveFailureCount
        } else {
            priorCount = 0
        }
        let nextCount = priorCount + 1
        let delay = Self.backoffDelay(consecutiveFailureCount: nextCount)
        let updated = FailureBackoffEntry(
            consecutiveFailureCount: nextCount,
            retryAfterDeadline: now.addingTimeInterval(delay)
        )
        backoffEntry = updated
        persistBackoffLocked()
        return updated
    }

    func clearFailureBackoff() {
        lock.lock()
        defer { lock.unlock() }
        clearFailureBackoffLocked()
    }

    private func clearFailureBackoffLocked() {
        backoffEntry = nil
        defaults.removeObject(forKey: Self.backoffDefaultsKey(for: defaultsKey))
    }

    private func persistBackoffLocked() {
        let storageKey = Self.backoffDefaultsKey(for: defaultsKey)
        guard let entry = backoffEntry else {
            defaults.removeObject(forKey: storageKey)
            return
        }
        guard let data = try? JSONEncoder().encode(entry) else { return }
        defaults.set(data, forKey: storageKey)
    }
}
