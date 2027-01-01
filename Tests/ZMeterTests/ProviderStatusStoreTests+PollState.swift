import Combine
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private final class PollStateTestClock: @unchecked Sendable {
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

private actor PollStateTestTransport: ProviderStatusTransport {
    private var responses: [String: [ProviderStatusHTTPResponse]]

    init(responses: [String: [ProviderStatusHTTPResponse]]) {
        self.responses = responses
    }

    func fetch(_ request: URLRequest) async throws -> ProviderStatusHTTPResponse {
        let key = request.url?.absoluteString ?? ""
        guard var list = responses[key], !list.isEmpty else {
            throw URLError(.notConnectedToInternet)
        }
        let next = list.removeFirst()
        responses[key] = list
        return next
    }
}

@MainActor
extension ProviderStatusStoreTests {
    func testManualPollPublishesInflightTimestampAndOnUpdateForUnchangedOperationalStatuses() async throws {
        let endpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "claude"))
        let operationalBody = Data(#"{"status":{"indicator":"none","description":"All Systems Operational"}}"#.utf8)
        let transport = PollStateTestTransport(responses: [
            endpoint.feedURL.absoluteString: [
                ProviderStatusHTTPResponse(statusCode: 200, etag: "\"v1\"", body: operationalBody),
                ProviderStatusHTTPResponse(statusCode: 304, etag: "\"v1\"", body: Data())
            ]
        ])
        let clock = PollStateTestClock(anchorDate)
        let statusService = ProviderStatusService(transport: transport, requestTimeout: 10) { clock.now() }
        let store = try makeStore(providerStatusService: statusService, now: { clock.now() })
        store.quotas = [makeQuota(provider: "Claude")]

        var inflightSnapshots: [Bool] = []
        let inflightSub = store.quotaStore.$providerStatusInflight.dropFirst().sink { inflightSnapshots.append($0) }
        defer { inflightSub.cancel() }

        var onUpdateCount = 0
        store.onUpdate = { onUpdateCount += 1 }

        store.maybeFetchProviderStatuses(force: true)
        XCTAssertTrue(store.providerStatusInflight)
        XCTAssertEqual(onUpdateCount, 1)
        await store.providerStatusTask?.value

        XCTAssertFalse(store.providerStatusInflight)
        XCTAssertEqual(inflightSnapshots, [true, false])
        XCTAssertEqual(onUpdateCount, 2)
        XCTAssertEqual(store.lastProviderStatusFetch, anchorDate)
        XCTAssertTrue(store.providerStatusLastFailedKeys.isEmpty)

        clock.advance(by: 120)
        store.maybeFetchProviderStatuses(force: true)
        XCTAssertTrue(store.providerStatusInflight)
        XCTAssertEqual(onUpdateCount, 3)
        await store.providerStatusTask?.value

        XCTAssertFalse(store.providerStatusInflight)
        XCTAssertEqual(inflightSnapshots, [true, false, true, false])
        XCTAssertEqual(onUpdateCount, 4)
        XCTAssertEqual(store.lastProviderStatusFetch, anchorDate.addingTimeInterval(120))
        XCTAssertFalse(store.quotaHealth.isDegraded)
    }

    func testFirstFailedPollSurfacesFailedKeysWhilePreservingCachedStatus() async throws {
        let endpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "claude"))
        let operationalBody = Data(#"{"status":{"indicator":"none","description":"All Systems Operational"}}"#.utf8)
        let transport = PollStateTestTransport(responses: [
            endpoint.feedURL.absoluteString: [
                ProviderStatusHTTPResponse(statusCode: 200, etag: "\"v1\"", body: operationalBody),
                ProviderStatusHTTPResponse(statusCode: 503, etag: nil, body: Data()),
                ProviderStatusHTTPResponse(statusCode: 200, etag: "\"v2\"", body: operationalBody)
            ]
        ])
        let clock = PollStateTestClock(anchorDate)
        let statusService = ProviderStatusService(transport: transport, requestTimeout: 10) { clock.now() }
        let store = try makeStore(providerStatusService: statusService, now: { clock.now() })
        store.quotas = [makeQuota(provider: "Claude")]

        store.maybeFetchProviderStatuses(force: true)
        await store.providerStatusTask?.value
        XCTAssertEqual(store.providerStatus(forProvider: "claude")?.severity, .operational)
        XCTAssertTrue(store.providerStatusLastFailedKeys.isEmpty)

        clock.advance(by: 60)
        store.maybeFetchProviderStatuses(force: true)
        await store.providerStatusTask?.value
        XCTAssertEqual(store.providerStatusLastFailedKeys, ["claude"])
        XCTAssertTrue(store.hasFailedProviderStatusCheck(forProvider: "claude"))
        XCTAssertEqual(store.providerStatus(forProvider: "claude")?.severity, .operational)
        XCTAssertEqual(store.lastProviderStatusFetch, anchorDate.addingTimeInterval(60))
        XCTAssertFalse(store.quotaHealth.isDegraded)

        clock.advance(by: 60)
        store.maybeFetchProviderStatuses(force: true)
        await store.providerStatusTask?.value
        XCTAssertTrue(store.providerStatusLastFailedKeys.isEmpty)
        XCTAssertFalse(store.hasFailedProviderStatusCheck(forProvider: "claude"))
    }
}
