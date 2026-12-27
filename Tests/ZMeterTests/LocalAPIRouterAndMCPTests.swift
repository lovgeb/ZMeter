import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class LocalAPIRouterAndMCPTests: XCTestCase {
    private static let anchorDate = Date(timeIntervalSince1970: 1_770_000_000)

    private func makeFixtureHistory() -> QuotaHistorySnapshot {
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
        return QuotaHistorySnapshot(updatedAt: Self.anchorDate, series: [key: QuotaWindowSeries(activeCycle: cycle)])
    }

    private func makeFixtureState() -> LocalAPIStateSnapshot {
        let quota = ProviderQuota(
            provider: "Claude",
            plan: "Max",
            sessionRemainingPercent: 72,
            sessionResetsAt: Self.anchorDate.addingTimeInterval(3600),
            weeklyRemainingPercent: 60,
            weeklyResetsAt: Self.anchorDate.addingTimeInterval(86400 * 3),
            metrics: [
                QuotaMetricItem(
                    label: "Session",
                    remainingPercent: 72,
                    remainingLabel: nil,
                    resetsAt: Self.anchorDate.addingTimeInterval(3600)
                )
            ]
        )
        let cached = CachedSnapshot(
            generatedAt: Self.anchorDate,
            quotaUpdatedAt: Self.anchorDate,
            isQuotaStale: false,
            activeDays: 5,
            today: Bucket(
                input: 1000,
                output: 500,
                cacheRead: 200,
                cacheWrite: 0,
                reasoning: 0,
                estimatedCostUSD: 0.25
            ),
            quotas: [quota],
            statusBarProviderKeys: [quota.accountKey]
        )
        let health = QuotaHealthState(
            sources: [SourceHealth.healthy(source: .tokscale, at: Self.anchorDate)],
            isStale: false
        )
        let statusURL = URL(string: "https://status.anthropic.com")
        let statuses: [String: ProviderServiceStatus] = statusURL.map { url in
            [
                "claude": ProviderServiceStatus(
                    providerKey: "claude",
                    severity: .operational,
                    summary: "All systems operational",
                    checkedAt: Self.anchorDate,
                    statusPageURL: url
                )
            ]
        } ?? [:]

        return LocalAPIStateSnapshot(
            cachedSnapshot: cached,
            quotaSettings: .default,
            quotaDefaultContext: .empty,
            quotaHealth: health,
            providerStatuses: statuses,
            quotaHistory: makeFixtureHistory(),
            capturedAt: Self.anchorDate
        )
    }

    func testRESTEndpointsReturnValidISO8601JSON() throws {
        let state = makeFixtureState()
        let decoder = SnapshotCache.makeDecoder()
        let hostHeaders = ["host": "127.0.0.1:19849"]

        let healthResp = LocalAPIRouter.handle(
            LocalHTTPRequest(method: "GET", target: "/v1/health", routePath: "/v1/health", headers: hostHeaders),
            state: state,
            expectedPort: 19849,
            now: Self.anchorDate
        )
        XCTAssertEqual(healthResp.statusCode, 200)
        let health = try decoder.decode(LocalAPIHealthPayload.self, from: healthResp.body)
        XCTAssertEqual(health.status, "ok")
        XCTAssertEqual(health.sources.count, 1)
        XCTAssertEqual(health.providerStatuses.count, 1)

        let quotaResp = LocalAPIRouter.handle(
            LocalHTTPRequest(method: "GET", target: "/v1/quota", routePath: "/v1/quota", headers: hostHeaders),
            state: state,
            expectedPort: 19849,
            now: Self.anchorDate
        )
        XCTAssertEqual(quotaResp.statusCode, 200)
        let quotaPayload = try decoder.decode(LocalAPIQuotaPayload.self, from: quotaResp.body)
        XCTAssertEqual(quotaPayload.quotas.count, 1)
        XCTAssertEqual(quotaPayload.quotas.first?.provider, "Claude")

        let usageResp = LocalAPIRouter.handle(
            LocalHTTPRequest(method: "GET", target: "/v1/usage", routePath: "/v1/usage", headers: hostHeaders),
            state: state,
            expectedPort: 19849,
            now: Self.anchorDate
        )
        XCTAssertEqual(usageResp.statusCode, 200)
        let usagePayload = try decoder.decode(LocalAPIUsagePayload.self, from: usageResp.body)
        XCTAssertEqual(usagePayload.today.input, 1000)
        XCTAssertEqual(usagePayload.activeDays, 5)

        let historyResp = LocalAPIRouter.handle(
            LocalHTTPRequest(method: "GET", target: "/v1/history", routePath: "/v1/history", headers: hostHeaders),
            state: state,
            expectedPort: 19849,
            now: Self.anchorDate
        )
        XCTAssertEqual(historyResp.statusCode, 200)
        let historyPayload = try decoder.decode(QuotaHistorySnapshot.self, from: historyResp.body)
        XCTAssertEqual(historyPayload.series.count, 1)
    }

    func testRouterRejectsBadHostAndOrigin() {
        let state = makeFixtureState()
        let missingHost = LocalAPIRouter.handle(
            LocalHTTPRequest(method: "GET", target: "/v1/health", routePath: "/v1/health"),
            state: state,
            expectedPort: 19849
        )
        XCTAssertEqual(missingHost.statusCode, 400)

        let badHost = LocalAPIRouter.handle(
            LocalHTTPRequest(
                method: "GET",
                target: "/v1/health",
                routePath: "/v1/health",
                headers: ["host": "attacker.example:19849"]
            ),
            state: state,
            expectedPort: 19849
        )
        XCTAssertEqual(badHost.statusCode, 403)

        let badOrigin = LocalAPIRouter.handle(
            LocalHTTPRequest(
                method: "GET",
                target: "/v1/health",
                routePath: "/v1/health",
                headers: ["host": "127.0.0.1:19849", "origin": "https://attacker.example"]
            ),
            state: state,
            expectedPort: 19849
        )
        XCTAssertEqual(badOrigin.statusCode, 403)
    }

    func testRouterRejectsWriteMethodsAndUnknownPaths() {
        let state = makeFixtureState()
        let postQuota = LocalAPIRouter.handle(
            LocalHTTPRequest(
                method: "POST",
                target: "/v1/quota",
                routePath: "/v1/quota",
                headers: ["host": "127.0.0.1:19849"]
            ),
            state: state,
            expectedPort: 19849
        )
        XCTAssertEqual(postQuota.statusCode, 405)
        XCTAssertEqual(postQuota.headers["Allow"], "GET")

        let notFound = LocalAPIRouter.handle(
            LocalHTTPRequest(
                method: "GET",
                target: "/v1/unknown",
                routePath: "/v1/unknown",
                headers: ["host": "127.0.0.1:19849"]
            ),
            state: state,
            expectedPort: 19849
        )
        XCTAssertEqual(notFound.statusCode, 404)
    }

    func testMCPInitializeToolsListAndAllFourToolsCall() throws {
        let state = makeFixtureState()
        let initReq = try makeMCPRequest(id: 1, method: "initialize", params: ["protocolVersion": "2025-03-26"])
        let initResp = LocalAPIRouter.handle(initReq, state: state, expectedPort: 19849, now: Self.anchorDate)
        XCTAssertEqual(initResp.statusCode, 200)
        let initJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: initResp.body) as? [String: Any])
        let initResult = try XCTUnwrap(initJSON["result"] as? [String: Any])
        XCTAssertEqual(initResult["protocolVersion"] as? String, "2025-03-26")

        let listReq = try makeMCPRequest(id: 2, method: "tools/list", params: [:])
        let listResp = LocalAPIRouter.handle(listReq, state: state, expectedPort: 19849, now: Self.anchorDate)
        let listJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: listResp.body) as? [String: Any])
        let listResult = try XCTUnwrap(listJSON["result"] as? [String: Any])
        let tools = try XCTUnwrap(listResult["tools"] as? [[String: Any]])
        let toolNames = Set(tools.compactMap { $0["name"] as? String })
        XCTAssertEqual(toolNames, ["quota_status", "usage_summary", "quota_history", "provider_health"])

        for toolName in ["quota_status", "usage_summary", "quota_history", "provider_health"] {
            let callReq = try makeMCPRequest(id: toolName, method: "tools/call", params: ["name": toolName])
            let callResp = LocalAPIRouter.handle(callReq, state: state, expectedPort: 19849, now: Self.anchorDate)
            XCTAssertEqual(callResp.statusCode, 200)
            let callJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: callResp.body) as? [String: Any])
            let result = try XCTUnwrap(callJSON["result"] as? [String: Any])
            XCTAssertEqual(result["isError"] as? Bool, false)
            let content = try XCTUnwrap(result["content"] as? [[String: Any]])
            let text = try XCTUnwrap(content.first?["text"] as? String)
            XCTAssertFalse(text.isEmpty)
        }
    }

    func testMCPErrorAndNotificationHandling() throws {
        let state = makeFixtureState()

        let notifBody = Data("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}".utf8)
        let notifResp = LocalAPIMCPHandler.handle(body: notifBody, state: state, now: Self.anchorDate)
        XCTAssertEqual(notifResp.statusCode, 202)
        XCTAssertTrue(notifResp.body.isEmpty)

        let badJSON = LocalAPIMCPHandler.handle(body: Data("{".utf8), state: state, now: Self.anchorDate)
        let badJSONObj = try XCTUnwrap(JSONSerialization.jsonObject(with: badJSON.body) as? [String: Any])
        let parseErr = try XCTUnwrap(badJSONObj["error"] as? [String: Any])
        XCTAssertEqual(parseErr["code"] as? Int, -32700)

        let unknownToolReq = try makeMCPRequest(id: 9, method: "tools/call", params: ["name": "delete_all"])
        let unknownToolResp = LocalAPIRouter.handle(unknownToolReq, state: state, expectedPort: 19849)
        let unknownObj = try XCTUnwrap(JSONSerialization.jsonObject(with: unknownToolResp.body) as? [String: Any])
        let toolErr = try XCTUnwrap(unknownObj["error"] as? [String: Any])
        XCTAssertEqual(toolErr["code"] as? Int, -32602)
    }

    @MainActor
    func testStoreDefaultsToLocalAPIDisabled() {
        let suiteName = "com.zmeter.tests.localapi.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = Store(defaults: defaults)
        XCTAssertFalse(store.quotaSettings.localAPIEnabled)
        XCTAssertEqual(store.quotaSettings.localAPIPort, 19849)
        XCTAssertEqual(store.localAPIServerStatus, .stopped)
        XCTAssertNil(store.localAPIServer)
    }

    private func makeMCPRequest(id: Any, method: String, params: [String: Any]) throws -> LocalHTTPRequest {
        let envelope: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": method,
            "params": params
        ]
        let body = try JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])
        return LocalHTTPRequest(
            method: "POST",
            target: "/mcp",
            routePath: "/mcp",
            headers: [
                "host": "127.0.0.1:19849",
                "content-type": "application/json",
                "content-length": "\(body.count)"
            ],
            body: body
        )
    }
}
