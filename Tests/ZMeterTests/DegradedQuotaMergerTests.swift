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

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "DegradedQuotaMergerTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeCachedSnapshot(quotas: [ProviderQuota], updatedAt: Date) -> CachedSnapshot {
        CachedSnapshot(
            generatedAt: updatedAt,
            quotaUpdatedAt: updatedAt,
            isQuotaStale: false,
            activeDays: 1,
            today: Bucket(tokens: 1000, messages: 2),
            week: Bucket(tokens: 1000, messages: 2),
            month: Bucket(tokens: 1000, messages: 2),
            all: Bucket(tokens: 1000, messages: 2),
            agents: [],
            liveAgents: [],
            quotas: quotas,
            statusBarProviderKeys: quotas.map(\.canonicalKey)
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

    private func makeTestLoader(
        cache: SnapshotCache,
        defaults: UserDefaults,
        commandRunner: @escaping ([String], [String: String], TimeInterval, String) throws -> Data
    ) -> LiveDataLoader {
        let service = TokscaleService(
            userDefaults: defaults,
            now: { self.laterTime },
            tokscaleCandidatePaths: ["/mock/tokscale"],
            ompCandidatePaths: ["/mock/omp"],
            agyCandidatePaths: [],
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/mock/tokscale" || $0 == "/mock/omp" },
            commandRunner: commandRunner
        )
        return LiveDataLoader(
            service: service,
            cache: cache,
            defaults: defaults,
            readers: LiveDataLoader.Readers(
                autoclaw: { AutoClawSummary() },
                omp: { OmpSummary() },
                t3: { T3Summary() },
                openchamber: { OpenChamberSummary() },
                deveco: { DevecoSummary() },
                antigravity: { AntigravitySummary() }
            )
        )
    }

    func testLiveDataLoaderLoadQuotaOnlyRetainsCachedQuotasOnEmptyDegradedPayload() throws {
        let dir = try makeTempDir()
        let cache = SnapshotCache(cacheURL: dir.appending(component: "snapshot.json"))
        let cachedZai = makeQuota(provider: "Z.ai", canonicalKey: "z.ai", remaining: 72)
        try cache.write(makeCachedSnapshot(quotas: [cachedZai], updatedAt: initialTime))

        let suiteName = "com.zmeter.tests.degraded.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let loader = makeTestLoader(cache: cache, defaults: defaults) { argv, _, _, _ in
            if argv.first == "/mock/omp" {
                throw TokscaleError.executionFailed(exitCode: 1, message: "omp failed")
            }
            return Data("[]".utf8)
        }

        // Deliberate alignment: loadQuotaOnly retains cached quotas on an empty
        // degraded payload instead of overwriting them with [].
        let updated = try loader.loadQuotaOnly(now: laterTime)
        XCTAssertEqual(updated.quotas, [cachedZai])
        XCTAssertEqual(updated.quotaUpdatedAt, initialTime)
        XCTAssertTrue(updated.isQuotaStale)
    }

    func testLiveDataLoaderLoadUsageAndQuotaMergesPartialDegradedFetch() throws {
        let dir = try makeTempDir()
        let cache = SnapshotCache(cacheURL: dir.appending(component: "snapshot.json"))
        let cachedZai = makeQuota(provider: "Z.ai", canonicalKey: "z.ai", remaining: 68)
        try cache.write(makeCachedSnapshot(quotas: [cachedZai], updatedAt: initialTime))

        let suiteName = "com.zmeter.tests.usage.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let ompJSON = """
        {
          "reports": [
            {
              "provider": "anthropic",
              "plan": "Max",
              "limits": [
                {
                  "id": "5h",
                  "label": "5h",
                  "window": { "id": "5h", "label": "5h", "durationMs": 18000000 },
                  "amount": { "remainingFraction": 0.85 }
                }
              ]
            }
          ]
        }
        """

        let loader = makeTestLoader(cache: cache, defaults: defaults) { argv, _, _, _ in
            if argv.first == "/mock/omp" {
                return Data(ompJSON.utf8)
            }
            if argv.contains("usage") {
                throw TokscaleError.executionFailed(exitCode: 1, message: "quota failed")
            }
            if argv.contains("hourly") {
                return Data(#"{"entries":[]}"#.utf8)
            }
            return Data(#"{"summary":{"totalTokens":0},"contributions":[]}"#.utf8)
        }

        let snapshot = try loader.loadUsageAndQuota(now: laterTime)
        XCTAssertEqual(Set(snapshot.quotas.map(\.canonicalKey)), ["claude", "z.ai"])
        XCTAssertEqual(snapshot.quotaUpdatedAt, initialTime)
        XCTAssertTrue(snapshot.isQuotaStale)
    }
}
