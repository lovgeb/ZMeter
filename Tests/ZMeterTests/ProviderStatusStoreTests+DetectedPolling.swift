import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private actor QueuedStatusTransport: ProviderStatusTransport {
    private var queued: [String: [ProviderStatusHTTPResponse]]
    private(set) var requestCounts: [String: Int] = [:]

    init(queued: [String: [ProviderStatusHTTPResponse]]) {
        self.queued = queued
    }

    func fetch(_ request: URLRequest) async throws -> ProviderStatusHTTPResponse {
        let key = request.url?.absoluteString ?? ""
        requestCounts[key, default: 0] += 1
        guard var list = queued[key], !list.isEmpty else {
            throw URLError(.notConnectedToInternet)
        }
        let next = list.removeFirst()
        queued[key] = list
        return next
    }
}

@MainActor
extension ProviderStatusStoreTests {
    private func operationalResponse(etag: String = "\"v1\"") -> ProviderStatusHTTPResponse {
        let body = Data(#"{"status":{"indicator":"none","description":"All Systems Operational"}}"#.utf8)
        return ProviderStatusHTTPResponse(statusCode: 200, etag: etag, body: body)
    }

    private func degradedResponse(
        etag: String = "\"v2\"",
        description: String = "Elevated latency"
    ) -> ProviderStatusHTTPResponse {
        let body = Data("{\"status\":{\"indicator\":\"minor\",\"description\":\"\(description)\"}}".utf8)
        return ProviderStatusHTTPResponse(statusCode: 200, etag: etag, body: body)
    }

    private func makeStatusService(transport: QueuedStatusTransport) -> ProviderStatusService {
        let fixedDate = anchorDate
        return ProviderStatusService(transport: transport, requestTimeout: 10) { fixedDate }
    }

    private func makeInventory(knownIDs: Set<String>) -> InstalledAgentInventory {
        InstalledAgentInventory(
            installedKnownIDs: knownIDs,
            checkedDynamicIDs: [:],
            installedAppNames: [],
            applicationsDirectoryMtimes: [:],
            scannedAt: anchorDate
        )
    }

    func testPolledProviderStatusKeysUnionsDetectedAndAddedWhileBannersStayTrackedOnly() throws {
        let store = try makeStore()
        store.quotas = [makeQuota(provider: "Claude"), makeQuota(provider: "Z.ai")]
        store.subscriptions = [
            "copilot": [
                AgentSubscription(amount: 10, currency: .usd, cycle: .monthly, startDate: "2026-01-01")
            ]
        ]
        store.installedAgentInventory = makeInventory(knownIDs: ["codex", "openrouter"])
        store.addProviderKey("cursor")
        store.addProviderKey("openrouter")

        XCTAssertEqual(store.trackedProviderStatusKeys, ["claude", "copilot"])
        XCTAssertEqual(store.polledProviderStatusKeys, ["claude", "codex", "copilot", "cursor"])

        let claudeURL = try XCTUnwrap(URL(string: "https://status.claude.com"))
        let codexURL = try XCTUnwrap(URL(string: "https://status.openai.com"))
        let cursorURL = try XCTUnwrap(URL(string: "https://status.cursor.com"))
        let statuses: [String: ProviderServiceStatus] = [
            "claude": ProviderServiceStatus(
                providerKey: "claude",
                severity: .partialOutage,
                incidentID: "inc-claude",
                summary: "API errors",
                checkedAt: anchorDate,
                statusPageURL: claudeURL
            ),
            "codex": ProviderServiceStatus(
                providerKey: "codex",
                severity: .majorOutage,
                incidentID: "inc-codex",
                summary: "Codex outage",
                checkedAt: anchorDate,
                statusPageURL: codexURL
            ),
            "cursor": ProviderServiceStatus(
                providerKey: "cursor",
                severity: .degraded,
                incidentID: "inc-cursor",
                summary: "Elevated latency",
                checkedAt: anchorDate,
                statusPageURL: cursorURL
            )
        ]

        store.applyProviderStatuses(statuses)

        XCTAssertEqual(store.providerStatus(forProvider: "claude")?.severity, .partialOutage)
        XCTAssertEqual(store.providerStatus(forProvider: "codex")?.severity, .majorOutage)
        XCTAssertEqual(store.providerStatus(forProvider: "cursor")?.severity, .degraded)

        // Dashboard outage banners remain scoped strictly to active quotas and subscriptions.
        XCTAssertEqual(store.activeProviderIncidents.map(\.providerKey), ["claude"])
        XCTAssertEqual(store.visibleProviderIncidents.map(\.providerKey), ["claude"])
    }

    func testAddProviderKeyTriggersImmediatePollWithoutWaitingForTTL() async throws {
        let claudeEndpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "claude"))
        let cursorEndpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "cursor"))
        let transport = QueuedStatusTransport(queued: [
            claudeEndpoint.feedURL.absoluteString: [operationalResponse()],
            cursorEndpoint.feedURL.absoluteString: [degradedResponse()]
        ])
        let statusService = makeStatusService(transport: transport)
        let store = try makeStore(providerStatusService: statusService)
        store.quotas = [makeQuota(provider: "Claude")]

        store.maybeFetchProviderStatuses(force: true)
        await store.providerStatusTask?.value
        XCTAssertEqual(store.providerStatus(forProvider: "claude")?.severity, .operational)
        XCTAssertEqual(store.lastProviderStatusFetch, anchorDate)

        // Adding a pollable provider immediately polls it without waiting for the 5-minute TTL.
        store.addProviderKey("cursor")
        await store.providerStatusTask?.value
        XCTAssertEqual(store.providerStatus(forProvider: "cursor")?.severity, .degraded)
        XCTAssertEqual(store.providerStatus(forProvider: "claude")?.severity, .operational)

        // Removing the added provider prunes its cached status when it leaves polledProviderStatusKeys.
        store.removeAddedProviderKey("cursor")
        XCTAssertNil(store.providerStatus(forProvider: "cursor"))
    }

    func testApplyInstalledAgentInventoryPollsNewlyDetectedProviders() async throws {
        let codexEndpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "codex"))
        let cursorEndpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "cursor"))
        let transport = QueuedStatusTransport(queued: [
            codexEndpoint.feedURL.absoluteString: [operationalResponse()],
            cursorEndpoint.feedURL.absoluteString: [degradedResponse()]
        ])
        let statusService = makeStatusService(transport: transport)
        let store = try makeStore(providerStatusService: statusService)

        store.applyInstalledAgentInventory(makeInventory(knownIDs: ["codex", "cursor"]))
        await store.providerStatusTask?.value

        XCTAssertEqual(store.providerStatus(forProvider: "codex")?.severity, .operational)
        XCTAssertEqual(store.providerStatus(forProvider: "cursor")?.severity, .degraded)
        XCTAssertTrue(store.visibleProviderIncidents.isEmpty)

        // Removing cursor from detected inventory prunes its cached status.
        store.applyInstalledAgentInventory(makeInventory(knownIDs: ["codex"]))
        XCTAssertEqual(store.providerStatus(forProvider: "codex")?.severity, .operational)
        XCTAssertNil(store.providerStatus(forProvider: "cursor"))
    }

    func testCheckNowFromMenuTriggersForcedStatusPoll() async throws {
        let cursorEndpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "cursor"))
        let transport = QueuedStatusTransport(queued: [
            cursorEndpoint.feedURL.absoluteString: [
                operationalResponse(etag: "\"v1\""),
                degradedResponse(etag: "\"v2\"", description: "Elevated API latency")
            ]
        ])
        let statusService = makeStatusService(transport: transport)
        let store = try makeStore(providerStatusService: statusService)
        store.addProviderKey("cursor")
        await store.providerStatusTask?.value
        XCTAssertEqual(store.providerStatus(forProvider: "cursor")?.severity, .operational)

        // Check Now forces a fresh poll even within the status TTL.
        let delegate = AppDelegate(store: store)
        delegate.checkProviderStatusesFromMenu()
        await store.providerStatusTask?.value
        XCTAssertEqual(store.providerStatus(forProvider: "cursor")?.severity, .degraded)
    }

    func testFailedPollsSurfaceUnavailableAndExpireStaleCacheAfterConsecutiveFailures() async throws {
        let cursorEndpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "cursor"))
        let transport = QueuedStatusTransport(queued: [
            cursorEndpoint.feedURL.absoluteString: [
                ProviderStatusHTTPResponse(statusCode: 503, etag: nil, body: Data()),
                degradedResponse(etag: "\"v1\""),
                ProviderStatusHTTPResponse(statusCode: 503, etag: nil, body: Data()),
                ProviderStatusHTTPResponse(statusCode: 503, etag: nil, body: Data()),
                ProviderStatusHTTPResponse(statusCode: 503, etag: nil, body: Data())
            ]
        ])
        let statusService = makeStatusService(transport: transport)
        let store = try makeStore(providerStatusService: statusService)
        let claudeQuota = makeQuota(provider: "Claude")
        store.applyQuotaFetchResult(
            .success(QuotaFetchResult(
                quotas: [claudeQuota],
                unavailableProviders: [],
                sourceHealth: [SourceHealth.healthy(source: .tokscale, at: anchorDate)]
            )),
            at: anchorDate
        )

        // Poll 1 (from addProviderKey): initial failure marks checkFailed without touching local quota health.
        store.addProviderKey("cursor")
        await store.providerStatusTask?.value
        XCTAssertNil(store.providerStatus(forProvider: "cursor"))
        XCTAssertTrue(store.hasFailedProviderStatusCheck(forProvider: "cursor"))
        let failedItem = try XCTUnwrap(
            store.providerStatusItems(chinese: false).first { $0.providerKey == "cursor" }
        )
        XCTAssertTrue(failedItem.checkFailed)
        XCTAssertFalse(store.quotaHealth.isDegraded)
        XCTAssertEqual(store.quotas, [claudeQuota])

        // Poll 2: success clears failure count and populates live status.
        store.maybeFetchProviderStatuses(for: ["cursor"], force: true)
        await store.providerStatusTask?.value
        XCTAssertEqual(store.providerStatus(forProvider: "cursor")?.severity, .degraded)
        XCTAssertFalse(store.hasFailedProviderStatusCheck(forProvider: "cursor"))

        // Polls 3 & 4 (2 consecutive failures): preserve cached status.
        for _ in 0 ..< 2 {
            store.maybeFetchProviderStatuses(for: ["cursor"], force: true)
            await store.providerStatusTask?.value
            XCTAssertEqual(store.providerStatus(forProvider: "cursor")?.severity, .degraded)
        }

        // Poll 5 (3rd consecutive failure): expires stale cached status and surfaces unavailable state.
        store.maybeFetchProviderStatuses(for: ["cursor"], force: true)
        await store.providerStatusTask?.value
        XCTAssertNil(store.providerStatus(forProvider: "cursor"))
        XCTAssertTrue(store.hasFailedProviderStatusCheck(forProvider: "cursor"))
        XCTAssertFalse(store.quotaHealth.isDegraded)
        XCTAssertEqual(store.quotas, [claudeQuota])
        XCTAssertEqual(store.lastSuccessfulQuotaFetch, anchorDate)
    }
}
