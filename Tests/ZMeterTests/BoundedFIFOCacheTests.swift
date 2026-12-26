import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class BoundedFIFOCacheTests: XCTestCase {
    func testMaxEntriesClampsNonPositiveValuesToOne() {
        XCTAssertEqual(BoundedFIFOCache<String, Int>().maxEntries, 8)
        XCTAssertEqual(BoundedFIFOCache<String, Int>(maxEntries: 0).maxEntries, 1)
        XCTAssertEqual(BoundedFIFOCache<String, Int>(maxEntries: -10).maxEntries, 1)
        XCTAssertEqual(BoundedFIFOCache<String, Int>(maxEntries: 3).maxEntries, 3)
    }

    func testFIFOEvictionOrderAndHitMissCounters() {
        let cache = BoundedFIFOCache<String, Int>(maxEntries: 2)
        var computeCalls = 0

        let first = cache.value(for: "a") {
            computeCalls += 1
            return 1
        }
        let firstHit = cache.value(for: "a") {
            computeCalls += 1
            return 99
        }
        let second = cache.value(for: "b") {
            computeCalls += 1
            return 2
        }
        XCTAssertEqual(first, 1)
        XCTAssertEqual(firstHit, 1)
        XCTAssertEqual(second, 2)
        XCTAssertEqual(cache.count, 2)
        XCTAssertEqual(cache.hitCount, 1)
        XCTAssertEqual(cache.missCount, 2)

        // Inserting "c" must evict "a" (FIFO) even though "a" was accessed after insertion.
        let third = cache.value(for: "c") {
            computeCalls += 1
            return 3
        }
        XCTAssertEqual(third, 3)
        XCTAssertEqual(cache.count, 2)
        XCTAssertEqual(cache.missCount, 3)

        let secondHit = cache.value(for: "b") {
            computeCalls += 1
            return 200
        }
        XCTAssertEqual(secondHit, 2)
        XCTAssertEqual(cache.hitCount, 2)

        let recomputedFirst = cache.value(for: "a") {
            computeCalls += 1
            return 10
        }
        XCTAssertEqual(recomputedFirst, 10)
        XCTAssertEqual(computeCalls, 4)
        XCTAssertEqual(cache.missCount, 4)
    }

    func testBypassSkipsKeyConstructionAndStorageInsertion() {
        let cache = BoundedFIFOCache<String, Int>(maxEntries: 4)
        var keyCalls = 0
        var computeCalls = 0

        let bypassed = cache.value(
            bypassingCache: true,
            key: {
                keyCalls += 1
                return "should-not-build"
            },
            compute: {
                computeCalls += 1
                return 42
            }
        )

        XCTAssertEqual(bypassed, 42)
        XCTAssertEqual(keyCalls, 0)
        XCTAssertEqual(computeCalls, 1)
        XCTAssertEqual(cache.count, 0)
        XCTAssertEqual(cache.hitCount, 0)
        XCTAssertEqual(cache.missCount, 1)
    }

    func testInvalidateClearsEntriesWithoutResettingCounters() {
        let cache = BoundedFIFOCache<String, Int>(maxEntries: 4)
        _ = cache.value(for: "alpha") { 1 }
        _ = cache.value(for: "alpha") { 2 }
        XCTAssertEqual(cache.count, 1)
        XCTAssertEqual(cache.hitCount, 1)
        XCTAssertEqual(cache.missCount, 1)

        cache.invalidate()
        XCTAssertEqual(cache.count, 0)
        XCTAssertEqual(cache.hitCount, 1)
        XCTAssertEqual(cache.missCount, 1)

        let recomputed = cache.value(for: "alpha") { 3 }
        XCTAssertEqual(recomputed, 3)
        XCTAssertEqual(cache.count, 1)
        XCTAssertEqual(cache.hitCount, 1)
        XCTAssertEqual(cache.missCount, 2)
    }

    func testHasNonFiniteSubscriptionAmount() {
        let finite: [String: [AgentSubscription]] = [
            "claude": [
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly),
                AgentSubscription(amount: -15, currency: .usd, cycle: .monthly),
                AgentSubscription(amount: 0, currency: .cny, cycle: .daily)
            ]
        ]
        XCTAssertFalse(hasNonFiniteSubscriptionAmount([:]))
        XCTAssertFalse(hasNonFiniteSubscriptionAmount(finite))

        let withNaN: [String: [AgentSubscription]] = [
            "claude": [AgentSubscription(amount: .nan, currency: .usd, cycle: .monthly)]
        ]
        let withInfinity: [String: [AgentSubscription]] = [
            "codex": [AgentSubscription(amount: .infinity, currency: .usd, cycle: .monthly)]
        ]
        let withNegInfinity: [String: [AgentSubscription]] = [
            "codex": [AgentSubscription(amount: -.infinity, currency: .usd, cycle: .monthly)]
        ]
        XCTAssertTrue(hasNonFiniteSubscriptionAmount(withNaN))
        XCTAssertTrue(hasNonFiniteSubscriptionAmount(withInfinity))
        XCTAssertTrue(hasNonFiniteSubscriptionAmount(withNegInfinity))
    }
}
