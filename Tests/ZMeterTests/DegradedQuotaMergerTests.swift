import Foundation
import XCTest
@testable import ZMeterCore

final class DegradedQuotaMergerTests: XCTestCase {
    private let initialTime = Date(timeIntervalSince1970: 1_760_000_000)
    private let laterTime = Date(timeIntervalSince1970: 1_760_000_600)

    private func makeQuota(provider: String, canonicalKey: String, remaining: Double) -> ProviderQuota {
        ProviderQuota(
            provider: provider,
            canonicalKey: canonicalKey,
            plan: "Pro",
            sessionRemainingPercent: remaining,
            sessionResetsAt: nil,
            weeklyRemainingPercent: remaining,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: remaining, remainingLabel: nil, resetsAt: nil)
            ]
        )
    }

    func testHealthyPayloadReplacesCachedQuotasAndUpdatesTimestamp() {
        let cached = [makeQuota(provider: "Z.ai", canonicalKey: "z.ai", remaining: 75)]
        let live = [makeQuota(provider: "Claude", canonicalKey: "claude", remaining: 88)]
        let payload = QuotaFetchResult(
            quotas: live,
            unavailableProviders: [],
            sourceHealth: [.healthy(source: .tokscale, at: laterTime)]
        )

        let merged = DegradedQuotaMerger.merge(
            payload: payload,
            cachedQuotas: cached,
            cachedUpdatedAt: initialTime,
            now: laterTime
        )

        XCTAssertEqual(merged.quotas, live)
        XCTAssertEqual(merged.quotaUpdatedAt, laterTime)
        XCTAssertFalse(merged.isStale)
    }

    func testPartialDegradedPayloadMergesLiveAndNonOverlappingCachedQuotas() {
        let cachedZai = makeQuota(provider: "Z.ai", canonicalKey: "z.ai", remaining: 70)
        let cachedClaude = makeQuota(provider: "Claude", canonicalKey: "claude", remaining: 50)
        let liveClaude = makeQuota(provider: "Claude", canonicalKey: "claude", remaining: 92)
        let failed = SourceHealth.failed(
            source: .tokscale,
            error: TokscaleError.executionFailed(exitCode: 1, message: "timeout"),
            at: laterTime
        )
        let payload = QuotaFetchResult(
            quotas: [liveClaude],
            unavailableProviders: [],
            sourceHealth: [failed, .healthy(source: .omp, at: laterTime)]
        )

        let merged = DegradedQuotaMerger.merge(
            payload: payload,
            cachedQuotas: [cachedZai, cachedClaude],
            cachedUpdatedAt: initialTime,
            now: laterTime
        )

        XCTAssertEqual(merged.quotas, [liveClaude, cachedZai])
        XCTAssertEqual(merged.quotaUpdatedAt, initialTime)
        XCTAssertTrue(merged.isStale)
    }

    func testEmptyDegradedPayloadRetainsCachedQuotas() {
        let cached = [makeQuota(provider: "Z.ai", canonicalKey: "z.ai", remaining: 64)]
        let failed = SourceHealth.failed(
            source: .omp,
            error: TokscaleError.executionFailed(exitCode: 1, message: "auth expired"),
            at: laterTime
        )
        let payload = QuotaFetchResult(
            quotas: [],
            unavailableProviders: [],
            sourceHealth: [.healthy(source: .tokscale, at: laterTime), failed]
        )

        let withCache = DegradedQuotaMerger.merge(
            payload: payload,
            cachedQuotas: cached,
            cachedUpdatedAt: initialTime,
            now: laterTime
        )
        XCTAssertEqual(withCache.quotas, cached)
        XCTAssertEqual(withCache.quotaUpdatedAt, initialTime)
        XCTAssertTrue(withCache.isStale)

        let withoutCache = DegradedQuotaMerger.merge(
            payload: payload,
            cachedQuotas: [],
            cachedUpdatedAt: nil,
            now: laterTime
        )
        XCTAssertTrue(withoutCache.quotas.isEmpty)
        XCTAssertNil(withoutCache.quotaUpdatedAt)
        XCTAssertTrue(withoutCache.isStale)
    }
}
