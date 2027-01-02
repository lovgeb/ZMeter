import Foundation
import XCTest
@testable import ZMeterCore
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

private final class ConcurrencyTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var activeCount = 0
    private var peakActiveCount = 0

    func enter() {
        lock.lock()
        activeCount += 1
        if activeCount > peakActiveCount {
            peakActiveCount = activeCount
        }
        lock.unlock()
    }

    func leave() {
        lock.lock()
        activeCount -= 1
        lock.unlock()
    }

    var maxObservedConcurrency: Int {
        lock.lock()
        defer { lock.unlock() }
        return peakActiveCount
    }
}

private final class LockedRecorder<Element>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Element] = []

    func append(_ element: Element) {
        lock.lock()
        items.append(element)
        lock.unlock()
    }

    func snapshot() -> [Element] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

final class QuotaPollingSupportTests: XCTestCase {
    override func tearDown() {
        WebSessionQuotaPoller.clearOrganizationCache()
        super.tearDown()
    }

    func testMapConcurrentlyHandlesEmptyAndClampsNonPositiveMaxConcurrency() {
        let queue = DispatchQueue(label: "QuotaPollingSupportTests.clamp", attributes: .concurrent)

        let empty: [Int] = QuotaPollingSupport.mapConcurrently([], maxConcurrency: 3, queue: queue) { $0 }
        XCTAssertTrue(empty.isEmpty)

        for requestedLimit in [0, -2] {
            let tracker = ConcurrencyTracker()
            let inputs = Array(0 ..< 4)
            let outputs = QuotaPollingSupport.mapConcurrently(
                inputs,
                maxConcurrency: requestedLimit,
                queue: queue
            ) { value in
                tracker.enter()
                Thread.sleep(forTimeInterval: 0.01)
                tracker.leave()
                return value * 10
            }

            XCTAssertEqual(outputs, [0, 10, 20, 30])
            XCTAssertEqual(tracker.maxObservedConcurrency, 1)
        }
    }

    func testMapConcurrentlyBoundsConcurrencyAndPreservesInputOrder() {
        let queue = DispatchQueue(label: "QuotaPollingSupportTests.bounded", attributes: .concurrent)
        let tracker = ConcurrencyTracker()
        let inputs = Array(0 ..< 6)

        let outputs = QuotaPollingSupport.mapConcurrently(
            inputs,
            maxConcurrency: 2,
            queue: queue
        ) { value in
            tracker.enter()
            // Earlier items sleep longer so completion order differs from input order.
            let delay = TimeInterval(inputs.count - value) * 0.005
            Thread.sleep(forTimeInterval: delay)
            tracker.leave()
            return "item-\(value)"
        }

        XCTAssertEqual(outputs, inputs.map { "item-\($0)" })
        XCTAssertLessThanOrEqual(tracker.maxObservedConcurrency, 2)
        XCTAssertGreaterThanOrEqual(tracker.maxObservedConcurrency, 1)
    }

    func testMakeJSONGetRequestDefaultsCookieHandlingAndHeaders() throws {
        let url = try XCTUnwrap(URL(string: "https://api.example.com/v1/quota"))
        let defaultCookies = URLRequest(url: url).httpShouldHandleCookies

        let directRequest = DirectAPIBalancePoller.makeAuthorizedRequest(
            url: url,
            apiKey: "sk-direct-123",
            timeout: 12
        )
        XCTAssertEqual(directRequest.url, url)
        XCTAssertEqual(directRequest.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertEqual(directRequest.timeoutInterval, 12)
        XCTAssertEqual(directRequest.httpMethod, "GET")
        XCTAssertEqual(directRequest.httpShouldHandleCookies, defaultCookies)
        XCTAssertEqual(directRequest.value(forHTTPHeaderField: "Authorization"), "Bearer sk-direct-123")
        XCTAssertEqual(directRequest.value(forHTTPHeaderField: "Accept"), "application/json")

        let sessionRequest = WebSessionQuotaPoller.makeSessionRequest(
            url: url,
            cookieHeader: "sessionKey=secret-cookie",
            timeout: 8,
            additionalHeaders: ["X-Custom": "value-1"]
        )
        XCTAssertEqual(sessionRequest.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertEqual(sessionRequest.timeoutInterval, 8)
        XCTAssertEqual(sessionRequest.httpMethod, "GET")
        XCTAssertFalse(sessionRequest.httpShouldHandleCookies)
        XCTAssertEqual(sessionRequest.value(forHTTPHeaderField: "Cookie"), "sessionKey=secret-cookie")
        XCTAssertEqual(sessionRequest.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertEqual(sessionRequest.value(forHTTPHeaderField: "X-Custom"), "value-1")

        let oauthRequest = WebSessionQuotaPoller.makeOAuthRequest(
            url: url,
            accessToken: "oauth-token-456",
            tokenType: "Bearer",
            timeout: 9,
            additionalHeaders: ["anthropic-beta": "oauth-2025-04-20"]
        )
        XCTAssertEqual(oauthRequest.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertEqual(oauthRequest.timeoutInterval, 9)
        XCTAssertEqual(oauthRequest.httpMethod, "GET")
        XCTAssertFalse(oauthRequest.httpShouldHandleCookies)
        XCTAssertEqual(oauthRequest.value(forHTTPHeaderField: "Authorization"), "Bearer oauth-token-456")
        XCTAssertEqual(oauthRequest.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertEqual(oauthRequest.value(forHTTPHeaderField: "anthropic-beta"), "oauth-2025-04-20")
    }

    func testProviderConnectionProbeRequestBuildersPreserveHeadersAndCookieHandling() throws {
        let url = try XCTUnwrap(URL(string: "https://api.example.com/v1/quota"))
        let defaultCookies = URLRequest(url: url).httpShouldHandleCookies

        let probeEndpoint = ProviderConnectionProbeEndpoint(providerKey: "deepseek", url: url)
        let probeDirect = ProviderConnectionProbe.makeRequest(for: probeEndpoint, apiKey: "sk-probe", timeout: 7)
        XCTAssertEqual(probeDirect.httpShouldHandleCookies, defaultCookies)
        XCTAssertEqual(probeDirect.value(forHTTPHeaderField: "Authorization"), "Bearer sk-probe")
    }

    func testExecuteMappedRequestMapsTransportErrorsAndPassesThroughResponses() throws {
        let url = try XCTUnwrap(URL(string: "https://api.example.com/v1/balance"))
        let request = QuotaPollingSupport.makeJSONGetRequest(url: url)

        let expected = DirectAPIHTTPResponse(statusCode: 200, body: Data("{}".utf8))
        let actual = try QuotaPollingSupport.executeMappedRequest(request) { _ in expected }
        XCTAssertEqual(actual, expected)

        XCTAssertThrowsError(
            try QuotaPollingSupport.executeMappedRequest(request) { _ in
                throw URLError(.timedOut)
            }
        ) { error in
            XCTAssertEqual(error as? DirectAPIBalanceError, .timedOut)
        }

        XCTAssertThrowsError(
            try QuotaPollingSupport.executeMappedRequest(request) { _ in
                throw ProviderStatusTransportError.disallowedRedirect
            }
        ) { error in
            XCTAssertEqual(error as? DirectAPIBalanceError, .disallowedRedirect)
        }

        XCTAssertThrowsError(
            try QuotaPollingSupport.executeMappedRequest(request) { _ in
                throw ProviderStatusTransportError.responseTooLarge(maxBytes: 512)
            }
        ) { error in
            XCTAssertEqual(error as? DirectAPIBalanceError, .responseTooLarge(maxBytes: 512))
        }
    }

    func testWebSessionPollAllPreservesInputOrderAndMapsTransportErrors() throws {
        let keychain = DirectAPIMockKeychain()
        XCTAssertTrue(keychain.saveOAuthToken(
            OAuthTokenPayload(accessToken: "claude-token"),
            forProvider: "claude"
        ))
        XCTAssertTrue(keychain.saveOAuthToken(
            OAuthTokenPayload(accessToken: "codex-token"),
            forProvider: "codex"
        ))

        let results = WebSessionQuotaPoller.pollAll(
            keychain: keychain,
            maxConcurrency: 2,
            queue: DispatchQueue(label: "QuotaPollingSupportTests.webSessionPollAll", attributes: .concurrent),
            runner: { request in
                XCTAssertFalse(request.httpShouldHandleCookies)
                let host = request.url?.host ?? ""
                if host == "api.anthropic.com" {
                    // Delay claude so codex finishes first, verifying input-order preservation.
                    Thread.sleep(forTimeInterval: 0.02)
                    let json = #"{"five_hour":{"utilization":25},"seven_day":{"utilization":10}}"#
                    return DirectAPIHTTPResponse(statusCode: 200, body: Data(json.utf8))
                }
                throw URLError(.timedOut)
            }
        )

        XCTAssertEqual(results.map(\.provider), ["claude", "codex"])
        let claudeQuotas = try results[0].result.get()
        XCTAssertEqual(claudeQuotas.first?.canonicalKey, "claude")
        if case let .failure(error) = results[1].result {
            XCTAssertEqual(error as? DirectAPIBalanceError, .timedOut)
        } else {
            XCTFail("Expected mapped DirectAPIBalanceError.timedOut for codex")
        }
    }
}

final class QuotaPollingSupportConcurrencyTests: XCTestCase {
    func testExecuteMappedRequestAsyncPassesThroughRethrowsCancellationAndMapsErrors() async throws {
        let request = try QuotaPollingSupport.makeJSONGetRequest(
            url: XCTUnwrap(URL(string: "https://api.example.com/v1/balance"))
        )
        let expected = DirectAPIHTTPResponse(statusCode: 200, body: Data("{}".utf8))
        let actual = try await QuotaPollingSupport.executeMappedRequestAsync(request) { _ in expected }
        XCTAssertEqual(actual, expected)
        do {
            _ = try await QuotaPollingSupport.executeMappedRequestAsync(request) { _ in throw CancellationError() }
            XCTFail("Expected CancellationError to be rethrown")
        } catch is CancellationError {}
        do {
            _ = try await QuotaPollingSupport.executeMappedRequestAsync(request) { _ in throw URLError(.timedOut) }
            XCTFail("Expected mapped timedOut error")
        } catch let error as DirectAPIBalanceError {
            XCTAssertEqual(error, .timedOut)
        }
    }

    func testPollConcurrentlyAsyncBoundsConcurrencyAndPreservesOrder() async throws {
        let empty = await QuotaPollingSupport.pollConcurrentlyAsync(
            targets: [String](), maxConcurrency: 2,
            source: { .directAPI(provider: $0) }, fetch: { Self.makeTestQuota(provider: $0) }
        )
        XCTAssertTrue(empty.isEmpty)

        let tracker = ConcurrencyTracker()
        let targets = ["t0", "t1", "t2", "t3", "t4"]
        let results = await QuotaPollingSupport.pollConcurrentlyAsync(
            targets: targets, maxConcurrency: 2, source: { .directAPI(provider: $0) },
            fetch: { target in
                tracker.enter()
                defer { tracker.leave() }
                let delay = UInt64(targets.count - (Int(target.dropFirst()) ?? 0)) * 8_000_000
                try await Task.sleep(nanoseconds: delay)
                return Self.makeTestQuota(provider: target)
            }
        )
        XCTAssertEqual(results.map(\.provider), targets)
        XCTAssertLessThanOrEqual(tracker.maxObservedConcurrency, 2)
        for (index, item) in results.enumerated() {
            XCTAssertEqual(try item.result.get().first?.canonicalKey, targets[index])
        }
    }

    func testPollConcurrentlyAsyncShortCircuitsBackoffAndRecordsRateLimit() async throws {
        let (store, cleanup) = try Self.makeIsolatedStore("Async")
        defer { cleanup() }
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let pollTime = baseDate.addingTimeInterval(10)
        store.recordRateLimit(for: .directAPI(provider: "alpha"), retryAfter: nil, at: baseDate)

        let invoked = LockedRecorder<String>()
        let results = await QuotaPollingSupport.pollConcurrentlyAsync(
            targets: ["alpha", "beta", "gamma"],
            maxConcurrency: 2,
            backoff: QuotaBackoffContext(store: store, ignore: false, now: pollTime),
            source: { .directAPI(provider: $0) },
            fetch: { provider in
                invoked.append(provider)
                if provider == "beta" { throw DirectAPIBalanceError.rateLimited(retryAfter: 90) }
                return Self.makeTestQuota(provider: provider)
            }
        )

        XCTAssertEqual(results.map(\.provider), ["alpha", "beta", "gamma"])
        XCTAssertFalse(invoked.snapshot().contains("alpha"))
        if case let .failure(error) = results[0].result {
            XCTAssertEqual(error as? DirectAPIBalanceError, .rateLimited(retryAfter: 50))
        } else {
            XCTFail("Expected backed-off alpha to short-circuit")
        }
        XCTAssertTrue(store.isInBackoff(for: .directAPI(provider: "beta"), at: pollTime.addingTimeInterval(1)))
        XCTAssertEqual(try results[2].result.get().first?.canonicalKey, "gamma")
    }

    func testPollConcurrentlyAsyncStopsEnqueuingAfterCancellation() async {
        let invoked = LockedRecorder<String>()
        var startedContinuation: AsyncStream<Void>.Continuation?
        let startedStream = AsyncStream<Void> { startedContinuation = $0 }
        let signalStarted = startedContinuation
        let task = Task {
            await QuotaPollingSupport.pollConcurrentlyAsync(
                targets: ["c0", "c1", "c2", "c3"],
                maxConcurrency: 1,
                source: { .directAPI(provider: $0) },
                fetch: { provider in
                    invoked.append(provider)
                    signalStarted?.yield()
                    signalStarted?.finish()
                    try await Task.sleep(nanoseconds: 200_000_000)
                    return Self.makeTestQuota(provider: provider)
                }
            )
        }
        for await _ in startedStream { break }
        task.cancel()
        let results = await task.value
        XCTAssertEqual(invoked.snapshot(), ["c0"])
        XCTAssertLessThan(results.count, 4)
    }

    func testEnqueuePollConcurrentlyBoundsConcurrencyPreservesOrderAndHandlesBackoff() throws {
        let (store, cleanup) = try Self.makeIsolatedStore("Sync")
        defer { cleanup() }
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let pollTime = baseDate.addingTimeInterval(10)
        store.recordRateLimit(for: .webSession(provider: "alpha"), retryAfter: nil, at: baseDate)

        let tracker = ConcurrencyTracker()
        let invoked = LockedRecorder<String>()
        let group = DispatchGroup()
        let lock = NSLock()
        var results: [QuotaPollingSupport.PollResult] = []
        let dispatch = QuotaWorkerDispatch(
            maxConcurrency: 2,
            queue: DispatchQueue(label: "QuotaPollingSupportTests.enqueuePoll", attributes: .concurrent),
            group: group,
            backoff: QuotaBackoffContext(store: store, ignore: false, now: pollTime)
        )
        QuotaPollingSupport.enqueuePollConcurrently(
            targets: ["alpha", "beta", "gamma", "delta"],
            dispatch: dispatch,
            source: { .webSession(provider: $0) },
            fetch: { provider in
                tracker.enter()
                defer { tracker.leave() }
                invoked.append(provider)
                if provider == "beta" { Thread.sleep(forTimeInterval: 0.02) }
                if provider == "gamma" { throw DirectAPIBalanceError.rateLimited(retryAfter: 120) }
                return Self.makeTestQuota(provider: provider)
            },
            completion: { snapshot in
                lock.lock()
                results = snapshot
                lock.unlock()
            }
        )
        group.wait()

        XCTAssertEqual(results.map(\.provider), ["alpha", "beta", "gamma", "delta"])
        XCTAssertLessThanOrEqual(tracker.maxObservedConcurrency, 2)
        XCTAssertFalse(invoked.snapshot().contains("alpha"))
        XCTAssertEqual(try results[1].result.get().first?.canonicalKey, "beta")
        XCTAssertTrue(store.isInBackoff(for: .webSession(provider: "gamma"), at: pollTime.addingTimeInterval(1)))
        XCTAssertEqual(try results[3].result.get().first?.canonicalKey, "delta")
    }

    private static func makeIsolatedStore(_ suffix: String) throws -> (QuotaBackoffStore, () -> Void) {
        let suiteName = "ZMeterTests.QuotaPollingSupport.\(suffix).\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        return (QuotaBackoffStore(defaults: defaults), { defaults.removePersistentDomain(forName: suiteName) })
    }

    private static func makeTestQuota(provider: String) -> ProviderQuota {
        ProviderQuota(
            provider: provider, canonicalKey: provider, plan: "Test",
            sessionRemainingPercent: 80, sessionResetsAt: nil,
            weeklyRemainingPercent: nil, weeklyResetsAt: nil, metrics: []
        )
    }
}
