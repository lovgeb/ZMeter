import Foundation
import Security
import XCTest
@testable import ZMeterCore
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

final class SpyAPIKeyStore: APIKeyStoring, @unchecked Sendable {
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
}
