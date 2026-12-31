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

        let probeSession = ProviderConnectionProbe.makeSessionRequest(
            url: url,
            cookieHeader: "sessionKey=probe-cookie",
            timeout: 7
        )
        XCTAssertFalse(probeSession.httpShouldHandleCookies)
        XCTAssertEqual(probeSession.value(forHTTPHeaderField: "Cookie"), "sessionKey=probe-cookie")

        let probeOAuth = ProviderConnectionProbe.makeOAuthRequest(
            url: url,
            accessToken: "probe-oauth",
            timeout: 7
        )
        XCTAssertFalse(probeOAuth.httpShouldHandleCookies)
        XCTAssertEqual(probeOAuth.value(forHTTPHeaderField: "Authorization"), "Bearer probe-oauth")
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
