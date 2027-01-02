import Foundation
import Security
import XCTest
@testable import ZMeterCore
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

private final class SpyAPIKeyStore: APIKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]
    private(set) var readCount = 0
    private(set) var saveCount = 0

    func readKey(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        readCount += 1
        return storage[account]
    }

    @discardableResult
    func saveKey(_ value: String, account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        saveCount += 1
        storage[account] = value
        return true
    }

    @discardableResult
    func deleteKey(account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: account)
        return true
    }

    func snapshotCounts() -> (reads: Int, saves: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (readCount, saveCount)
    }
}

final class AmpZedDroidQuotaPollerTests: XCTestCase {
    func testAmpZedDroidPromotedToBuiltInLiveQuotaProviders() {
        for key in ["amp", "droid", "zed"] {
            let entry = ProviderCatalog.entry(for: key)
            XCTAssertNotNil(entry, "Expected catalog entry for \(key)")
            XCTAssertTrue(entry?.isBuiltInCredentialProvider == true, "Expected \(key) to be built-in")
            XCTAssertTrue(DirectAPIBalancePoller.supports(providerKey: key))
            XCTAssertTrue(ProviderConnectionProbe.supportsConnectionProbe(for: key))
            if case .liveQuota = ProviderCredentialRegistry.runtimeCapability(for: key) {
                // Expected
            } else {
                XCTFail("Expected .liveQuota runtime capability for \(key)")
            }
        }

        XCTAssertEqual(ProviderCatalog.normalizeProviderKey("factory"), "droid")
        XCTAssertEqual(QuotaParser.canonicalKey(for: "factory"), "droid")
        XCTAssertEqual(QuotaParser.displayName(forProvider: "droid"), "Factory Droid")
        XCTAssertEqual(QuotaParser.displayName(forProvider: "zed"), "Zed")
        if case let .liveQuota(envVars) = ProviderCredentialRegistry.runtimeCapability(for: "factory") {
            XCTAssertEqual(envVars, ["FACTORY_API_KEY"])
        } else {
            XCTFail("Expected .liveQuota runtime capability for factory alias")
        }
    }

    func testAmpUsageParserParsesCLITextWithANSIAndResets() throws {
        let output = """
        \u{001B}[1mAmp Usage\u{001B}[0m
        Amp Free: $6.80 / $10.00 remaining (replenishes +$0.42/hour, resets in 14d)
        Agent: 85% left
        Orb: 40 / 100 remaining
        Paid credits: $12.40 remaining
        """
        let quota = try AmpUsageParser.parseText(output)
        XCTAssertEqual(quota.provider, "Amp")
        XCTAssertEqual(quota.canonicalKey, "amp")
        XCTAssertEqual(quota.metrics.count, 4)

        XCTAssertEqual(quota.metrics[0].label, "Amp Free")
        XCTAssertEqual(quota.metrics[0].remainingPercent, 68)
        XCTAssertEqual(quota.metrics[0].remainingLabel, "$6.80 / $10.00")
        XCTAssertNotNil(quota.metrics[0].resetsAt)

        XCTAssertEqual(quota.metrics[1].label, "Agent")
        XCTAssertEqual(quota.metrics[1].remainingPercent, 85)

        XCTAssertEqual(quota.metrics[2].label, "Orb")
        XCTAssertEqual(quota.metrics[2].remainingPercent, 40)
        XCTAssertEqual(quota.metrics[2].remainingLabel, "40 / 100")

        XCTAssertEqual(quota.metrics[3].label, "Credits")
        XCTAssertEqual(quota.metrics[3].remainingLabel, "$12.40")
    }

    func testAmpUsageParserParsesUserDisplayBalanceInfoJSON() throws {
        let json = """
        {
          "result": {
            "displayText": "Amp Free: $6.80/$10.00 remaining (resets in 14d)\\nIndividual credits: $12.40 remaining"
          }
        }
        """
        let quota = try AmpUsageParser.parse(data: Data(json.utf8))
        XCTAssertEqual(quota.canonicalKey, "amp")
        XCTAssertEqual(quota.metrics.count, 2)
        XCTAssertEqual(quota.metrics[0].label, "Amp Free")
        XCTAssertEqual(quota.metrics[0].remainingPercent, 68)
        XCTAssertEqual(quota.metrics[1].label, "Credits")
        XCTAssertEqual(quota.metrics[1].remainingLabel, "$12.40")
    }

    func testAmpLocalSecretsResolutionAndPrecedence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-amp-secrets-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let secretsURL = tempDir.appending(component: "secrets.json")
        let secretsJSON = """
        {
          "apiKey@https://ampcode.com/": "sgamp_user_local_secret_123"
        }
        """
        try Data(secretsJSON.utf8).write(to: secretsURL)

        let keychain = SpyAPIKeyStore()
        XCTAssertTrue(keychain.saveKey("amp_keychain_secret", account: KeychainStore.providerAccount(for: "amp")))

        let missingLocal = tempDir.appending(component: "missing-zcode.json")
        let localResolved = ProviderCredentialRegistry.resolveCredential(
            for: "amp",
            keychain: keychain,
            environment: [:],
            localConfigURL: missingLocal,
            ampSecretsURL: secretsURL
        )
        XCTAssertEqual(localResolved.key, "sgamp_user_local_secret_123")
        XCTAssertEqual(localResolved.source, .localConfig)

        let envResolved = ProviderCredentialRegistry.resolveCredential(
            for: "amp",
            keychain: keychain,
            environment: ["AMP_API_KEY": "amp_env_wins"],
            localConfigURL: missingLocal,
            ampSecretsURL: secretsURL
        )
        XCTAssertEqual(envResolved.key, "amp_env_wins")
        XCTAssertEqual(envResolved.source, .environment)
    }

    func testDirectAPIFetchAmpUsesPostAndParsesBalance() throws {
        let capturedRequests = LockedList<URLRequest>()
        let responseBody = """
        {
          "result": {
            "displayText": "Amp Free: $7.50 / $10.00 remaining"
          }
        }
        """
        let quota = try DirectAPIBalancePoller.fetchBalance(
            for: "amp",
            apiKey: "amp-test-token",
            runner: { request in
                capturedRequests.append(request)
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(responseBody.utf8))
            }
        )
        let request = try XCTUnwrap(capturedRequests.snapshot().first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://ampcode.com/api/internal?userDisplayBalanceInfo")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer amp-test-token")
        XCTAssertEqual(quota.canonicalKey, "amp")
        XCTAssertEqual(quota.metrics.first?.remainingPercent, 75)
    }

    func testFactoryDroidBillingLimitsParsingAndErrorCategorization() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let reset5h = now.addingTimeInterval(2 * 3600 + 15 * 60)
        let isoFormatter = ISO8601DateFormatter()
        let json = """
        {
          "five_hour": {
            "used": 18,
            "limit": 100,
            "resets_at": "\(isoFormatter.string(from: reset5h))"
          },
          "weekly": {
            "used": 36,
            "limit": 100
          },
          "monthly": {
            "remaining": 750,
            "limit": 1000
          },
          "standard": {
            "used": 100,
            "limit": 500
          },
          "premium": {
            "used": 5,
            "limit": 50
          }
        }
        """
        let quota = try DirectAPIBalancePoller.parseFactoryDroidLimits(data: Data(json.utf8))
        XCTAssertEqual(quota.provider, "Factory Droid")
        XCTAssertEqual(quota.canonicalKey, "droid")
        XCTAssertEqual(quota.metrics.count, 5)
        XCTAssertEqual(quota.metrics[0].label, "5h Window")
        XCTAssertEqual(quota.metrics[0].remainingPercent, 82)
        XCTAssertEqual(quota.metrics[0].resetsAt, reset5h)
        XCTAssertEqual(quota.metrics[1].label, "Weekly")
        XCTAssertEqual(quota.metrics[1].remainingPercent, 64)
        XCTAssertEqual(quota.metrics[2].label, "Monthly")
        XCTAssertEqual(quota.metrics[2].remainingPercent, 75)
        XCTAssertEqual(quota.metrics[3].label, "Standard")
        XCTAssertEqual(quota.metrics[3].remainingPercent, 80)
        XCTAssertEqual(quota.metrics[4].label, "Premium")
        XCTAssertEqual(quota.metrics[4].remainingPercent, 90)

        for statusCode in [401, 403, 429] {
            XCTAssertThrowsError(
                try DirectAPIBalancePoller.fetchBalance(
                    for: "factory",
                    apiKey: "fk-test",
                    runner: { _ in
                        DirectAPIHTTPResponse(statusCode: statusCode, body: Data(), retryAfter: 30)
                    }
                )
            ) { error in
                let info = QuotaErrorCategory.categorize(error)
                if statusCode == 429 {
                    XCTAssertEqual(info.category, .rateLimited)
                } else {
                    XCTAssertEqual(info.category, .authExpired)
                }
            }
        }
    }

    func testZedUsersMeParsingAuthHeaderAndErrorCategorization() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let resetDate = now.addingTimeInterval(9 * 86_400 + 3600)
        let isoFormatter = ISO8601DateFormatter()
        let json = """
        {
          "plan": "zed_pro",
          "current_usage": {
            "edit_predictions": {
              "used": 90,
              "limit": 500
            },
            "billing_period_end": "\(isoFormatter.string(from: resetDate))"
          }
        }
        """
        let quota = try DirectAPIBalancePoller.parseZedUserMe(data: Data(json.utf8))
        XCTAssertEqual(quota.provider, "Zed")
        XCTAssertEqual(quota.canonicalKey, "zed")
        XCTAssertEqual(quota.plan, "Pro Plan")
        XCTAssertEqual(quota.metrics.count, 1)
        XCTAssertEqual(quota.metrics[0].label, "Edit Predictions")
        XCTAssertEqual(quota.metrics[0].remainingPercent, 82)
        XCTAssertEqual(quota.metrics[0].remainingLabel, "410 / 500")
        XCTAssertEqual(quota.metrics[0].resetsAt, resetDate)

        let capturedHeaders = LockedList<String>()
        _ = try DirectAPIBalancePoller.fetchBalance(
            for: "zed",
            apiKey: "12345 zed-secret-token",
            runner: { request in
                if let auth = request.value(forHTTPHeaderField: "Authorization") {
                    capturedHeaders.append(auth)
                }
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(json.utf8))
            }
        )
        XCTAssertEqual(capturedHeaders.snapshot().first, "12345 zed-secret-token")

        _ = try DirectAPIBalancePoller.fetchBalance(
            for: "zed",
            apiKey: "zed-bearer-only",
            runner: { request in
                if let auth = request.value(forHTTPHeaderField: "Authorization") {
                    capturedHeaders.append(auth)
                }
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(json.utf8))
            }
        )
        XCTAssertEqual(capturedHeaders.snapshot().last, "Bearer zed-bearer-only")

        for statusCode in [401, 403, 429] {
            XCTAssertThrowsError(
                try DirectAPIBalancePoller.fetchBalance(
                    for: "zed",
                    apiKey: "zed-token",
                    runner: { _ in
                        DirectAPIHTTPResponse(statusCode: statusCode, body: Data(), retryAfter: 60)
                    }
                )
            ) { error in
                let info = QuotaErrorCategory.categorize(error)
                XCTAssertEqual(info.category, statusCode == 429 ? .rateLimited : .authExpired)
            }
        }
    }

    func testZedKeychainImporterSuccessCancelNotFoundAndDisabledPolicy() {
        let keychain = SpyAPIKeyStore()
        let disabledResult = ZedKeychainImporter.importFromZedKeychain(
            into: keychain,
            isKeychainDisabled: { true },
            queryRunner: { _ in
                XCTFail("Keychain query must not execute when Keychain access is disabled")
                return (errSecItemNotFound, nil)
            }
        )
        XCTAssertEqual(disabledResult, .failure(.keychainDisabled))
        XCTAssertEqual(keychain.snapshotCounts().saves, 0)

        let canceledResult = ZedKeychainImporter.importFromZedKeychain(
            into: keychain,
            isKeychainDisabled: { false },
            queryRunner: { _ in (errSecUserCanceled, nil) }
        )
        XCTAssertEqual(canceledResult, .failure(.userCanceled))

        let notFoundResult = ZedKeychainImporter.importFromZedKeychain(
            into: keychain,
            isKeychainDisabled: { false },
            queryRunner: { _ in (errSecItemNotFound, nil) }
        )
        XCTAssertEqual(notFoundResult, .failure(.notFound))

        let importedResult = ZedKeychainImporter.importFromZedKeychain(
            into: keychain,
            isKeychainDisabled: { false },
            queryRunner: { query in
                let service = query[kSecAttrService as String] as? String
                if service == "https://cloud.zed.dev" {
                    let attrs: [String: Any] = [
                        kSecAttrAccount as String: "98765",
                        kSecValueData as String: Data("zed_imported_token".utf8)
                    ]
                    return (errSecSuccess, attrs)
                }
                return (errSecItemNotFound, nil)
            }
        )
        XCTAssertEqual(importedResult, .success("98765 zed_imported_token"))
        XCTAssertEqual(
            keychain.readKey(account: KeychainStore.providerAccount(for: "zed")),
            "98765 zed_imported_token"
        )
    }

    func testBackgroundPollingWorksWithKeychainDisabledUsingEnvAndAmpSecrets() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-no-keychain-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let secretsURL = tempDir.appending(component: "secrets.json")
        try Data(#"{"apiKey@https://ampcode.com/":"amp-local-only"}"#.utf8).write(to: secretsURL)

        let spyKeychain = SpyAPIKeyStore()
        let results = DirectAPIBalancePoller.pollAll(
            keychain: spyKeychain,
            environment: [
                "FACTORY_API_KEY": "factory-env-only",
                "ZED_AUTH_TOKEN": "zed-env-only"
            ],
            localConfigURL: tempDir.appending(component: "missing.json"),
            ampSecretsURL: secretsURL,
            runner: { request in
                let url = request.url?.absoluteString ?? ""
                if url.contains("ampcode.com") {
                    return DirectAPIHTTPResponse(
                        statusCode: 200,
                        body: Data(#"{"result":{"displayText":"Amp Free: $8.00 / $10.00 remaining"}}"#.utf8)
                    )
                }
                if url.contains("api.factory.ai") {
                    return DirectAPIHTTPResponse(
                        statusCode: 200,
                        body: Data(#"{"five_hour":{"used":20,"limit":100}}"#.utf8)
                    )
                }
                if url.contains("cloud.zed.dev") {
                    return DirectAPIHTTPResponse(
                        statusCode: 200,
                        body: Data(#"{"plan":"pro","current_usage":{"edit_predictions":{"used":10,"limit":100}}}"#.utf8)
                    )
                }
                return DirectAPIHTTPResponse(statusCode: 404, body: Data())
            }
        )

        let providers = Set(results.map(\.provider))
        XCTAssertEqual(providers, Set(["amp", "droid", "zed"]))
        for entry in results {
            if case let .success(quotas) = entry.result {
                XCTAssertEqual(quotas.count, 1)
            } else {
                XCTFail("Expected success for \(entry.provider)")
            }
        }
    }

    func testTokscaleServicePrefersAmpCLIOverHTTPSFallback() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-amp-cli-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "ZMeterTests.AmpCLI.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let invokedCommands = LockedList<[String]>()
        let service = TokscaleService(
            keychain: SpyAPIKeyStore(),
            localConfigURL: tempDir.appending(component: "missing.json"),
            ampSecretsURL: tempDir.appending(component: "missing-amp.json"),
            extensionsDirectoryURL: tempDir.appending(component: "ext", directoryHint: .isDirectory),
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            ampCandidatePaths: ["/usr/local/bin/amp"],
            environmentProvider: { ["AMP_API_KEY": "amp-fallback-key"] },
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/usr/local/bin/amp" },
            commandRunner: { argv, _, _, _ in
                invokedCommands.append(argv)
                return Data("Amp Free: $9.00 / $10.00 remaining\n".utf8)
            },
            directAPIResponseRunner: { _ in
                DirectAPIHTTPResponse(
                    statusCode: 200,
                    body: Data(#"{"result":{"displayText":"Amp Free: $1.00 / $10.00 remaining"}}"#.utf8)
                )
            }
        )

        let expectation = expectation(description: "fetchQuota")
        var fetchedQuotas: [ProviderQuota] = []
        service.fetchQuota { result in
            if case let .success(payload) = result {
                fetchedQuotas = payload.quotas
            }
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 5)

        XCTAssertEqual(invokedCommands.snapshot(), [["/usr/local/bin/amp", "usage"]])
        let ampQuota = try XCTUnwrap(fetchedQuotas.first(where: { $0.canonicalKey == "amp" }))
        XCTAssertEqual(ampQuota.metrics.first?.remainingPercent, 90)
    }
}
