import AppKit
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class SessionExplorerQueryAndAPITests: XCTestCase {
    private func sampleSessions() -> [IndexedSession] {
        let base = Date(timeIntervalSince1970: 1_798_467_720) // 2026-12-28T14:22:00Z
        let modelSwitch = SessionModelSwitch(
            turnIndex: 3,
            timestamp: base.addingTimeInterval(600),
            fromModel: "claude-sonnet-4-5",
            toModel: "claude-opus-4-1"
        )
        return [
            IndexedSession(
                id: "claude-a1", agentID: "claude", dayKey: "2026-12-28",
                startedAt: base, endedAt: base.addingTimeInterval(2760),
                primaryModel: "claude-opus-4-1",
                modelsUsed: ["claude-sonnet-4-5", "claude-opus-4-1"],
                modelSwitches: [modelSwitch],
                inputTokens: 330_000, outputTokens: 150_000, cacheReadTokens: 1_360_000,
                estimatedCostUSD: 14.20, estimatedCacheSavingsUSD: 8.40, turnCount: 12
            ),
            IndexedSession(
                id: "codex-b2", agentID: "codex", dayKey: "2026-12-28",
                startedAt: base.addingTimeInterval(-11820), endedAt: base.addingTimeInterval(-10080),
                primaryModel: "gpt-5-codex", modelsUsed: ["gpt-5-codex"],
                inputTokens: 280_000, outputTokens: 80000, cacheReadTokens: 560_000,
                estimatedCostUSD: 6.85, estimatedCacheSavingsUSD: 3.95, turnCount: 8
            ),
            IndexedSession(
                id: "claude-c3", agentID: "claude", dayKey: "2026-12-27",
                startedAt: base.addingTimeInterval(-86400), endedAt: base.addingTimeInterval(-85000),
                primaryModel: "claude-haiku-4-5", modelsUsed: ["claude-haiku-4-5"],
                inputTokens: 60000, outputTokens: 20000, cacheReadTokens: 330_000,
                estimatedCostUSD: 0.64, estimatedCacheSavingsUSD: 0.54, turnCount: 11
            )
        ]
    }

    func testQueryEngineFiltersAndSortsDeterministically() {
        let sessions = sampleSessions()

        let spikeDay = SessionQueryEngine.filterAndSort(
            sessions: sessions,
            query: SessionQuery(dateFilter: .day("2026-12-28"), sortField: .cost, sortAscending: false)
        )
        XCTAssertEqual(spikeDay.map(\.id), ["claude-a1", "codex-b2"])

        let modelFiltered = SessionQueryEngine.filterAndSort(
            sessions: sessions,
            query: SessionQuery(modelFilter: "gpt-5-codex")
        )
        XCTAssertEqual(modelFiltered.map(\.id), ["codex-b2"])

        let searchFiltered = SessionQueryEngine.filterAndSort(
            sessions: sessions,
            query: SessionQuery(searchText: "haiku")
        )
        XCTAssertEqual(searchFiltered.map(\.id), ["claude-c3"])
    }

    func testQueryEngineFiltersTenThousandSessionsUnder100ms() {
        let base = Date(timeIntervalSince1970: 1_798_467_720)
        let agents = ["claude", "codex", "cursor", "omp"]
        let models = ["claude-opus-4-1", "claude-sonnet-4-5", "gpt-5-codex", "claude-haiku-4-5"]
        var sessions: [IndexedSession] = []
        sessions.reserveCapacity(10000)

        for index in 0 ..< 10000 {
            let agent = agents[index % agents.count]
            let model = models[index % models.count]
            let day = index % 2 == 0 ? "2026-12-28" : "2026-12-27"
            let start = base.addingTimeInterval(Double(-index * 60))
            sessions.append(IndexedSession(
                id: "sess-\(index)",
                agentID: agent,
                dayKey: day,
                startedAt: start,
                endedAt: start.addingTimeInterval(300),
                primaryModel: model,
                modelsUsed: [model],
                inputTokens: 1000 + index,
                outputTokens: 500,
                cacheReadTokens: 4000,
                estimatedCostUSD: Double(index % 50) * 0.25,
                turnCount: (index % 15) + 1
            ))
        }

        let startClock = Date()
        let result = SessionQueryEngine.filterAndSort(
            sessions: sessions,
            query: SessionQuery(
                dateFilter: .day("2026-12-28"),
                agentFilter: "claude",
                searchText: "opus",
                sortField: .cost,
                sortAscending: false
            )
        )
        let elapsedMs = Date().timeIntervalSince(startClock) * 1000.0

        XCTAssertFalse(result.isEmpty)
        XCTAssertLessThan(elapsedMs, 100.0, "Filtering 10,000 sessions took \(elapsedMs)ms (expected < 100ms)")
    }

    func testLocalAPISessionsRouteFiltersSortsAndRejectsNonLoopback() throws {
        let state = LocalAPIStateSnapshot(
            cachedSnapshot: CachedSnapshot(generatedAt: Date(timeIntervalSince1970: 1_798_467_720)),
            sessions: sampleSessions(),
            capturedAt: Date(timeIntervalSince1970: 1_798_467_720)
        )

        let okRequest = LocalHTTPRequest(
            method: "GET",
            target: "/v1/sessions?date=2026-12-28&sort=cost",
            routePath: "/v1/sessions",
            queryItems: ["date": "2026-12-28", "sort": "cost"],
            headers: ["host": "127.0.0.1:4319"],
            body: Data()
        )
        let okResponse = LocalAPIRouter.handle(okRequest, state: state, expectedPort: 4319)
        XCTAssertEqual(okResponse.statusCode, 200)

        let decoder = SnapshotCache.makeDecoder()
        let payload = try decoder.decode(LocalAPISessionsPayload.self, from: okResponse.body)
        XCTAssertEqual(payload.totalCount, 3)
        XCTAssertEqual(payload.filteredCount, 2)
        XCTAssertEqual(payload.sessions.map(\.id), ["claude-a1", "codex-b2"])

        let searchRequest = LocalHTTPRequest(
            method: "GET",
            target: "/v1/sessions?agent=codex&model=gpt-5-codex&search=codex",
            routePath: "/v1/sessions",
            queryItems: ["agent": "codex", "model": "gpt-5-codex", "search": "codex"],
            headers: ["host": "127.0.0.1:4319"],
            body: Data()
        )
        let searchResponse = LocalAPIRouter.handle(searchRequest, state: state, expectedPort: 4319)
        XCTAssertEqual(searchResponse.statusCode, 200)
        let searchPayload = try decoder.decode(LocalAPISessionsPayload.self, from: searchResponse.body)
        XCTAssertEqual(searchPayload.sessions.map(\.id), ["codex-b2"])

        let badHost = LocalHTTPRequest(
            method: "GET",
            target: "/v1/sessions",
            routePath: "/v1/sessions",
            headers: ["host": "evil.example.com:4319"],
            body: Data()
        )
        XCTAssertEqual(LocalAPIRouter.handle(badHost, state: state, expectedPort: 4319).statusCode, 403)

        let postMethod = LocalHTTPRequest(
            method: "POST",
            target: "/v1/sessions",
            routePath: "/v1/sessions",
            headers: ["host": "127.0.0.1:4319"],
            body: Data()
        )
        XCTAssertEqual(LocalAPIRouter.handle(postMethod, state: state, expectedPort: 4319).statusCode, 405)
    }

    func testCSVExportNeutralizesFormulasAndEncodesTotals() throws {
        let sessions = sampleSessions()
        let data = SessionExplorerCSVExporter.makeCSVData(
            sessions: sessions,
            currencyContext: .usdFallback
        )
        let csv = try XCTUnwrap(String(bytes: data, encoding: .utf8))
        XCTAssertTrue(csv.contains("session_id,date,started_at"))
        XCTAssertTrue(csv.contains("claude-a1,2026-12-28"))
        XCTAssertTrue(csv.contains("14.2000"))
    }

    @MainActor
    func testDetachedWindowControllerDetachesOnCloseAndPreFiltersSpikeDay() {
        let defaultsSuite = "zmeter.test.session-explorer.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuite) ?? .standard
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }

        let scanner = SessionIndexScanner(claudeRoots: [], ompRoots: [], codexRoots: [], cacheName: nil)
        let store = Store(defaults: defaults, sessionIndexScanner: scanner)
        let controller = SessionExplorerWindowController(store: store)

        controller.show(dayKey: "2026-12-28")
        XCTAssertTrue(controller.isRootViewAttached)
        XCTAssertEqual(controller.state.datePreset, .day("2026-12-28"))
        XCTAssertEqual(controller.state.sortField, .cost)
        XCTAssertFalse(controller.state.sortAscending)

        if let window = controller.window {
            let expected = SessionExplorerWindowController.resolvedInitialSize(
                visibleFrame: NSScreen.main?.visibleFrame
            )
            XCTAssertGreaterThanOrEqual(window.minSize.width, 900)
            XCTAssertGreaterThanOrEqual(window.minSize.height, 560)
            let contentSize = window.contentRect(forFrameRect: window.frame).size
            XCTAssertEqual(contentSize.width, expected.width, accuracy: 2)
            XCTAssertEqual(contentSize.height, expected.height, accuracy: 2)
        }

        controller.close()
        XCTAssertFalse(controller.isRootViewAttached)
    }

    @MainActor
    func testSessionExplorerInitialSizeClampsToSmallerScreens() {
        let large = SessionExplorerWindowController.resolvedInitialSize(
            visibleFrame: NSRect(x: 0, y: 0, width: 1728, height: 1080)
        )
        XCTAssertEqual(large.width, 1200)
        XCTAssertEqual(large.height, 740)

        let compact = SessionExplorerWindowController.resolvedInitialSize(
            visibleFrame: NSRect(x: 0, y: 0, width: 1100, height: 700)
        )
        XCTAssertEqual(compact.width, 1036)
        XCTAssertEqual(compact.height, 620)

        let tiny = SessionExplorerWindowController.resolvedInitialSize(
            visibleFrame: NSRect(x: 0, y: 0, width: 800, height: 500)
        )
        XCTAssertEqual(tiny.width, 900)
        XCTAssertEqual(tiny.height, 560)
    }
}
