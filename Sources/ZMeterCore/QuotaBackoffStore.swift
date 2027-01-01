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

    private let defaults: UserDefaults
    private let storageKey: String
    private let lock = NSLock()
    private var entries: [String: Entry]

    public init(
        defaults: UserDefaults = .standard,
        storageKey: String = QuotaBackoffStore.defaultsKey
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        entries = Self.loadEntries(from: defaults, key: storageKey)
    }

    /// Computes exponential backoff (60s, 120s, 240s, 480s, capped at 900s) and applies
    /// `Retry-After` strictly as a floor-raiser so values like `Retry-After: 0` never
    /// shorten the exponential cooldown.
    public static func backoffDelay(
        consecutive429Count: Int,
        retryAfter: TimeInterval? = nil
    ) -> TimeInterval {
        let clampedCount = max(1, consecutive429Count)
        let exponent = min(clampedCount - 1, 10)
        let exponential = min(maxBackoffSeconds, baseBackoffSeconds * pow(2.0, Double(exponent)))
        if let retryAfter, retryAfter.isFinite, retryAfter > 0 {
            return max(exponential, retryAfter)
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
        return remaining > 0 ? remaining : nil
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
        return entries.filter { $0.value.retryAfterDeadline > now }
    }

    private func persistLocked() {
        if entries.isEmpty {
            defaults.removeObject(forKey: storageKey)
            return
        }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: storageKey)
    }

    private static func loadEntries(from defaults: UserDefaults, key: String) -> [String: Entry] {
        guard let data = defaults.data(forKey: key), let decoded = try? JSONDecoder().decode(
            [String: Entry].self,
            from: data
        ) else { return [:] }
        return decoded
    }
}
