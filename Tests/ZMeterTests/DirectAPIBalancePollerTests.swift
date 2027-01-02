import Foundation
import XCTest
@testable import ZMeterCore
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

final class DirectAPIMockKeychain: APIKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    func readKey(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[account]
    }

    @discardableResult
    func saveKey(_ value: String, account: String) -> Bool {
        lock.lock()
        storage[account] = value
        lock.unlock()
        return true
    }

    @discardableResult
    func deleteKey(account: String) -> Bool {
        lock.lock()
        storage.removeValue(forKey: account)
        lock.unlock()
        return true
    }
}

final class LockedList<Element>: @unchecked Sendable {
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

final class DirectAPIBalancePollerTests: XCTestCase {
    override func tearDown() {
        DirectAPIBalancePoller.clearOpenRouterRouteCache()
        super.tearDown()
    }

    func testDeepSeekSingleCurrencyPaidAndGrantedParsing() throws {
        let json = """
        {
          "is_available": true,
          "balance_infos": [
            {
              "currency": "USD",
              "total_balance": "12.40",
              "granted_balance": "2.00",
              "topped_up_balance": "10.40"
            }
          ]
        }
        """
        let quota = try DirectAPIBalancePoller.parseDeepSeekBalance(data: Data(json.utf8))
        XCTAssertEqual(quota.provider, "DeepSeek")
        XCTAssertEqual(quota.canonicalKey, "deepseek")
        XCTAssertEqual(quota.metrics.count, 3)
        XCTAssertEqual(quota.metrics[0].label, "Balance")
        XCTAssertEqual(quota.metrics[0].remainingLabel, "$12.40")
        XCTAssertNil(quota.metrics[0].remainingPercent)
        XCTAssertEqual(quota.metrics[1].label, "Paid")
        XCTAssertEqual(quota.metrics[1].remainingLabel, "$10.40")
        XCTAssertEqual(quota.metrics[2].label, "Granted")
        XCTAssertEqual(quota.metrics[2].remainingLabel, "$2.00")
    }

    func testDeepSeekMultiCurrencyParsingUSDAndCNY() throws {
        let json = """
        {
          "is_available": true,
          "balance_infos": [
            {
              "currency": "CNY",
              "total_balance": "48.20",
              "granted_balance": "10.00",
              "topped_up_balance": "38.20"
            },
            {
              "currency": "USD",
              "total_balance": 12.4,
              "granted_balance": 0,
              "topped_up_balance": 12.4
            }
          ]
        }
        """
        let quota = try DirectAPIBalancePoller.parseDeepSeekBalance(data: Data(json.utf8))
        XCTAssertEqual(quota.canonicalKey, "deepseek")
        XCTAssertEqual(quota.metrics.count, 2)
        XCTAssertEqual(quota.metrics[0].label, "CNY")
        XCTAssertEqual(quota.metrics[0].remainingLabel, "¥48.20")
        XCTAssertEqual(quota.metrics[1].label, "USD")
        XCTAssertEqual(quota.metrics[1].remainingLabel, "$12.40")
    }

    func testOpenRouterCreditsMinusUsageParsing() throws {
        let json = """
        {
          "data": {
            "total_credits": 25.0,
            "total_usage": 12.6
          }
        }
        """
        let quota = try DirectAPIBalancePoller.parseOpenRouterCredits(data: Data(json.utf8))
        XCTAssertEqual(quota.provider, "OpenRouter")
        XCTAssertEqual(quota.canonicalKey, "openrouter")
        XCTAssertEqual(quota.metrics.count, 1)
        XCTAssertEqual(quota.metrics[0].label, "Balance")
        XCTAssertEqual(quota.metrics[0].remainingLabel, "$12.40")
        let pct = try XCTUnwrap(quota.metrics[0].remainingPercent)
        XCTAssertEqual(pct, 49.6, accuracy: 0.01)
    }

    func testOpenRouterFallsBackToAuthKeyOn403AndParsesLimit() throws {
        let requestedURLs = LockedList<String>()
        let quota = try DirectAPIBalancePoller.fetchBalance(
            for: "openrouter",
            apiKey: "sk-or-test-key-12345",
            runner: { request in
                let urlString = request.url?.absoluteString ?? ""
                requestedURLs.append(urlString)
                if urlString.hasSuffix("/credits") {
                    return DirectAPIHTTPResponse(statusCode: 403, body: Data("{\"error\":\"forbidden\"}".utf8))
                }
                let body = """
                {
                  "data": {
                    "label": "sk-or-v1-secret",
                    "usage": 3.5,
                    "limit": 10.0,
                    "limit_remaining": 6.5,
                    "is_free_tier": false
                  }
                }
                """
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(body.utf8))
            }
        )
        XCTAssertEqual(requestedURLs.snapshot(), [
            "https://openrouter.ai/api/v1/credits",
            "https://openrouter.ai/api/v1/auth/key"
        ])
        XCTAssertEqual(quota.canonicalKey, "openrouter")
        XCTAssertEqual(quota.metrics.first?.label, "Balance")
        XCTAssertEqual(quota.metrics.first?.remainingLabel, "$6.50")
        let pct = try XCTUnwrap(quota.metrics.first?.remainingPercent)
        XCTAssertEqual(pct, 65.0, accuracy: 0.01)
    }

    func testOpenRouterAuthKeyUnlimitedUsageOnly() throws {
        let body = """
        {
          "data": {
            "usage": 4.25,
            "limit": null,
            "limit_remaining": null,
            "is_free_tier": false
          }
        }
        """
        let quota = try DirectAPIBalancePoller.parseOpenRouterAuthKey(data: Data(body.utf8))
        XCTAssertEqual(quota.metrics.first?.label, "Used")
        XCTAssertEqual(quota.metrics.first?.remainingLabel, "$4.25")
        XCTAssertNil(quota.metrics.first?.remainingPercent)
    }

    func testProviderConnectionProbeConnectedWithQuotaAndModelsOnly() throws {
        let dsEndpoint = try XCTUnwrap(ProviderConnectionProbe.endpoint(for: "deepseek"))
        let dsResult = ProviderConnectionProbe.probe(
            endpoint: dsEndpoint,
            apiKey: "ds-live-key-999",
            source: .keychain,
            runner: { _ in
                let json = """
                {"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"48.20"}]}
                """
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(json.utf8))
            }
        )
        let dsProbe = try dsResult.get()
        XCTAssertEqual(dsProbe.status, .connectedWithQuota)
        XCTAssertEqual(dsProbe.quotas.first?.metrics.first?.remainingLabel, "¥48.20")

        let orEndpoint = try XCTUnwrap(ProviderConnectionProbe.endpoint(for: "openrouter"))
        let orResult = ProviderConnectionProbe.probe(
            endpoint: orEndpoint,
            apiKey: "or-live-key-999",
            source: .environment,
            runner: { _ in
                let json = """
                {"data":{"total_credits":20.0,"total_usage":7.6}}
                """
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(json.utf8))
            }
        )
        let orProbe = try orResult.get()
        XCTAssertEqual(orProbe.status, .connectedWithQuota)
        XCTAssertEqual(orProbe.quotas.first?.metrics.first?.remainingLabel, "$12.40")

        let mistralEndpoint = try XCTUnwrap(ProviderConnectionProbe.endpoint(for: "mistral"))
        let mistralResult = ProviderConnectionProbe.probe(
            endpoint: mistralEndpoint,
            apiKey: "mistral-key-999",
            source: .keychain,
            runner: { _ in DirectAPIHTTPResponse(statusCode: 200, body: Data("{\"data\":[]}".utf8)) }
        )
        let mistralProbe = try mistralResult.get()
        XCTAssertEqual(mistralProbe.status, .connectedWithoutQuota)
        XCTAssertTrue(mistralProbe.quotas.isEmpty)
    }
}

extension DirectAPIBalancePollerTests {
    func testProviderConnectionProbeMaps401And403ToAuthFailure() throws {
        let dsEndpoint = try XCTUnwrap(ProviderConnectionProbe.endpoint(for: "deepseek"))
        for statusCode in [401, 403] {
            let authResult = ProviderConnectionProbe.probe(
                endpoint: dsEndpoint,
                apiKey: "bad-secret-key",
                source: .keychain,
                runner: { _ in DirectAPIHTTPResponse(statusCode: statusCode, body: Data()) }
            )
            switch authResult {
            case .success:
                XCTFail("Expected authenticationFailed for HTTP \(statusCode)")
            case let .failure(error):
                XCTAssertEqual(error as? ProviderConnectionTestError, .authenticationFailed(statusCode: statusCode))
            }
        }
    }

    func testAssembleQuotaResultMergesDirectAPIAndSucceedsWithoutTokscale() throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let dsQuota = ProviderQuota(
            provider: "DeepSeek",
            canonicalKey: "deepseek",
            plan: "API",
            sessionRemainingPercent: nil,
            sessionResetsAt: nil,
            weeklyRemainingPercent: nil,
            weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(label: "Balance", remainingPercent: nil, remainingLabel: "$12.40", resetsAt: nil)]
        )
        let tokQuota = ProviderQuota(
            provider: "Claude",
            canonicalKey: "claude",
            plan: "Pro",
            sessionRemainingPercent: 80,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 60,
            weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(label: "5h", remainingPercent: 80, remainingLabel: nil, resetsAt: nil)]
        )

        let mergedResult = TokscaleService.assembleQuotaResult(
            tokscaleResult: .success([tokQuota]),
            ompResult: nil,
            agyResult: nil,
            extensionResults: [],
            directAPIResults: [
                (provider: "deepseek", result: .success([dsQuota])),
                (provider: "openrouter", result: .failure(DirectAPIBalanceError.authenticationFailed(statusCode: 401)))
            ],
            at: now
        )
        let merged = try mergedResult.get()
        XCTAssertEqual(Set(merged.quotas.map(\.canonicalKey)), ["claude", "deepseek"])
        let dsHealth = try XCTUnwrap(merged.sourceHealth.first { $0.source == .directAPI(provider: "deepseek") })
        XCTAssertEqual(dsHealth.status, .healthy)
        let orHealth = try XCTUnwrap(merged.sourceHealth.first { $0.source == .directAPI(provider: "openrouter") })
        XCTAssertEqual(orHealth.status, .failed)
        XCTAssertEqual(orHealth.errorCategory, .authExpired)
        XCTAssertEqual(orHealth.exitCode, 401)

        let noTokscaleResult = TokscaleService.assembleQuotaResult(
            tokscaleResult: .failure(TokscaleError.binaryNotFound),
            ompResult: nil,
            agyResult: nil,
            directAPIResults: [(provider: "deepseek", result: .success([dsQuota]))],
            at: now
        )
        let noTokscale = try noTokscaleResult.get()
        XCTAssertEqual(noTokscale.quotas.map(\.canonicalKey), ["deepseek"])
    }

    func testSecurityGuardrailsRedactionAndQuotaSourceCodable() throws {
        XCTAssertTrue(DirectAPIHTTPTransport.isAllowedRequestURL(URL(string: "https://api.deepseek.com/user/balance")))
        XCTAssertFalse(DirectAPIHTTPTransport.isAllowedRequestURL(URL(string: "http://api.deepseek.com/user/balance")))
        XCTAssertFalse(DirectAPIHTTPTransport.isAllowedRequestURL(URL(string: "https://127.0.0.1/user/balance")))
        XCTAssertFalse(DirectAPIHTTPTransport.isAllowedRequestURL(URL(string: "https://user:pass@api.deepseek.com/x")))

        let secret = "sk-deepseek-super-secret-token-987654"
        let dsEndpoint = try XCTUnwrap(ProviderConnectionProbe.endpoint(for: "deepseek"))
        let errorCases: [(Error, QuotaErrorCategory)] = [
            (DirectAPIBalanceError.responseTooLarge(maxBytes: 1024), .invalidOutput),
            (DirectAPIBalanceError.disallowedRedirect, .executionFailed),
            (DirectAPIBalanceError.malformedResponse("Unexpected token near \(secret)"), .invalidOutput),
            (DirectAPIBalanceError.timedOut, .timeout)
        ]

        for (injectedError, expectedCategory) in errorCases {
            let probeResult = ProviderConnectionProbe.probe(
                endpoint: dsEndpoint,
                apiKey: secret,
                source: .keychain,
                runner: { _ in throw injectedError }
            )
            if case let .failure(error) = probeResult {
                XCTAssertFalse(String(describing: error).contains(secret))
            } else {
                XCTFail("Expected probe failure for \(injectedError)")
            }

            let health = SourceHealth.failed(source: .directAPI(provider: "deepseek"), error: injectedError)
            XCTAssertEqual(health.errorCategory, expectedCategory)
            XCTAssertFalse((health.message ?? "").contains(secret))
        }

        let source = QuotaSource.directAPI(provider: "deepseek")
        XCTAssertEqual(source.rawValue, "direct_api:deepseek")
        XCTAssertEqual(source.displayName(chinese: false), "DeepSeek API")
        XCTAssertNil(source.reauthCommand)
        let encoded = try JSONEncoder().encode(source)
        let decoded = try JSONDecoder().decode(QuotaSource.self, from: encoded)
        XCTAssertEqual(decoded, source)
    }
}
