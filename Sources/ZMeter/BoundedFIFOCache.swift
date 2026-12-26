import Foundation
import ZMeterCore

/// Generic bounded FIFO cache with hit/miss counters and an optional bypass path
/// that skips key construction and storage insertion for non-cacheable inputs.
final class BoundedFIFOCache<Key: Hashable, Value> {
    let maxEntries: Int
    private var storage: [Key: Value] = [:]
    private var insertionOrder: [Key] = []

    private(set) var hitCount = 0
    private(set) var missCount = 0

    var count: Int {
        storage.count
    }

    init(maxEntries: Int = 8) {
        self.maxEntries = max(1, maxEntries)
    }

    func value(
        for key: Key,
        compute: () -> Value
    ) -> Value {
        value(
            bypassingCache: false,
            key: { key },
            compute: compute
        )
    }

    func value(
        bypassingCache: Bool = false,
        key: () -> Key,
        compute: () -> Value
    ) -> Value {
        if bypassingCache {
            missCount += 1
            return compute()
        }
        let resolvedKey = key()
        if let cached = storage[resolvedKey] {
            hitCount += 1
            return cached
        }
        missCount += 1
        let computed = compute()
        if storage.count >= maxEntries, !insertionOrder.isEmpty {
            let evicted = insertionOrder.removeFirst()
            storage.removeValue(forKey: evicted)
        }
        storage[resolvedKey] = computed
        insertionOrder.append(resolvedKey)
        return computed
    }

    func invalidate() {
        storage.removeAll(keepingCapacity: true)
        insertionOrder.removeAll(keepingCapacity: true)
    }
}

func hasNonFiniteSubscriptionAmount(_ subscriptions: [String: [AgentSubscription]]) -> Bool {
    subscriptions.values.contains { entries in
        entries.contains { !$0.amount.isFinite }
    }
}
