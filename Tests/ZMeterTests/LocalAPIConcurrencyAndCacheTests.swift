import Foundation
import XCTest
@testable import ZMeterCore

final class LocalAPIConcurrencyAndCacheTests: XCTestCase {
    private static let anchorDate = Date(timeIntervalSince1970: 1_770_000_000)
    private static let hostHeaders = ["host": "127.0.0.1:19849"]

    func testBuildQuotaAndUsagePayloadsInvokeOrderedActiveQuotasOnce() {
        let state = makeFixtureState()
        var quotaCallCount = 0
        let countedQuota = LocalAPIRouter.buildQuotaPayload(
            state: state,
            now: Self.anchorDate,
            activeQuotasProvider: { snapshot, settings, context in
                quotaCallCount += 1
                return LocalAPIRouter.orderedActiveQuotas(from: snapshot, settings: settings, context: context)
            }
        )
        XCTAssertEqual(quotaCallCount, 1)
        XCTAssertEqual(countedQuota, LocalAPIRouter.buildQuotaPayload(state: state, now: Self.anchorDate))

        var usageCallCount = 0
        let countedUsage = LocalAPIRouter.buildUsagePayload(
            state: state,
            now: Self.anchorDate,
            activeQuotasProvider: { snapshot, settings, context in
                usageCallCount += 1
                return LocalAPIRouter.orderedActiveQuotas(from: snapshot, settings: settings, context: context)
            }
        )
        XCTAssertEqual(usageCallCount, 1)
        XCTAssertEqual(countedUsage, LocalAPIRouter.buildUsagePayload(state: state, now: Self.anchorDate))
    }

    func testStateBoxRevisionIncrementsAndInvalidatesResponseCache() throws {
        let box = LocalAPIStateBox(initial: makeFixtureState(todayInput: 1000))
        let cache = LocalAPIResponseCache()
        XCTAssertEqual(box.revision, 0)

        let req = LocalHTTPRequest(
            method: "GET",
            target: "/v1/usage",
            routePath: "/v1/usage",
            headers: Self.hostHeaders
        )
        let first = LocalAPIRouter.handle(req, stateBox: box, cache: cache, expectedPort: 19849, now: Self.anchorDate)
        let second = LocalAPIRouter.handle(req, stateBox: box, cache: cache, expectedPort: 19849, now: Self.anchorDate)
        XCTAssertEqual(first.body, second.body)
        XCTAssertEqual(cache.missCount, 1)
        XCTAssertEqual(cache.hitCount, 1)
        XCTAssertEqual(cache.count, 1)

        box.update(makeFixtureState(todayInput: 2500))
        XCTAssertEqual(box.revision, 1)

        let third = LocalAPIRouter.handle(req, stateBox: box, cache: cache, expectedPort: 19849, now: Self.anchorDate)
        XCTAssertNotEqual(first.body, third.body)
        XCTAssertEqual(cache.missCount, 2)
        XCTAssertEqual(cache.count, 1)
        let decoded = try SnapshotCache.makeDecoder().decode(LocalAPIUsagePayload.self, from: third.body)
        XCTAssertEqual(decoded.today.input, 2500)
    }

    func testQuotaAndUsageCacheAccountsForAgeSecondsAndStaleness() throws {
        let box = LocalAPIStateBox(initial: makeFixtureState())
        let cache = LocalAPIResponseCache()
        let decoder = SnapshotCache.makeDecoder()
        let req = LocalHTTPRequest(
            method: "GET",
            target: "/v1/quota",
            routePath: "/v1/quota",
            headers: Self.hostHeaders
        )

        let atBoundary = Self.anchorDate.addingTimeInterval(ZMeterAppInfo.defaultQueryMaxAge)
        let freshResp = LocalAPIRouter.handle(req, stateBox: box, cache: cache, expectedPort: 19849, now: atBoundary)
        let freshPayload = try decoder.decode(LocalAPIQuotaPayload.self, from: freshResp.body)
        XCTAssertEqual(freshPayload.ageSeconds, 300)
        XCTAssertFalse(freshPayload.stale)

        let pastBoundarySameSecond = Self.anchorDate.addingTimeInterval(ZMeterAppInfo.defaultQueryMaxAge + 0.5)
        let staleResp = LocalAPIRouter.handle(
            req,
            stateBox: box,
            cache: cache,
            expectedPort: 19849,
            now: pastBoundarySameSecond
        )
        let stalePayload = try decoder.decode(LocalAPIQuotaPayload.self, from: staleResp.body)
        XCTAssertEqual(stalePayload.ageSeconds, 300)
        XCTAssertTrue(stalePayload.stale)

        let nextSecond = Self.anchorDate.addingTimeInterval(ZMeterAppInfo.defaultQueryMaxAge + 1.2)
        let nextResp = LocalAPIRouter.handle(req, stateBox: box, cache: cache, expectedPort: 19849, now: nextSecond)
        let nextPayload = try decoder.decode(LocalAPIQuotaPayload.self, from: nextResp.body)
        XCTAssertEqual(nextPayload.ageSeconds, 301)
        XCTAssertTrue(nextPayload.stale)
        XCTAssertEqual(cache.missCount, 3)
    }

    func testResponseCacheEnforcesMaxEntriesBound() {
        let cache = LocalAPIResponseCache(maxEntries: 4)
        for index in 0 ..< 10 {
            let key = LocalAPIResponseCacheKey(
                revision: 1,
                routePath: "/v1/sessions",
                normalizedQuery: "limit=\(index)"
            )
            cache.store(Data("{\"i\":\(index)}".utf8), for: key)
        }
        XCTAssertEqual(cache.count, 4)
    }

    func testSessionsEndpointOmitsTurnsByDefaultAndIncludesTurnsWhenOptedIn() throws {
        let state = makeFixtureState(sessionCount: 3, turnsPerSession: 5)
        let decoder = SnapshotCache.makeDecoder()

        let defaultReq = LocalHTTPRequest(
            method: "GET",
            target: "/v1/sessions",
            routePath: "/v1/sessions",
            headers: Self.hostHeaders
        )
        let defaultResp = LocalAPIRouter.handle(defaultReq, state: state, expectedPort: 19849, now: Self.anchorDate)
        XCTAssertEqual(defaultResp.statusCode, 200)
        let defaultPayload = try decoder.decode(LocalAPISessionsPayload.self, from: defaultResp.body)
        XCTAssertEqual(defaultPayload.returnedCount, 3)
        XCTAssertTrue(defaultPayload.sessions.allSatisfy { $0.turnCount == 5 && $0.turns.isEmpty })

        let optInReq = LocalHTTPRequest(
            method: "GET",
            target: "/v1/sessions?include_turns=true",
            routePath: "/v1/sessions",
            queryItems: ["include_turns": "true"],
            headers: Self.hostHeaders
        )
        let optInResp = LocalAPIRouter.handle(optInReq, state: state, expectedPort: 19849, now: Self.anchorDate)
        XCTAssertEqual(optInResp.statusCode, 200)
        let optInPayload = try decoder.decode(LocalAPISessionsPayload.self, from: optInResp.body)
        XCTAssertEqual(optInPayload.returnedCount, 3)
        XCTAssertTrue(optInPayload.sessions.allSatisfy { $0.turnCount == 5 && $0.turns.count == 5 })
    }

    func testMCPToolsCallProducesValidJSONRPC2EnvelopesAndReusesCache() throws {
        let box = LocalAPIStateBox(initial: makeFixtureState())
        let cache = LocalAPIResponseCache()
        let tools = ["quota_status", "usage_summary", "quota_history", "provider_health"]

        for (index, tool) in tools.enumerated() {
            let req = try makeMCPToolCallRequest(id: index % 2 == 0 ? index + 1 : tool, tool: tool)
            let first = LocalAPIRouter.handle(
                req,
                stateBox: box,
                cache: cache,
                expectedPort: 19849,
                now: Self.anchorDate
            )
            let second = LocalAPIRouter.handle(
                req,
                stateBox: box,
                cache: cache,
                expectedPort: 19849,
                now: Self.anchorDate
            )
            XCTAssertEqual(first.statusCode, 200)
            XCTAssertEqual(first.body, second.body)
            try assertValidMCPToolResponse(first.body)
        }
        XCTAssertEqual(cache.missCount, 4)
        XCTAssertEqual(cache.hitCount, 4)
    }

    func testSessionsCompactAndCachedPollingBenchmark() {
        let box = LocalAPIStateBox(initial: makeFixtureState(sessionCount: 300, turnsPerSession: 25))
        let cache = LocalAPIResponseCache()

        let compactReq = LocalHTTPRequest(
            method: "GET",
            target: "/v1/sessions?limit=300",
            routePath: "/v1/sessions",
            queryItems: ["limit": "300"],
            headers: Self.hostHeaders
        )
        let fullReq = LocalHTTPRequest(
            method: "GET",
            target: "/v1/sessions?limit=300&include_turns=true",
            routePath: "/v1/sessions",
            queryItems: ["limit": "300", "include_turns": "true"],
            headers: Self.hostHeaders
        )

        let compactResp = LocalAPIRouter.handle(compactReq, stateBox: box, expectedPort: 19849, now: Self.anchorDate)
        let fullResp = LocalAPIRouter.handle(fullReq, stateBox: box, expectedPort: 19849, now: Self.anchorDate)
        XCTAssertLessThan(compactResp.body.count, fullResp.body.count)

        let quotaReq = LocalHTTPRequest(
            method: "GET",
            target: "/v1/quota",
            routePath: "/v1/quota",
            headers: Self.hostHeaders
        )
        for _ in 0 ..< 100 {
            let response = LocalAPIRouter.handle(
                quotaReq,
                stateBox: box,
                cache: cache,
                expectedPort: 19849,
                now: Self.anchorDate
            )
            XCTAssertEqual(response.statusCode, 200)
        }
        XCTAssertEqual(cache.missCount, 1)
        XCTAssertEqual(cache.hitCount, 99)
    }
}

private extension LocalAPIConcurrencyAndCacheTests {
    func makeFixtureState(
        sessionCount: Int = 2,
        turnsPerSession: Int = 4,
        todayInput: Int = 1000
    ) -> LocalAPIStateSnapshot {
        let quota = ProviderQuota(
            provider: "Claude",
            plan: "Max",
            sessionRemainingPercent: 72,
            sessionResetsAt: Self.anchorDate.addingTimeInterval(3600),
            weeklyRemainingPercent: 60,
            weeklyResetsAt: Self.anchorDate.addingTimeInterval(86400 * 3),
            metrics: []
        )
        let cached = CachedSnapshot(
            generatedAt: Self.anchorDate,
            quotaUpdatedAt: Self.anchorDate,
            isQuotaStale: false,
            activeDays: 5,
            today: Bucket(input: todayInput, output: 500, cacheRead: 200, estimatedCostUSD: 0.25),
            quotas: [quota],
            statusBarProviderKeys: [quota.accountKey]
        )
        let sample = QuotaHistorySample(
            capturedAt: Self.anchorDate,
            remainingPercent: 72,
            resetsAt: Self.anchorDate.addingTimeInterval(3600),
            windowDuration: QuotaWindowDuration.session
        )
        let cycle = QuotaHistoryCycle(
            startedAt: Self.anchorDate.addingTimeInterval(-1800),
            resetsAt: Self.anchorDate.addingTimeInterval(3600),
            windowDuration: QuotaWindowDuration.session,
            samples: [sample],
            lastCapturedAt: Self.anchorDate
        )
        let key = QuotaHistorySnapshot.seriesKey(providerKey: "claude", window: .session)
        let history = QuotaHistorySnapshot(
            updatedAt: Self.anchorDate,
            series: [key: QuotaWindowSeries(activeCycle: cycle)]
        )
        return LocalAPIStateSnapshot(
            cachedSnapshot: cached,
            quotaSettings: .default,
            quotaDefaultContext: .empty,
            quotaHealth: QuotaHealthState(sources: [SourceHealth.healthy(source: .tokscale, at: Self.anchorDate)]),
            providerStatuses: [:],
            quotaHistory: history,
            sessions: makeSessions(count: sessionCount, turnsPerSession: turnsPerSession),
            capturedAt: Self.anchorDate
        )
    }

    func makeSessions(count: Int, turnsPerSession: Int) -> [IndexedSession] {
        var result: [IndexedSession] = []
        result.reserveCapacity(count)
        for index in 0 ..< count {
            let start = Self.anchorDate.addingTimeInterval(Double(-index * 120))
            let turns = (1 ... turnsPerSession).map { turnIndex in
                SessionTurnRecord(
                    turnIndex: turnIndex,
                    timestamp: start.addingTimeInterval(Double(turnIndex * 10)),
                    model: "claude-sonnet-4-5",
                    inputTokens: 100 * turnIndex,
                    outputTokens: 50 * turnIndex,
                    cacheReadTokens: 25
                )
            }
            result.append(IndexedSession(
                id: "session-\(index)",
                agentID: index % 2 == 0 ? "claude" : "codex",
                dayKey: "2026-12-28",
                startedAt: start,
                endedAt: start.addingTimeInterval(Double(turnsPerSession * 10)),
                primaryModel: "claude-sonnet-4-5",
                modelsUsed: ["claude-sonnet-4-5"],
                inputTokens: 500,
                outputTokens: 250,
                cacheReadTokens: 100,
                estimatedCostUSD: Double(index + 1) * 0.1,
                turnCount: turnsPerSession,
                turns: turns
            ))
        }
        return result
    }

    func makeMCPToolCallRequest(id: Any, tool: String) throws -> LocalHTTPRequest {
        let body = try JSONSerialization.data(
            withJSONObject: [
                "jsonrpc": "2.0",
                "id": id,
                "method": "tools/call",
                "params": ["name": tool]
            ],
            options: [.sortedKeys]
        )
        return LocalHTTPRequest(
            method: "POST",
            target: "/mcp",
            routePath: "/mcp",
            headers: Self.hostHeaders,
            body: body
        )
    }

    func assertValidMCPToolResponse(_ body: Data) throws {
        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(envelope["jsonrpc"] as? String, "2.0")
        let result = try XCTUnwrap(envelope["result"] as? [String: Any])
        XCTAssertEqual(result["isError"] as? Bool, false)
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        XCTAssertEqual(content.first?["type"] as? String, "text")
        let text = try XCTUnwrap(content.first?["text"] as? String)
        XCTAssertFalse(text.isEmpty)
    }
}
