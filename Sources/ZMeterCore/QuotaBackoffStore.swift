import Foundation

/// Persisted per-provider exponential backoff store for HTTP 429 rate-limit responses.
/// Stores only provider source keys, consecutive 429 counts, and deadline timestamps
/// in `UserDefaults` — never credentials or response bodies.
public final class QuotaBackoffStore: @unchecked Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let consecutive429Count: Int
        public let retryAfterDeadline: Date

        public init(consecutive429Count: Int, retryAfterDeadline: Date) {
            self.consecutive429Count = consecutive429Count
            self.retryAfterDeadline = retryAfterDeadline
        }
    }

    public static let defaultsKey = "quotaRateLimitBackoffV1"
    public static let baseBackoffSeconds: TimeInterval = 60
    public static let maxBackoffSeconds: TimeInterval = 900
    public static let maxRetryAfterSeconds: TimeInterval = DirectAPIHTTPTransport.maxRetryAfterSeconds

    private let defaults: UserDefaults
    private let storageKey: String
    private let lock = NSLock()
    private var entries: [String: Entry]

    public init(
        defaults: UserDefaults = .standard,
        storageKey: String = QuotaBackoffStore.defaultsKey,
        now: Date = Date()
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        let loaded = Self.loadEntries(from: defaults, key: storageKey, now: now)
        entries = loaded.entries
        if loaded.didClamp {
            persistLocked()
        }
    }

    /// Computes exponential backoff (60s, 120s, 240s, 480s, capped at 900s) and applies
    /// `Retry-After` strictly as a bounded floor-raiser (capped at `maxRetryAfterSeconds`)
    /// so values like `Retry-After: 0` never shorten the exponential cooldown and extreme
    /// headers can never lock out polling indefinitely.
    public static func backoffDelay(
        consecutive429Count: Int,
        retryAfter: TimeInterval? = nil
    ) -> TimeInterval {
        let clampedCount = max(1, consecutive429Count)
        let exponent = min(clampedCount - 1, 10)
        let exponential = min(maxBackoffSeconds, baseBackoffSeconds * pow(2.0, Double(exponent)))
        if let retryAfter, retryAfter.isFinite, retryAfter > 0 {
            let cappedRetryAfter = min(retryAfter, maxRetryAfterSeconds)
            return max(exponential, cappedRetryAfter)
        }
        return exponential
    }

    public func entry(for source: QuotaSource) -> Entry? {
        entry(forKey: source.rawValue)
    }

    public func entry(forKey key: String) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        return entries[key]
    }

    public func isInBackoff(for source: QuotaSource, at now: Date = Date()) -> Bool {
        remainingBackoff(for: source, at: now) != nil
    }

    public func remainingBackoff(for source: QuotaSource, at now: Date = Date()) -> TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[source.rawValue] else { return nil }
        let remaining = entry.retryAfterDeadline.timeIntervalSince(now)
        guard remaining.isFinite, remaining > 0 else { return nil }
        return min(remaining, Self.maxRetryAfterSeconds)
    }

    @discardableResult
    public func recordRateLimit(
        for source: QuotaSource,
        retryAfter: TimeInterval? = nil,
        at now: Date = Date()
    ) -> Entry {
        lock.lock()
        defer { lock.unlock() }
        let key = source.rawValue
        let nextCount = (entries[key]?.consecutive429Count ?? 0) + 1
        let delay = Self.backoffDelay(consecutive429Count: nextCount, retryAfter: retryAfter)
        let updated = Entry(
            consecutive429Count: nextCount,
            retryAfterDeadline: now.addingTimeInterval(delay)
        )
        entries[key] = updated
        persistLocked()
        return updated
    }

    public func recordSuccess(for source: QuotaSource) {
        lock.lock()
        defer { lock.unlock() }
        guard entries.removeValue(forKey: source.rawValue) != nil else { return }
        persistLocked()
    }

    public func clearAll() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        defaults.removeObject(forKey: storageKey)
    }

    public func activeBackoffEntries(at now: Date = Date()) -> [String: Entry] {
        lock.lock()
        defer { lock.unlock() }
        let maxDeadline = now.addingTimeInterval(Self.maxRetryAfterSeconds)
        var active: [String: Entry] = [:]
        for (key, entry) in entries where entry.retryAfterDeadline > now {
            let clampedDeadline = min(entry.retryAfterDeadline, maxDeadline)
            active[key] = Entry(
                consecutive429Count: entry.consecutive429Count,
                retryAfterDeadline: clampedDeadline
            )
        }
        return active
    }

    private func persistLocked() {
        if entries.isEmpty {
            defaults.removeObject(forKey: storageKey)
            return
        }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: storageKey)
    }

    private static func loadEntries(
        from defaults: UserDefaults,
        key: String,
        now: Date = Date()
    ) -> (entries: [String: Entry], didClamp: Bool) {
        guard let data = defaults.data(forKey: key), let decoded = try? JSONDecoder().decode(
            [String: Entry].self,
            from: data
        ) else { return ([:], false) }
        let maxDeadline = now.addingTimeInterval(maxRetryAfterSeconds)
        var sanitized: [String: Entry] = [:]
        var didClamp = false
        for (sourceKey, entry) in decoded {
            let referenceInterval = entry.retryAfterDeadline.timeIntervalSinceReferenceDate
            if !referenceInterval.isFinite || entry.retryAfterDeadline > maxDeadline {
                sanitized[sourceKey] = Entry(
                    consecutive429Count: entry.consecutive429Count,
                    retryAfterDeadline: maxDeadline
                )
                didClamp = true
            } else {
                sanitized[sourceKey] = entry
            }
        }
        return (sanitized, didClamp)
    }
}
