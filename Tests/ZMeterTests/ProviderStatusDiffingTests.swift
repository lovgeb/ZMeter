import Combine
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private actor DiffingTestStatusTransport: ProviderStatusTransport {
    private var queued: [String: [ProviderStatusHTTPResponse]]

    init(queued: [String: [ProviderStatusHTTPResponse]]) {
        self.queued = queued
    }

    func fetch(_ request: URLRequest) async throws -> ProviderStatusHTTPResponse {
        let key = request.url?.absoluteString ?? ""
        guard var list = queued[key], !list.isEmpty else {
            throw URLError(.notConnectedToInternet)
        }
        let next = list.removeFirst()
        queued[key] = list
        return next
    }
}

private final class DiffingTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ initial: Date) {
        current = initial
    }

    func now() -> Date {
        lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

final class ProviderStatusDiffingTests: XCTestCase {
    private let anchorDate = Date(timeIntervalSince1970: 1_767_268_800) // 2026-01-01T12:00:00Z
    private var suiteName = ""
    private var testDefaults: UserDefaults?

    override func setUp() {
        super.setUp()
        suiteName = "com.zmeter.tests.provider-status-diffing.\(UUID().uuidString)"
        testDefaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        if let defaults = testDefaults {
            defaults.removePersistentDomain(forName: suiteName)
        }
        testDefaults = nil
        suiteName = ""
        super.tearDown()
    }

    private func makeStatus(
        providerKey: String = "claude",
        severity: ProviderServiceSeverity = .degraded,
        incidentID: String? = "inc-1",
        summary: String = "Elevated latency",
        checkedAt: Date? = nil,
        urlString: String = "https://status.claude.com"
    ) throws -> ProviderServiceStatus {
        let url = try XCTUnwrap(URL(string: urlString))
        return ProviderServiceStatus(
            providerKey: providerKey,
            severity: severity,
            incidentID: incidentID,
            summary: summary,
            checkedAt: checkedAt ?? anchorDate,
            statusPageURL: url
        )
    }

    private func makeQuota(provider: String = "Claude") -> ProviderQuota {
        ProviderQuota(
            provider: provider,
            plan: "Pro",
            sessionRemainingPercent: 80,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 60,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 80, remainingLabel: nil, resetsAt: nil)
            ]
        )
    }

    func testSemanticEqualityIgnoresCheckedAtAndPreservesSynthesizedEquatable() throws {
        let base = try makeStatus()
        let laterCheck = try makeStatus(checkedAt: anchorDate.addingTimeInterval(300))

        XCTAssertTrue(base.isSemanticallyEqual(to: laterCheck))
        XCTAssertNotEqual(base, laterCheck)

        XCTAssertFalse(try base.isSemanticallyEqual(to: makeStatus(severity: .majorOutage)))
        XCTAssertFalse(try base.isSemanticallyEqual(to: makeStatus(incidentID: "inc-2")))
        XCTAssertFalse(try base.isSemanticallyEqual(to: makeStatus(summary: "API errors")))
        XCTAssertFalse(try base.isSemanticallyEqual(
            to: makeStatus(urlString: "https://status.claude.com/incidents/1")
        ))
        XCTAssertFalse(try base.isSemanticallyEqual(to: makeStatus(providerKey: "codex")))
    }

    func testServiceHTTP304PreservesCachedCheckedAtWithAdvancingClock() async throws {
        let endpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "claude"))
        let operationalBody = Data(#"{"status":{"indicator":"none","description":"All Systems Operational"}}"#.utf8)
        let transport = DiffingTestStatusTransport(queued: [
            endpoint.feedURL.absoluteString: [
                ProviderStatusHTTPResponse(statusCode: 200, etag: "\"v1\"", body: operationalBody),
                ProviderStatusHTTPResponse(statusCode: 304, etag: "\"v1\"", body: Data()),
                ProviderStatusHTTPResponse(statusCode: 304, etag: "\"v1\"", body: Data())
            ]
        ])
        let clock = DiffingTestClock(anchorDate)
        let service = ProviderStatusService(transport: transport, requestTimeout: 10) { clock.now() }

        let first = await service.pollStatuses(for: ["claude"])
        clock.advance(by: 300)
        let second = await service.pollStatuses(for: ["claude"])
        clock.advance(by: 300)
        let third = await service.pollStatuses(for: ["claude"])

        XCTAssertEqual(first["claude"]?.checkedAt, anchorDate)
        XCTAssertEqual(second["claude"], first["claude"])
        XCTAssertEqual(third["claude"], first["claude"])
    }

    @MainActor
    func testUnchangedHTTP304And200PollsEmitZeroObjectWillChangeAndZeroOnUpdate() async throws {
        let endpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "claude"))
        let operationalBody = Data(#"{"status":{"indicator":"none","description":"All Systems Operational"}}"#.utf8)
        let degradedBody = Data(#"{"status":{"indicator":"minor","description":"Elevated error rates"}}"#.utf8)
        let transport = DiffingTestStatusTransport(queued: [
            endpoint.feedURL.absoluteString: [
                ProviderStatusHTTPResponse(statusCode: 200, etag: "\"v1\"", body: operationalBody),
                ProviderStatusHTTPResponse(statusCode: 304, etag: "\"v1\"", body: Data()),
                ProviderStatusHTTPResponse(statusCode: 200, etag: "\"v2\"", body: operationalBody),
                ProviderStatusHTTPResponse(statusCode: 200, etag: "\"v3\"", body: degradedBody)
            ]
        ])

        let clock = DiffingTestClock(anchorDate)
        let statusService = ProviderStatusService(transport: transport, requestTimeout: 10) { clock.now() }
        let isolatedService = TokscaleService(
            tokscaleCandidatePaths: [], ompCandidatePaths: [], agyCandidatePaths: [],
            environmentProvider: { [:] }, shellWhichProvider: { _ in nil }
        )
        let store = try Store(
            service: isolatedService, providerStatusService: statusService,
            defaults: XCTUnwrap(testDefaults), now: { clock.now() }
        )
        store.quotas = [makeQuota()]
        let drained = expectation(description: "drain init API key refresh")
        isolatedService.loadAPIKeyState { _ in DispatchQueue.main.async { drained.fulfill() } }
        await fulfillment(of: [drained], timeout: 2.0)

        var statusChangeCount = 0
        let cancellable = store.quotaStore.$providerStatuses.dropFirst().sink { _ in statusChangeCount += 1 }
        defer { cancellable.cancel() }
        var onUpdateCount = 0
        store.onUpdate = { onUpdateCount += 1 }

        store.maybeFetchProviderStatuses(force: true)
        await store.providerStatusTask?.value
        XCTAssertEqual(statusChangeCount, 1)
        XCTAssertEqual(onUpdateCount, 2)

        for (index, offset) in [300.0, 600.0].enumerated() {
            clock.advance(by: 300)
            store.maybeFetchProviderStatuses(force: true)
            await store.providerStatusTask?.value
            XCTAssertEqual(statusChangeCount, 1)
            XCTAssertEqual(store.providerStatuses["claude"]?.checkedAt, anchorDate)
            XCTAssertEqual(onUpdateCount, 2 + (index + 1) * 2)
            XCTAssertEqual(store.lastProviderStatusFetch, anchorDate.addingTimeInterval(offset))
        }

        clock.advance(by: 300)
        store.maybeFetchProviderStatuses(force: true)
        await store.providerStatusTask?.value
        XCTAssertEqual(statusChangeCount, 2)
        XCTAssertEqual(onUpdateCount, 8)
        XCTAssertEqual(store.providerStatuses["claude"]?.severity, .degraded)
        XCTAssertEqual(store.statusBarState.content.providerStatuses["claude"]?.severity, .degraded)
    }

    @MainActor
    func testSemanticChangesAndProviderRemovalTriggerApplyProviderStatusesChange() throws {
        let defaults = try XCTUnwrap(testDefaults)
        let store = Store(defaults: defaults, now: { self.anchorDate })
        store.quotas = [makeQuota()]

        let initial = try makeStatus(summary: "Latency")
        XCTAssertTrue(store.applyProviderStatuses(["claude": initial]))

        let timestampOnly = try makeStatus(summary: "Latency", checkedAt: anchorDate.addingTimeInterval(300))
        XCTAssertFalse(store.applyProviderStatuses(["claude": timestampOnly]))
        XCTAssertEqual(store.providerStatuses["claude"]?.checkedAt, anchorDate)

        let summaryChanged = try makeStatus(
            summary: "Elevated 5xx errors",
            checkedAt: anchorDate.addingTimeInterval(600)
        )
        XCTAssertTrue(store.applyProviderStatuses(["claude": summaryChanged]))

        let urlChanged = try makeStatus(
            summary: "Elevated 5xx errors",
            checkedAt: anchorDate.addingTimeInterval(900),
            urlString: "https://status.claude.com/incidents/42"
        )
        XCTAssertTrue(store.applyProviderStatuses(["claude": urlChanged]))

        // Empty poll preserves cached status while provider remains tracked.
        XCTAssertFalse(store.applyProviderStatuses([:]))
        XCTAssertEqual(store.providerStatuses["claude"], urlChanged)

        // Removing the provider from tracked quotas prunes cached status.
        store.quotas = []
        XCTAssertTrue(store.applyProviderStatuses([:]))
        XCTAssertTrue(store.providerStatuses.isEmpty)
        XCTAssertFalse(store.applyProviderStatuses([:]))
    }

    @MainActor
    func testFailedPollsPreserveCachedOutageAndDoNotAdvanceLastFetchOnZeroStatuses() async throws {
        let claudeEndpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "claude"))
        let codexEndpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "codex"))
        let degradedBody = Data(#"{"status":{"indicator":"major","description":"API outage"}}"#.utf8)
        let operationalBody = Data(#"{"status":{"indicator":"none","description":"All Systems Operational"}}"#.utf8)
        let invalidJSON = Data("{not-valid-json".utf8)
        let transport = DiffingTestStatusTransport(queued: [
            claudeEndpoint.feedURL.absoluteString: [
                ProviderStatusHTTPResponse(statusCode: 200, etag: "\"c1\"", body: degradedBody),
                ProviderStatusHTTPResponse(statusCode: 503, etag: nil, body: Data()),
                ProviderStatusHTTPResponse(statusCode: 200, etag: "\"c2\"", body: invalidJSON)
            ],
            codexEndpoint.feedURL.absoluteString: [
                ProviderStatusHTTPResponse(statusCode: 200, etag: "\"x1\"", body: degradedBody),
                ProviderStatusHTTPResponse(statusCode: 200, etag: "\"x2\"", body: operationalBody)
            ]
        ])

        let clock = DiffingTestClock(anchorDate)
        let statusService = ProviderStatusService(transport: transport, requestTimeout: 10) { clock.now() }
        let defaults = try XCTUnwrap(testDefaults)
        let store = Store(providerStatusService: statusService, defaults: defaults, now: { clock.now() })
        store.quotas = [makeQuota(provider: "Claude"), makeQuota(provider: "Codex")]

        store.maybeFetchProviderStatuses(force: true)
        await store.providerStatusTask?.value
        store.dismissProviderIncident(for: "claude")
        XCTAssertEqual(store.lastProviderStatusFetch, anchorDate)

        // Poll 2: Claude 503 fails, Codex succeeds as operational.
        clock.advance(by: 300)
        store.maybeFetchProviderStatuses(force: true)
        await store.providerStatusTask?.value
        XCTAssertEqual(store.providerStatuses["claude"]?.severity, .partialOutage)
        XCTAssertTrue(store.visibleProviderIncidents.isEmpty)
        XCTAssertEqual(store.providerStatuses["codex"]?.severity, .operational)
        XCTAssertEqual(store.lastProviderStatusFetch, anchorDate.addingTimeInterval(300))

        // Poll 3: Claude returns invalid JSON and Codex hits network error -> zero statuses,
        // preserves cached outage while recording failed keys and advancing full-poll timestamp.
        clock.advance(by: 300)
        store.maybeFetchProviderStatuses(force: true)
        await store.providerStatusTask?.value
        XCTAssertEqual(store.providerStatuses["claude"]?.severity, .partialOutage)
        XCTAssertEqual(store.providerStatusLastFailedKeys, ["claude", "codex"])
        XCTAssertEqual(store.lastProviderStatusFetch, anchorDate.addingTimeInterval(600))
    }

    @MainActor
    func testOutageBannerCardUsesNewerLastCheckedAtForAgeLabel() throws {
        let incidentStart = anchorDate
        let latestPoll = anchorDate.addingTimeInterval(600)
        let displayNow = anchorDate.addingTimeInterval(630)
        let status = try makeStatus(checkedAt: incidentStart)

        let staleCard = ProviderOutageBannerCard(
            status: status,
            lastCheckedAt: nil,
            now: displayNow,
            onOpenStatusPage: {},
            onDismiss: {}
        )
        let freshCard = ProviderOutageBannerCard(
            status: status,
            lastCheckedAt: latestPoll,
            now: displayNow,
            onOpenStatusPage: {},
            onDismiss: {}
        )
        let olderFetchCard = ProviderOutageBannerCard(
            status: status,
            lastCheckedAt: incidentStart.addingTimeInterval(-120),
            now: displayNow,
            onOpenStatusPage: {},
            onDismiss: {}
        )

        XCTAssertEqual(staleCard.effectiveCheckedAt, incidentStart)
        XCTAssertEqual(freshCard.effectiveCheckedAt, latestPoll)
        XCTAssertEqual(olderFetchCard.effectiveCheckedAt, incidentStart)
        XCTAssertNotEqual(staleCard.bannerTitle, freshCard.bannerTitle)
        let expectedFreshAge = try XCTUnwrap(QuotaHealthState.staleAgeLabel(since: latestPoll, now: displayNow))
        XCTAssertTrue(freshCard.bannerTitle.hasSuffix(" · \(expectedFreshAge)"))
    }
}
