import Foundation

/// Cache key identifying a serialized local API or MCP tool JSON payload for a specific
/// `LocalAPIStateBox` revision, route path, normalized query parameters, and optional
/// time-dependent staleness bucket (`ageSeconds` and `isStale`).
public struct LocalAPIResponseCacheKey: Hashable, Sendable {
    public let revision: Int
    public let routePath: String
    public let normalizedQuery: String
    public let ageSeconds: Int?
    public let isStale: Bool?

    public init(
        revision: Int,
        routePath: String,
        normalizedQuery: String = "",
        ageSeconds: Int? = nil,
        isStale: Bool? = nil
    ) {
        self.revision = revision
        self.routePath = routePath
        self.normalizedQuery = normalizedQuery
        self.ageSeconds = ageSeconds
        self.isStale = isStale
    }

    /// Normalizes a query dictionary into a deterministic sorted `key=value` string.
    public static func normalizeQueryItems(_ queryItems: [String: String]) -> String {
        guard !queryItems.isEmpty else { return "" }
        return queryItems.keys.sorted().compactMap { key in
            guard let value = queryItems[key] else { return nil }
            return "\(key)=\(value)"
        }.joined(separator: "&")
    }
}

/// Bounded, thread-safe response cache keyed by `LocalAPIStateBox` revision and request
/// parameters. Automatically evicts all prior-revision entries when a newer revision is
/// observed and enforces an upper bound on entry count using FIFO eviction.
public final class LocalAPIResponseCache: @unchecked Sendable {
    public static let defaultMaxEntries = 64

    private let lock = NSLock()
    private let maxEntries: Int
    private var activeRevision: Int?
    private var dataEntries: [LocalAPIResponseCacheKey: Data] = [:]
    private var textEntries: [LocalAPIResponseCacheKey: String] = [:]
    private var insertionOrder: [LocalAPIResponseCacheKey] = []
    private var hits: Int = 0
    private var misses: Int = 0

    public init(maxEntries: Int = defaultMaxEntries) {
        self.maxEntries = max(1, maxEntries)
    }

    public var count: Int {
        lock.lock()
        let current = dataEntries.count
        lock.unlock()
        return current
    }

    public var hitCount: Int {
        lock.lock()
        let current = hits
        lock.unlock()
        return current
    }

    public var missCount: Int {
        lock.lock()
        let current = misses
        lock.unlock()
        return current
    }

    public func data(for key: LocalAPIResponseCacheKey) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        pruneIfNewerRevisionLocked(key.revision)
        if let cached = dataEntries[key] {
            hits += 1
            return cached
        }
        misses += 1
        return nil
    }

    public func store(_ data: Data, for key: LocalAPIResponseCacheKey, utf8Text: String? = nil) {
        lock.lock()
        defer { lock.unlock() }
        if let current = activeRevision, key.revision < current {
            return
        }
        pruneIfNewerRevisionLocked(key.revision)
        if dataEntries[key] == nil {
            while dataEntries.count >= maxEntries, !insertionOrder.isEmpty {
                let oldest = insertionOrder.removeFirst()
                dataEntries.removeValue(forKey: oldest)
                textEntries.removeValue(forKey: oldest)
            }
            insertionOrder.append(key)
        }
        dataEntries[key] = data
        if let utf8Text {
            textEntries[key] = utf8Text
        }
    }

    /// Returns a cached UTF-8 JSON string for `key` if present, deriving and caching the
    /// string from cached `Data` if only raw bytes were previously stored (e.g. by a REST
    /// endpoint hit prior to an MCP tool call on the same revision).
    public func text(for key: LocalAPIResponseCacheKey) -> String? {
        lock.lock()
        defer { lock.unlock() }
        pruneIfNewerRevisionLocked(key.revision)
        if let cachedText = textEntries[key] {
            hits += 1
            return cachedText
        }
        if let cachedData = dataEntries[key] {
            let decoded = String(bytes: cachedData, encoding: .utf8) ?? "{}"
            textEntries[key] = decoded
            hits += 1
            return decoded
        }
        misses += 1
        return nil
    }

    public func removeAll() {
        lock.lock()
        dataEntries.removeAll(keepingCapacity: true)
        textEntries.removeAll(keepingCapacity: true)
        insertionOrder.removeAll(keepingCapacity: true)
        activeRevision = nil
        lock.unlock()
    }

    private func pruneIfNewerRevisionLocked(_ revision: Int) {
        if let current = activeRevision {
            if revision > current {
                dataEntries.removeAll(keepingCapacity: true)
                textEntries.removeAll(keepingCapacity: true)
                insertionOrder.removeAll(keepingCapacity: true)
                activeRevision = revision
            }
        } else {
            activeRevision = revision
        }
    }
}
