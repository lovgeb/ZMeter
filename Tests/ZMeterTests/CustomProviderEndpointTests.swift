import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private final class CustomEndpointMockKeychain: APIKeyStoring {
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

private final class CapturedRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []

    func append(_ request: URLRequest) {
        lock.lock()
        requests.append(request)
        lock.unlock()
    }

    func snapshot() -> [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }
}

final class CustomProviderEndpointTests: XCTestCase {
    // MARK: - Model & Persistence

    func testLegacyKeyOnlyCustomProviderEntryDecodesWithNilEndpoint() throws {
        let json = #"{"key":"my-gateway","displayName":"My Gateway"}"#
        let decoded = try JSONDecoder().decode(CustomProviderEntry.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.key, "my-gateway")
        XCTAssertEqual(decoded.displayName, "My Gateway")
        XCTAssertNil(decoded.endpoint)
    }

    func testCustomProviderEndpointConfigRoundTripAndNoSecretPersisted() throws {
        let config = CustomProviderEndpointConfig(
            urlString: "https://gateway.example.com/v1/credits",
            authHeaderName: "X-API-Key",
            authHeaderPrefix: "",
            remainingPath: "data.remaining_usd",
            limitPath: "data.limit_usd",
            usedPath: nil,
            currencyCode: "USD",
            currencyPath: nil,
            allowLoopbackHTTP: false
        )
        let entry = CustomProviderEntry(key: "my-gateway", displayName: "My Gateway", endpoint: config)
        let data = try JSONEncoder().encode(entry)
        let encodedText = String(bytes: data, encoding: .utf8) ?? ""
        XCTAssertFalse(encodedText.localizedCaseInsensitiveContains("apiKey"))
        XCTAssertFalse(encodedText.localizedCaseInsensitiveContains("secret"))

        let decoded = try JSONDecoder().decode(CustomProviderEntry.self, from: data)
        XCTAssertEqual(decoded, entry)
        XCTAssertTrue(decoded.endpoint?.isConfigured == true)
    }

    func testHeaderNameAndPrefixSanitizationBlocksCRLFInjection() {
        let sanitized = CustomProviderEndpointConfig(
            urlString: "https://gateway.example.com/v1/credits",
            authHeaderName: "X-Bad\r\nInjected: yes",
            authHeaderPrefix: "Bearer\r\nEvil",
            remainingPath: "data.remaining"
        )
        XCTAssertEqual(sanitized.authHeaderName, CustomProviderEndpointConfig.defaultAuthHeaderName)
        XCTAssertFalse(sanitized.authHeaderPrefix.contains("\r"))
        XCTAssertFalse(sanitized.authHeaderPrefix.contains("\n"))
    }

    func testQuotaDisplaySettingsUpdateCustomProviderEndpoint() {
        var settings = QuotaDisplaySettings()
        let added = settings.addCustomProvider(displayName: "My Gateway")
        XCTAssertNotNil(added)
        let key = added?.key ?? ""

        let endpoint = CustomProviderEndpointConfig(
            urlString: "https://gateway.example.com/v1/credits",
            remainingPath: "data.remaining_usd",
            limitPath: "data.limit_usd"
        )
        settings.updateCustomProviderEndpoint(endpoint, forKey: key)
        XCTAssertEqual(settings.customProviders.first(where: { $0.key == key })?.endpoint, endpoint)

        settings.updateCustomProviderEndpoint(nil, forKey: key)
        XCTAssertNil(settings.customProviders.first(where: { $0.key == key })?.endpoint)
    }

    // MARK: - Dot-Path JSON Extractor

    func testExtractorParsesRemainingAndLimitWithPercentage() throws {
        let json = """
        {"data":{"remaining_usd":42.5,"limit_usd":50.0}}
        """
        let entry = CustomProviderEntry(key: "my-gateway", displayName: "My Gateway")
        let endpoint = CustomProviderEndpointConfig(
            urlString: "https://gateway.example.com/v1/credits",
            remainingPath: "data.remaining_usd",
            limitPath: "data.limit_usd",
            currencyCode: "USD"
        )

        let quota = try CustomEndpointJSONExtractor.parseQuota(
            data: Data(json.utf8),
            entry: entry,
            endpoint: endpoint
        )
        XCTAssertEqual(quota.canonicalKey, "my-gateway")
        XCTAssertEqual(quota.provider, "My Gateway")
        XCTAssertEqual(quota.metrics.count, 1)
        XCTAssertEqual(quota.metrics[0].label, "Balance")
        XCTAssertEqual(quota.metrics[0].remainingLabel, "$42.50")
        XCTAssertEqual(quota.metrics[0].remainingPercent ?? -1, 85.0, accuracy: 0.01)
    }

    func testExtractorSupportsArrayIndicesAndNumericStrings() throws {
        let json = """
        {"balances":[{"currency":"EUR","remaining":"18.25","limit":"25.00"}]}
        """
        let entry = CustomProviderEntry(key: "eu-gw", displayName: "EU Gateway")
        let endpoint = CustomProviderEndpointConfig(
            urlString: "https://eu.example.com/v1/balance",
            remainingPath: "balances[0].remaining",
            limitPath: "balances.0.limit",
            currencyCode: nil,
            currencyPath: "balances[0].currency"
        )

        let quota = try CustomEndpointJSONExtractor.parseQuota(
            data: Data(json.utf8),
            entry: entry,
            endpoint: endpoint
        )
        XCTAssertEqual(quota.metrics[0].remainingLabel, "€18.25")
        XCTAssertEqual(quota.metrics[0].remainingPercent ?? -1, 73.0, accuracy: 0.01)
    }

    func testExtractorDerivesRemainingFromLimitMinusUsed() throws {
        let json = """
        {"info":{"max_budget":100.0,"spend":25.0}}
        """
        let entry = CustomProviderEntry(key: "litellm", displayName: "LiteLLM")
        let endpoint = CustomProviderEndpointConfig(
            urlString: "https://litellm.example.com/key/info",
            limitPath: "info.max_budget",
            usedPath: "info.spend",
            currencyCode: "USD"
        )

        let quota = try CustomEndpointJSONExtractor.parseQuota(
            data: Data(json.utf8),
            entry: entry,
            endpoint: endpoint
        )
        XCTAssertEqual(quota.metrics[0].remainingLabel, "$75.00")
        XCTAssertEqual(quota.metrics[0].remainingPercent ?? -1, 75.0, accuracy: 0.01)
    }

    func testExtractorRejectsBooleansAndEnforcesPathBounds() throws {
        let boolJSON = #"{"data":{"remaining":true}}"#
        XCTAssertNil(try CustomEndpointJSONExtractor.extractNumber(at: "data.remaining", from: Data(boolJSON.utf8)))

        let deepPath = Array(repeating: "a", count: CustomEndpointJSONExtractor.maxPathDepth + 1).joined(separator: ".")
        XCTAssertNil(CustomEndpointJSONExtractor.parsePath(deepPath))

        let hugeIndexPath = "items[\(CustomEndpointJSONExtractor.maxArrayIndex + 1)].balance"
        XCTAssertNil(CustomEndpointJSONExtractor.parsePath(hugeIndexPath))

        let longPath = String(repeating: "x", count: CustomEndpointJSONExtractor.maxPathLength + 1)
        XCTAssertNil(CustomEndpointJSONExtractor.parsePath(longPath))
    }

    // MARK: - Transport & Loopback Security

    func testTransportEnforcesHTTPSAndStrictLoopbackOptIn() throws {
        let httpsURL = try XCTUnwrap(URL(string: "https://gateway.example.com/v1/credits"))
        XCTAssertTrue(DirectAPIHTTPTransport.isAllowedRequestURL(httpsURL, allowLoopbackHTTP: false))
        XCTAssertTrue(DirectAPIHTTPTransport.isAllowedRequestURL(httpsURL, allowLoopbackHTTP: true))

        let plainHTTP = try XCTUnwrap(URL(string: "http://gateway.example.com/v1/credits"))
        XCTAssertFalse(DirectAPIHTTPTransport.isAllowedRequestURL(plainHTTP, allowLoopbackHTTP: false))
        XCTAssertFalse(DirectAPIHTTPTransport.isAllowedRequestURL(plainHTTP, allowLoopbackHTTP: true))

        let localhostHTTP = try XCTUnwrap(URL(string: "http://localhost:8080/v1/credits"))
        XCTAssertFalse(DirectAPIHTTPTransport.isAllowedRequestURL(localhostHTTP, allowLoopbackHTTP: false))
        XCTAssertTrue(DirectAPIHTTPTransport.isAllowedRequestURL(localhostHTTP, allowLoopbackHTTP: true))

        let ipv4LoopbackHTTP = try XCTUnwrap(URL(string: "http://127.0.0.1:4000/key/info"))
        XCTAssertFalse(DirectAPIHTTPTransport.isAllowedRequestURL(ipv4LoopbackHTTP, allowLoopbackHTTP: false))
        XCTAssertTrue(DirectAPIHTTPTransport.isAllowedRequestURL(ipv4LoopbackHTTP, allowLoopbackHTTP: true))

        let blockedPrivateURLs = [
            "http://10.0.0.1/credits",
            "http://192.168.1.10/credits",
            "http://172.16.0.5/credits",
            "http://169.254.169.254/latest/meta-data",
            "http://0.0.0.0/credits",
            "http://127.0.0.2/credits"
        ]
        for raw in blockedPrivateURLs {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertFalse(
                DirectAPIHTTPTransport.isAllowedRequestURL(url, allowLoopbackHTTP: true),
                "Expected \(raw) to be rejected even with allowLoopbackHTTP enabled"
            )
        }
    }
}

extension CustomProviderEndpointTests {
    // MARK: - Poller & Service Integration

    func testPollAllPollsCustomProviderWithCustomAuthHeaderAndSkipsPaused() throws {
        let keychain = CustomEndpointMockKeychain()
        let activeSecret = "sk-custom-active-secret-9999"
        let pausedSecret = "sk-custom-paused-secret-8888"
        keychain.saveKey(activeSecret, account: KeychainStore.providerAccount(for: "my-gateway"))
        keychain.saveKey(pausedSecret, account: KeychainStore.providerAccount(for: "paused-gw"))

        let activeEntry = CustomProviderEntry(
            key: "my-gateway",
            displayName: "My Gateway",
            endpoint: CustomProviderEndpointConfig(
                urlString: "https://gateway.example.com/v1/credits",
                authHeaderName: "X-API-Key",
                authHeaderPrefix: "",
                remainingPath: "data.remaining_usd",
                limitPath: "data.limit_usd"
            )
        )
        let pausedEntry = CustomProviderEntry(
            key: "paused-gw",
            displayName: "Paused Gateway",
            endpoint: CustomProviderEndpointConfig(
                urlString: "https://paused.example.com/v1/credits",
                remainingPath: "data.remaining_usd"
            )
        )
        let keyOnlyEntry = CustomProviderEntry(key: "key-only", displayName: "Key Only", endpoint: nil)

        let captured = CapturedRequestBox()
        let results = DirectAPIBalancePoller.pollAll(
            keychain: keychain,
            environment: [:],
            localConfigURL: URL(filePath: "/tmp/nonexistent-zcode.json"),
            pausedProviderKeys: ["paused-gw"],
            customProviders: [activeEntry, pausedEntry, keyOnlyEntry],
            runner: { request in
                captured.append(request)
                let body = #"{"data":{"remaining_usd":42.5,"limit_usd":50.0}}"#
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(body.utf8))
            }
        )

        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].provider, "my-gateway")
        let quotas = try results[0].result.get()
        XCTAssertEqual(quotas.first?.metrics.first?.remainingLabel, "$42.50")

        let requests = captured.snapshot()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "X-API-Key"), activeSecret)
        XCTAssertNil(requests[0].value(forHTTPHeaderField: "Authorization"))
        XCTAssertFalse(ZMeterLogger.redact("Error with \(activeSecret)").contains(activeSecret))
    }

    func testPollAllAsyncHandlesUnauthorizedCustomEndpointError() async {
        let keychain = CustomEndpointMockKeychain()
        keychain.saveKey("sk-invalid-custom-1234", account: KeychainStore.providerAccount(for: "my-gateway"))

        let entry = CustomProviderEntry(
            key: "my-gateway",
            displayName: "My Gateway",
            endpoint: CustomProviderEndpointConfig(
                urlString: "https://gateway.example.com/v1/credits",
                remainingPath: "data.remaining_usd"
            )
        )

        let results = await DirectAPIBalancePoller.pollAllAsync(
            keychain: keychain,
            environment: [:],
            localConfigURL: URL(filePath: "/tmp/nonexistent-zcode.json"),
            customProviders: [entry],
            runner: { _ in
                DirectAPIHTTPResponse(statusCode: 401, body: Data(#"{"error":"unauthorized"}"#.utf8))
            }
        )

        XCTAssertEqual(results.count, 1)
        if case let .failure(error) = results[0].result {
            XCTAssertEqual(error as? DirectAPIBalanceError, .authenticationFailed(statusCode: 401))
        } else {
            XCTFail("Expected unauthorized failure")
        }
    }

    @MainActor
    func testTokscaleServiceDraftProbeReturnsLiveCustomQuota() async throws {
        let keychain = CustomEndpointMockKeychain()
        let service = TokscaleService(
            keychain: keychain,
            localConfigURL: URL(filePath: "/tmp/nonexistent-zcode.json"),
            environmentProvider: { [:] },
            directAPIResponseRunner: { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-draft-test-0001")
                let body = #"{"data":{"remaining_usd":42.5,"limit_usd":50.0}}"#
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(body.utf8))
            }
        )

        let endpoint = CustomProviderEndpointConfig(
            urlString: "https://gateway.example.com/v1/credits",
            remainingPath: "data.remaining_usd",
            limitPath: "data.limit_usd"
        )
        let probe = try await service.runDraftProviderConnectionProbeAsync(
            providerKey: "my-gateway",
            rawOverrideKey: "sk-draft-test-0001",
            customEndpoint: endpoint,
            customDisplayName: "My Gateway"
        ).get()
        XCTAssertEqual(probe.status, .connectedWithQuota)
        XCTAssertEqual(probe.quotas.first?.provider, "My Gateway")
        XCTAssertEqual(
            Store.verifiedBalanceSummary(for: probe, chinese: false),
            "Verified: Balance $42.50 (85% left)"
        )
    }

    // MARK: - Localization

    func testCustomEndpointLocalizationStringsHaveChineseTranslations() {
        let keys = [
            "OpenRouter / Credits JSON",
            "OpenAI / Usage & Billing",
            "Anthropic / Admin Limits",
            "LiteLLM / Key Info",
            "Custom JSON Path",
            "Quota Endpoint",
            "Preset",
            "Endpoint URL",
            "Auth Header",
            "Remaining Path",
            "Limit Path",
            "Used Path (optional)",
            "Allow local HTTP (localhost / 127.0.0.1)",
            "Invalid HTTPS endpoint URL",
            "Disallowed HTTP redirect"
        ]
        for key in keys {
            let localized = L(key, chinese: true)
            XCTAssertFalse(localized.isEmpty, "Missing Chinese translation for \(key)")
            XCTAssertNotEqual(localized, key, "Expected Chinese translation distinct from English for \(key)")
        }
    }
}
