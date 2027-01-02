import Foundation
import XCTest
@testable import ZMeterCore

extension DirectAPIBalancePollerTests {
    func testOpenRouterRouteCacheAsyncSkipsCreditsOnSubsequentPolls() async throws {
        let authKeyJSON = #"{"data":{"usage":3.5,"limit":10.0,"limit_remaining":6.5,"is_free_tier":false}}"#

        for fallbackStatus in [400, 403, 404] {
            DirectAPIBalancePoller.clearOpenRouterRouteCache()
            let key = "sk-or-async-\(fallbackStatus)"
            let poll1URLs = LockedList<String>()
            let firstQuota = try await DirectAPIBalancePoller.fetchOpenRouterBalanceAsync(
                apiKey: key,
                timeout: 5,
                runner: { request in
                    let url = request.url?.absoluteString ?? ""
                    poll1URLs.append(url)
                    if url.hasSuffix("/credits") {
                        return DirectAPIHTTPResponse(statusCode: fallbackStatus, body: Data())
                    }
                    return DirectAPIHTTPResponse(statusCode: 200, body: Data(authKeyJSON.utf8))
                }
            )
            XCTAssertEqual(poll1URLs.snapshot(), [
                DirectAPIBalancePoller.openRouterCreditsURLString,
                DirectAPIBalancePoller.openRouterAuthKeyURLString
            ])
            XCTAssertEqual(firstQuota.metrics.first?.remainingLabel, "$6.50")

            let poll2URLs = LockedList<String>()
            let secondQuota = try await DirectAPIBalancePoller.fetchOpenRouterBalanceAsync(
                apiKey: "  \(key)\n",
                timeout: 5,
                runner: { request in
                    let url = request.url?.absoluteString ?? ""
                    poll2URLs.append(url)
                    return DirectAPIHTTPResponse(statusCode: 200, body: Data(authKeyJSON.utf8))
                }
            )
            XCTAssertEqual(poll2URLs.snapshot(), [DirectAPIBalancePoller.openRouterAuthKeyURLString])
            XCTAssertEqual(secondQuota.metrics.first?.remainingLabel, "$6.50")
        }
    }

    func testOpenRouterRouteCacheSyncSkipsCreditsAndSharesCacheWithAsync() async throws {
        DirectAPIBalancePoller.clearOpenRouterRouteCache()
        let authKeyJSON = #"{"data":{"usage":2.0,"limit":10.0,"limit_remaining":8.0,"is_free_tier":false}}"#
        let keyA = "sk-or-shared-key-a"

        let syncPoll1URLs = LockedList<String>()
        let first = try DirectAPIBalancePoller.fetchOpenRouterBalance(
            apiKey: keyA,
            timeout: 5,
            runner: { request in
                let url = request.url?.absoluteString ?? ""
                syncPoll1URLs.append(url)
                if url.hasSuffix("/credits") {
                    return DirectAPIHTTPResponse(statusCode: 403, body: Data())
                }
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(authKeyJSON.utf8))
            }
        )
        XCTAssertEqual(syncPoll1URLs.snapshot().count, 2)
        XCTAssertEqual(first.metrics.first?.remainingLabel, "$8.00")

        let syncPoll2URLs = LockedList<String>()
        _ = try DirectAPIBalancePoller.fetchOpenRouterBalance(
            apiKey: keyA,
            timeout: 5,
            runner: { request in
                syncPoll2URLs.append(request.url?.absoluteString ?? "")
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(authKeyJSON.utf8))
            }
        )
        XCTAssertEqual(syncPoll2URLs.snapshot(), [DirectAPIBalancePoller.openRouterAuthKeyURLString])

        let asyncPollURLs = LockedList<String>()
        _ = try await DirectAPIBalancePoller.fetchOpenRouterBalanceAsync(
            apiKey: keyA,
            timeout: 5,
            runner: { request in
                asyncPollURLs.append(request.url?.absoluteString ?? "")
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(authKeyJSON.utf8))
            }
        )
        XCTAssertEqual(asyncPollURLs.snapshot(), [DirectAPIBalancePoller.openRouterAuthKeyURLString])
    }

    func testOpenRouterRouteCacheIsolatesEntriesPerKey() async throws {
        DirectAPIBalancePoller.clearOpenRouterRouteCache()
        let creditsJSON = #"{"data":{"total_credits":20.0,"total_usage":5.0}}"#
        DirectAPIBalancePoller.storeCachedOpenRouterRoute(.authKey, for: "sk-or-key-a")

        let keyBURLs = LockedList<String>()
        let keyBQuota = try await DirectAPIBalancePoller.fetchOpenRouterBalanceAsync(
            apiKey: "sk-or-key-b",
            timeout: 5,
            runner: { request in
                keyBURLs.append(request.url?.absoluteString ?? "")
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(creditsJSON.utf8))
            }
        )
        XCTAssertEqual(keyBURLs.snapshot(), [DirectAPIBalancePoller.openRouterCreditsURLString])
        XCTAssertEqual(keyBQuota.metrics.first?.remainingLabel, "$15.00")
    }

    func testOpenRouterRouteCacheInvalidatesOnAuthOrRoutingErrorsAndRecovers() async throws {
        let authKeyJSON = #"{"data":{"usage":1.0,"limit":5.0,"limit_remaining":4.0,"is_free_tier":false}}"#
        let creditsJSON = #"{"data":{"total_credits":30.0,"total_usage":10.0}}"#

        for invalidatingStatus in [400, 401, 403, 404] {
            DirectAPIBalancePoller.clearOpenRouterRouteCache()
            let key = "sk-or-invalidate-\(invalidatingStatus)"

            // Seed cache with .authKey via 403 fallback.
            _ = try await DirectAPIBalancePoller.fetchOpenRouterBalanceAsync(
                apiKey: key,
                timeout: 5,
                runner: { request in
                    if request.url?.absoluteString.hasSuffix("/credits") == true {
                        return DirectAPIHTTPResponse(statusCode: 403, body: Data())
                    }
                    return DirectAPIHTTPResponse(statusCode: 200, body: Data(authKeyJSON.utf8))
                }
            )
            XCTAssertEqual(DirectAPIBalancePoller.cachedOpenRouterRoute(for: key), .authKey)

            // Cached /auth/key returns invalidating status -> error thrown and cache cleared.
            do {
                _ = try await DirectAPIBalancePoller.fetchOpenRouterBalanceAsync(
                    apiKey: key,
                    timeout: 5,
                    runner: { _ in DirectAPIHTTPResponse(statusCode: invalidatingStatus, body: Data()) }
                )
                XCTFail("Expected error for HTTP \(invalidatingStatus)")
            } catch let error as DirectAPIBalanceError {
                if invalidatingStatus == 401 || invalidatingStatus == 403 {
                    XCTAssertEqual(error, .authenticationFailed(statusCode: invalidatingStatus))
                } else {
                    XCTAssertEqual(error, .httpStatus(invalidatingStatus))
                }
            }
            XCTAssertNil(DirectAPIBalancePoller.cachedOpenRouterRoute(for: key))

            // Next poll probes /credits again and recovers cleanly.
            let recoveryURLs = LockedList<String>()
            let recovered = try DirectAPIBalancePoller.fetchOpenRouterBalance(
                apiKey: key,
                timeout: 5,
                runner: { request in
                    recoveryURLs.append(request.url?.absoluteString ?? "")
                    return DirectAPIHTTPResponse(statusCode: 200, body: Data(creditsJSON.utf8))
                }
            )
            XCTAssertEqual(recoveryURLs.snapshot(), [DirectAPIBalancePoller.openRouterCreditsURLString])
            XCTAssertEqual(recovered.metrics.first?.remainingLabel, "$20.00")
        }
    }

    func testOpenRouterRouteCachePreservesRouteOnTransient429And500() throws {
        DirectAPIBalancePoller.clearOpenRouterRouteCache()
        let key = "sk-or-transient-key"
        DirectAPIBalancePoller.storeCachedOpenRouterRoute(.authKey, for: key)

        do {
            _ = try DirectAPIBalancePoller.fetchOpenRouterBalance(
                apiKey: key,
                timeout: 5,
                runner: { _ in DirectAPIHTTPResponse(statusCode: 429, body: Data(), retryAfter: 12) }
            )
            XCTFail("Expected rateLimited error")
        } catch let error as DirectAPIBalanceError {
            XCTAssertEqual(error, .rateLimited(retryAfter: 12))
        }
        XCTAssertEqual(DirectAPIBalancePoller.cachedOpenRouterRoute(for: key), .authKey)

        do {
            _ = try DirectAPIBalancePoller.fetchOpenRouterBalance(
                apiKey: key,
                timeout: 5,
                runner: { _ in DirectAPIHTTPResponse(statusCode: 500, body: Data()) }
            )
            XCTFail("Expected httpStatus(500) error")
        } catch let error as DirectAPIBalanceError {
            XCTAssertEqual(error, .httpStatus(500))
        }
        XCTAssertEqual(DirectAPIBalancePoller.cachedOpenRouterRoute(for: key), .authKey)
    }
}
