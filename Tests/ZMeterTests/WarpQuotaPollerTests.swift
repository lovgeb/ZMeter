import Foundation
import XCTest
@testable import ZMeterCore
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

final class WarpQuotaPollerTests: XCTestCase {
    func testWarpCatalogAndRuntimeCapabilityAreLiveQuota() {
        let entry = ProviderCatalog.entry(for: "warp")
        XCTAssertNotNil(entry)
        XCTAssertTrue(entry?.isBuiltInCredentialProvider == true)
        XCTAssertEqual(entry?.displayName(chinese: false), "Warp")
        XCTAssertEqual(
            ProviderCredentialRegistry.runtimeCapability(for: "warp"),
            .liveQuota(envVars: ["WARP_API_KEY"])
        )
        XCTAssertEqual(
            ProviderCredentialRegistry.runtimeCapability(for: "warp").badgeLabel(source: .keychain, chinese: false),
            "Live Quota + Keychain"
        )
        XCTAssertTrue(DirectAPIBalancePoller.supports(providerKey: "warp"))
        XCTAssertNotNil(ProviderConnectionProbe.endpoint(for: "warp"))
    }

    func testWarpGraphQLParsingMonthlyAddOnAndExpiredGrants() throws {
        let now = try XCTUnwrap(QuotaParser.parseDate("2026-04-20T00:00:00Z"))
        let json = """
        {
          "data": {
            "user": {
              "__typename": "UserOutput",
              "user": {
                "planName": "Turbo",
                "requestLimitInfo": {
                  "isUnlimited": false,
                  "nextRefreshTime": "2026-05-01T00:00:00Z",
                  "requestLimit": 2500,
                  "requestsUsedSinceLastRefresh": 950
                },
                "bonusGrants": [
                  {
                    "requestCreditsGranted": 500,
                    "requestCreditsRemaining": 250,
                    "expiration": "2026-06-01T00:00:00Z"
                  },
                  {
                    "requestCreditsGranted": 300,
                    "requestCreditsRemaining": 100,
                    "expiration": "2026-04-01T00:00:00Z"
                  }
                ],
                "workspaces": [
                  {
                    "bonusGrantsInfo": {
                      "grants": [
                        {
                          "requestCreditsGranted": 200,
                          "requestCreditsRemaining": 150,
                          "expiration": "2026-05-15T00:00:00Z"
                        }
                      ]
                    }
                  }
                ]
              }
            }
          }
        }
        """

        let quota = try DirectAPIBalancePoller.parseWarpQuota(data: Data(json.utf8), now: now)
        XCTAssertEqual(quota.canonicalKey, "warp")
        XCTAssertEqual(quota.provider, "Warp")
        XCTAssertEqual(quota.plan, "Turbo")
        XCTAssertEqual(quota.metrics.count, 2)

        XCTAssertEqual(quota.metrics[0].label, "Monthly")
        XCTAssertEqual(quota.metrics[0].remainingPercent ?? 0, 62.0, accuracy: 0.01)
        XCTAssertEqual(quota.metrics[0].remainingLabel, "1,550 / 2,500 credits")
        XCTAssertEqual(quota.metrics[0].resetsAt, QuotaParser.parseDate("2026-05-01T00:00:00Z"))

        XCTAssertEqual(quota.metrics[1].label, "Add-on")
        XCTAssertNil(quota.metrics[1].remainingPercent)
        XCTAssertEqual(quota.metrics[1].remainingLabel, "400 credits")
        XCTAssertEqual(quota.metrics[1].resetsAt, QuotaParser.parseDate("2026-05-15T00:00:00Z"))
    }

    func testWarpGraphQLParsingUnlimitedAndMalformedPayloads() throws {
        let unlimitedJSON = """
        {
          "data": {
            "user": {
              "user": {
                "requestLimitInfo": {
                  "isUnlimited": true,
                  "nextRefreshTime": "2026-05-01T00:00:00Z",
                  "requestLimit": 0,
                  "requestsUsedSinceLastRefresh": 120
                }
              }
            }
          }
        }
        """
        let quota = try DirectAPIBalancePoller.parseWarpQuota(data: Data(unlimitedJSON.utf8))
        XCTAssertEqual(quota.plan, "Unlimited")
        XCTAssertEqual(quota.metrics.count, 1)
        XCTAssertEqual(quota.metrics[0].remainingPercent ?? 0, 100.0, accuracy: 0.01)
        XCTAssertEqual(quota.metrics[0].remainingLabel, "Unlimited")

        let authErrorJSON = """
        { "errors": [{ "message": "Unauthenticated request" }] }
        """
        XCTAssertThrowsError(try DirectAPIBalancePoller.parseWarpQuota(data: Data(authErrorJSON.utf8))) { error in
            XCTAssertEqual(error as? DirectAPIBalanceError, .authenticationFailed(statusCode: 401))
        }

        for badJSON in ["not-json", "{}", "{\"data\":{}}"] {
            XCTAssertThrowsError(try DirectAPIBalancePoller.parseWarpQuota(data: Data(badJSON.utf8))) { error in
                guard case .malformedResponse = error as? DirectAPIBalanceError else {
                    XCTFail("Expected malformedResponse for \(badJSON), got \(error)")
                    return
                }
            }
        }
    }

    func testWarpFetchSendsGraphQLPostAndMapsAuthAndRateLimitErrors() throws {
        let capturedRequests = LockedList<URLRequest>()
        let body = """
        {
          "data": {
            "user": {
              "user": {
                "requestLimitInfo": {
                  "isUnlimited": false,
                  "nextRefreshTime": "2026-05-01T00:00:00Z",
                  "requestLimit": 1000,
                  "requestsUsedSinceLastRefresh": 250
                }
              }
            }
          }
        }
        """
        let token = "wk-warp-test-secret-4a9f"
        let quota = try DirectAPIBalancePoller.fetchBalance(
            for: "warp",
            apiKey: token,
            runner: { request in
                capturedRequests.append(request)
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(body.utf8))
            }
        )
        XCTAssertEqual(quota.canonicalKey, "warp")
        XCTAssertFalse(ZMeterLogger.redact("Authorization: Bearer \(token)").contains(token))

        let request = try XCTUnwrap(capturedRequests.snapshot().first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, DirectAPIBalancePoller.warpGraphQLURLString)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertFalse(request.httpShouldHandleCookies)

        for statusCode in [401, 403] {
            XCTAssertThrowsError(try DirectAPIBalancePoller.fetchBalance(
                for: "warp",
                apiKey: token,
                runner: { _ in DirectAPIHTTPResponse(statusCode: statusCode, body: Data()) }
            )) { error in
                let categorized = DirectAPIBalancePoller.categorizeError(error)
                XCTAssertEqual(categorized?.category, .authExpired)
                XCTAssertEqual(categorized?.exitCode, Int32(statusCode))
            }
        }

        XCTAssertThrowsError(try DirectAPIBalancePoller.fetchBalance(
            for: "warp",
            apiKey: token,
            runner: { _ in DirectAPIHTTPResponse(statusCode: 429, body: Data(), retryAfter: 45) }
        )) { error in
            let categorized = DirectAPIBalancePoller.categorizeError(error)
            XCTAssertEqual(categorized?.category, .rateLimited)
            XCTAssertEqual(categorized?.exitCode, 429)
        }
    }

    func testTokscaleServiceProbesWarpNativelyWithoutTokscaleCLI() throws {
        let missingConfig = FileManager.default.temporaryDirectory
            .appending(component: "warp-probe-\(UUID().uuidString).json")
        let warpJSON = """
        {
          "data": {
            "user": {
              "user": {
                "requestLimitInfo": {
                  "isUnlimited": false,
                  "nextRefreshTime": "2026-05-01T00:00:00Z",
                  "requestLimit": 2500,
                  "requestsUsedSinceLastRefresh": 950
                }
              }
            }
          }
        }
        """
        let keychain = DirectAPIMockKeychain()
        XCTAssertTrue(keychain.saveKey("wk-keychain-probe-9999", account: KeychainStore.providerAccount(for: "warp")))

        let service = TokscaleService(
            keychain: keychain,
            localConfigURL: missingConfig,
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil },
            isExecutableFile: { _ in false },
            commandRunner: { _, _, _, _ in
                XCTFail("Native Warp probe must not invoke tokscale CLI")
                throw TokscaleError.binaryNotFound
            },
            directAPIResponseRunner: { request in
                XCTAssertEqual(request.url?.absoluteString, DirectAPIBalancePoller.warpGraphQLURLString)
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(warpJSON.utf8))
            }
        )

        let done = expectation(description: "warp probe completes")
        var probeResult: Result<ProviderConnectionProbeResult, Error>?
        service.testProviderConnection(forProvider: "warp", authMode: .apiKey) { result in
            probeResult = result
            done.fulfill()
        }
        wait(for: [done], timeout: 5)

        let probe = try XCTUnwrap(probeResult).get()
        XCTAssertEqual(probe.providerKey, "warp")
        XCTAssertEqual(probe.source, .keychain)
        XCTAssertEqual(probe.status, .connectedWithQuota)
        XCTAssertEqual(probe.quotas.first?.canonicalKey, "warp")
    }
}
