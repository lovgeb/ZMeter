import Foundation
import XCTest
@testable import ZMeterCore
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

private actor ConcurrencyTracker {
    private var inFlight = 0
    private(set) var maxObserved = 0

    func enter() {
        inFlight += 1
        if inFlight > maxObserved {
            maxObserved = inFlight
        }
    }

    func exit() {
        inFlight -= 1
    }
}

final class PooledHTTPTransportAndAsyncPollingTests: XCTestCase {
    override func tearDown() {
        WebSessionQuotaPoller.clearOrganizationCache()
        super.tearDown()
    }

    private func makeStubConfiguration(timeout: TimeInterval = 2.0) -> URLSessionConfiguration {
        let config = DirectAPIHTTPTransport.makeSessionConfiguration(timeout: timeout)
        config.protocolClasses = [StubProviderStatusURLProtocol.self]
        return config
    }

    private func makeStubSession(timeout: TimeInterval = 2.0) -> URLSession {
        URLSession(configuration: makeStubConfiguration(timeout: timeout))
    }

    private func makeStubRequest(url: URL, stubID: String, timeout: TimeInterval = 2.0) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue(stubID, forHTTPHeaderField: StubProviderStatusURLProtocol.stubIDHeader)
        return request
    }

    func testSharedSessionReuseAcrossTransports() {
        let first = DirectAPIHTTPTransport.resolveSession(configuration: nil, session: nil)
        let second = DirectAPIHTTPTransport.resolveSession(configuration: nil, session: nil)
        XCTAssertTrue(first.session === second.session)
        XCTAssertTrue(first.session === DirectAPIHTTPTransport.sharedSession)
        XCTAssertFalse(first.ownsSession)
        XCTAssertFalse(second.ownsSession)

        let sharedConfig = DirectAPIHTTPTransport.sharedSession.configuration
        XCTAssertNil(sharedConfig.httpCookieStorage)
        XCTAssertFalse(sharedConfig.httpShouldSetCookies)
        XCTAssertNil(sharedConfig.urlCache)
        XCTAssertNil(sharedConfig.urlCredentialStorage)

        let customConfig = DirectAPIHTTPTransport.makeSessionConfiguration(timeout: 3.0)
        let dedicated = DirectAPIHTTPTransport.resolveSession(configuration: customConfig, session: nil)
        XCTAssertTrue(dedicated.ownsSession)
        XCTAssertFalse(dedicated.session === DirectAPIHTTPTransport.sharedSession)
        dedicated.session.invalidateAndCancel()

        let fxFirst = URLSessionExchangeRateTransport()
        let fxSecond = URLSessionExchangeRateTransport(timeout: 5.0)
        XCTAssertTrue(fxFirst.session === fxSecond.session)
        XCTAssertTrue(fxFirst.session === URLSessionExchangeRateTransport.sharedSession)
        XCTAssertNil(fxFirst.session.configuration.httpCookieStorage)
        XCTAssertFalse(fxFirst.session.configuration.httpShouldSetCookies)
        XCTAssertNil(fxFirst.session.configuration.urlCache)
        XCTAssertNil(fxFirst.session.configuration.urlCredentialStorage)

        let loopbackConfig = LocalRuntimeCollector.sharedLoopbackSession.configuration
        XCTAssertNil(loopbackConfig.httpCookieStorage)
        XCTAssertFalse(loopbackConfig.httpShouldSetCookies)
        XCTAssertNil(loopbackConfig.urlCache)
        XCTAssertNil(loopbackConfig.urlCredentialStorage)
    }

    func testPerformRequestAsyncEnforcesRedirectsByteCapsAndTimeouts() async throws {
        let url = try XCTUnwrap(URL(string: "https://api.example.com/v1/balance"))
        let session = makeStubSession(timeout: 5.0)

        // 1. Disallowed cross-host redirect
        let redirectStubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: redirectStubID) }
        let evilTarget = try XCTUnwrap(URL(string: "https://evil.example.com/steal"))
        StubProviderStatusURLProtocol.register(id: redirectStubID) { _ in
            .redirect(statusCode: 302, location: evilTarget)
        }
        do {
            _ = try await DirectAPIHTTPTransport.performRequestAsync(
                makeStubRequest(url: url, stubID: redirectStubID),
                session: session
            )
            XCTFail("Expected disallowedRedirect")
        } catch let error as DirectAPIBalanceError {
            XCTAssertEqual(error, .disallowedRedirect)
        }

        // 2. Streamed byte cap enforcement
        let largeStubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: largeStubID) }
        StubProviderStatusURLProtocol.register(id: largeStubID) { _ in
            .response(
                statusCode: 200,
                headers: [:],
                chunks: [Data(repeating: 0x41, count: 40), Data(repeating: 0x42, count: 40)]
            )
        }
        do {
            _ = try await DirectAPIHTTPTransport.performRequestAsync(
                makeStubRequest(url: url, stubID: largeStubID),
                maxResponseBytes: 64,
                session: session
            )
            XCTFail("Expected responseTooLarge")
        } catch let error as DirectAPIBalanceError {
            XCTAssertEqual(error, .responseTooLarge(maxBytes: 64))
        }

        // 3. Per-request timeout on shared session honors request.timeoutInterval
        let hangStubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: hangStubID) }
        StubProviderStatusURLProtocol.register(id: hangStubID) { _ in
            .hang {}
        }
        do {
            _ = try await DirectAPIHTTPTransport.performRequestAsync(
                makeStubRequest(url: url, stubID: hangStubID, timeout: 0.15),
                session: session
            )
            XCTFail("Expected timedOut for stalled request")
        } catch let error as DirectAPIBalanceError {
            XCTAssertEqual(error, .timedOut)
        }
    }

    func testPerformRequestAsyncCancelsInFlightTaskOnSwiftCancellation() async throws {
        let url = try XCTUnwrap(URL(string: "https://api.example.com/v1/hang"))
        let stubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: stubID) }

        var startedContinuation: AsyncStream<Void>.Continuation?
        let startedStream = AsyncStream<Void> { continuation in
            startedContinuation = continuation
        }
        let signalStarted = startedContinuation
        StubProviderStatusURLProtocol.register(id: stubID) { _ in
            .hang {
                signalStarted?.yield()
                signalStarted?.finish()
            }
        }

        let session = makeStubSession(timeout: 5.0)
        let request = makeStubRequest(url: url, stubID: stubID, timeout: 5.0)
        let inFlight = Task {
            try await DirectAPIHTTPTransport.performRequestAsync(request, session: session)
        }
        for await _ in startedStream {
            break
        }
        inFlight.cancel()
        do {
            _ = try await inFlight.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected.
        }
    }

    func testDirectAPIPollAllAsyncEnforcesBoundedConcurrencyAndOrdering() async throws {
        let keychain = DirectAPIMockKeychain()
        keychain.saveKey("ds-key", account: KeychainStore.providerAccount(for: "deepseek"))
        keychain.saveKey("or-key", account: KeychainStore.providerAccount(for: "openrouter"))

        let serialTracker = ConcurrencyTracker()
        let serialResults = await DirectAPIBalancePoller.pollAllAsync(
            keychain: keychain,
            environment: [:],
            localConfigURL: URL(filePath: "/tmp/nonexistent-zcode.json"),
            maxConcurrency: 1,
            runner: { request in
                await serialTracker.enter()
                try await Task.sleep(nanoseconds: 50_000_000)
                await serialTracker.exit()
                let url = request.url?.absoluteString ?? ""
                if url.contains("deepseek") {
                    let body = #"{"is_available":true,"balance_infos":[{"currency":"USD","total_balance":"7.50"}]}"#
                    return DirectAPIHTTPResponse(statusCode: 200, body: Data(body.utf8))
                }
                let body = #"{"data":{"total_credits":10.0,"total_usage":2.5}}"#
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(body.utf8))
            }
        )

        let maxSerial = await serialTracker.maxObserved
        XCTAssertEqual(maxSerial, 1)
        XCTAssertEqual(serialResults.map(\.provider), ["deepseek", "openrouter"])
        XCTAssertEqual(try serialResults[0].result.get().first?.metrics.first?.remainingLabel, "$7.50")
        XCTAssertEqual(try serialResults[1].result.get().first?.metrics.first?.remainingLabel, "$7.50")
    }

    func testWebSessionPollAllAsyncRefreshesOAuthAndBoundsConcurrency() async throws {
        let keychain = DirectAPIMockKeychain()
        let expiredClaude = OAuthTokenPayload(
            accessToken: "expired-claude",
            refreshToken: "refresh-claude",
            expiresAt: Date(timeIntervalSince1970: 1000)
        )
        XCTAssertTrue(keychain.saveOAuthToken(expiredClaude, forProvider: "claude"))
        XCTAssertTrue(keychain.saveOAuthToken(
            OAuthTokenPayload(accessToken: "live-codex"),
            forProvider: "codex"
        ))

        let tracker = ConcurrencyTracker()
        let results = await WebSessionQuotaPoller.pollAllAsync(
            keychain: keychain,
            maxConcurrency: 1,
            runner: { request in
                await tracker.enter()
                try await Task.sleep(nanoseconds: 30_000_000)
                await tracker.exit()
                let url = request.url?.absoluteString ?? ""
                if request.httpMethod == "POST" {
                    let tokenJSON = #"{"access_token":"fresh-claude","expires_in":3600}"#
                    return DirectAPIHTTPResponse(statusCode: 200, body: Data(tokenJSON.utf8))
                }
                if url.contains("anthropic") {
                    let json = #"{"five_hour":{"utilization":25},"seven_day":{"utilization":10}}"#
                    return DirectAPIHTTPResponse(statusCode: 200, body: Data(json.utf8))
                }
                let codexJSON = #"{"plan_type":"plus","rate_limit":{"primary_window":{"used_percent":40}}}"#
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(codexJSON.utf8))
            }
        )

        let maxObserved = await tracker.maxObserved
        XCTAssertEqual(maxObserved, 1)
        XCTAssertEqual(results.map(\.provider), ["claude", "codex"])
        XCTAssertEqual(keychain.readOAuthToken(forProvider: "claude")?.accessToken, "fresh-claude")
        XCTAssertEqual(try results[0].result.get().first?.sessionRemainingPercent ?? 0, 75, accuracy: 0.01)
        XCTAssertEqual(try results[1].result.get().first?.sessionRemainingPercent ?? 0, 60, accuracy: 0.01)
    }

    func testTokscaleServiceFetchQuotaUsesAsyncRunnerForDirectAPIAndWebSession() throws {
        let keychain = DirectAPIMockKeychain()
        keychain.saveKey("sk-deepseek-async", account: KeychainStore.providerAccount(for: "deepseek"))
        XCTAssertTrue(keychain.saveOAuthToken(
            OAuthTokenPayload(accessToken: "claude-async-token"),
            forProvider: "claude"
        ))

        let suiteName = "ZMeterTests.AsyncQuota.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = TokscaleService(
            keychain: keychain,
            localConfigURL: URL(filePath: "/tmp/nonexistent-zmeter-config.json"),
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil },
            directAPIAsyncResponseRunner: { request in
                try await Task.sleep(nanoseconds: 10_000_000)
                let url = request.url?.absoluteString ?? ""
                if url.contains("deepseek") {
                    let body = #"{"is_available":true,"balance_infos":[{"currency":"USD","total_balance":"15.00"}]}"#
                    return DirectAPIHTTPResponse(statusCode: 200, body: Data(body.utf8))
                }
                let body = #"{"five_hour":{"utilization":30},"seven_day":{"utilization":20}}"#
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(body.utf8))
            }
        )

        let exp = expectation(description: "fetchQuota completes via async pollers")
        var fetched: Result<QuotaFetchResult, Error>?
        service.fetchQuota { result in
            fetched = result
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5)

        let quotaResult = try XCTUnwrap(fetched).get()
        XCTAssertEqual(Set(quotaResult.quotas.map(\.canonicalKey)), ["claude", "deepseek"])
    }
}
