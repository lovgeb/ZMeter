import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class ProviderCatalogTests: XCTestCase {
    private var suiteName: String?

    override func tearDown() {
        if let suiteName {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            self.suiteName = nil
        }
        super.tearDown()
    }

    @MainActor
    private func makeIsolatedStore() -> Store {
        let name = "com.zmeter.tests.catalog.\(UUID().uuidString)"
        suiteName = name
        let defaults = UserDefaults(suiteName: name) ?? UserDefaults()
        return Store(defaults: defaults)
    }

    @MainActor
    func testProviderCatalogSearchCustomCreationAndLocalDetection() {
        XCTAssertTrue(ProviderCatalog.matches(ProviderCatalog.builtInEntries[0], query: "glm"))
        XCTAssertTrue(ProviderCatalog.matches(ProviderCatalog.builtInEntries[0], query: "智谱"))
        XCTAssertTrue(ProviderCatalog.matches(ProviderCatalog.builtInEntries[1], query: "antigravity"))
        XCTAssertFalse(ProviderCatalog.hasExactMatch(query: "My Private Gateway"))

        let asciiSlug = ProviderCatalog.slugKey(for: "My Private Gateway", existingKeys: [])
        XCTAssertEqual(asciiSlug, "my-private-gateway")
        let zhSlug = ProviderCatalog.slugKey(for: "我的中转网关", existingKeys: [])
        XCTAssertTrue(zhSlug.hasPrefix("custom-"))
        let dupSlug = ProviderCatalog.slugKey(for: "claude", existingKeys: ["claude"])
        XCTAssertTrue(dupSlug.hasPrefix("custom-"))

        let store = makeIsolatedStore()
        store.installedAgentInventory = InstalledAgentInventory(
            installedKnownIDs: ["claude", "codex"],
            checkedDynamicIDs: [:],
            installedAppNames: [],
            applicationsDirectoryMtimes: [:],
            scannedAt: Date()
        )
        let detected = store.detectedCatalogProviderKeys()
        XCTAssertTrue(detected.contains("claude"))
        XCTAssertTrue(detected.contains("codex"))
        XCTAssertFalse(detected.contains("cursor"))

        store.addProviderKey("openrouter")
        XCTAssertTrue(store.quotaSettings.addedProviderKeys.contains("openrouter"))
        let custom = store.addCustomProvider(displayName: "My Private Gateway")
        XCTAssertNotNil(custom)
        XCTAssertEqual(store.providerDisplayName(for: custom?.key ?? ""), "My Private Gateway")

        store.removeAddedProviderKey("openrouter")
        XCTAssertFalse(store.quotaSettings.addedProviderKeys.contains("openrouter"))
        if let customKey = custom?.key {
            store.removeCustomProvider(key: customKey)
            XCTAssertTrue(store.quotaSettings.customProviders.isEmpty)
        }
    }

    func testExtraCatalogProviderEnvironmentMappingAndSingleProviderResolution() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-catalog-env-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        XCTAssertEqual(
            ProviderCredentialRegistry.resolvedDescriptor(for: "deepseek").environmentVariables,
            ["DEEPSEEK_API_KEY"]
        )
        XCTAssertEqual(
            ProviderCredentialRegistry.resolvedDescriptor(for: "openrouter").environmentVariables,
            ["OPENROUTER_API_KEY"]
        )
        XCTAssertEqual(
            ProviderCredentialRegistry.resolvedDescriptor(for: "mistral").environmentVariables,
            ["MISTRAL_API_KEY"]
        )
        XCTAssertEqual(
            ProviderCredentialRegistry.resolvedDescriptor(for: "cohere").environmentVariables,
            ["COHERE_API_KEY", "CO_API_KEY"]
        )
        XCTAssertEqual(
            ProviderCredentialRegistry.resolvedDescriptor(for: "perplexity").environmentVariables,
            ["PERPLEXITY_API_KEY", "PPLX_API_KEY"]
        )

        let keychain = InMemoryCatalogKeyStore()
        XCTAssertTrue(keychain.saveKey("cohere-kc-key", account: KeychainStore.providerAccount(for: "cohere")))
        let resolved = ProviderCredentialRegistry.resolvedEnvironment(
            for: "cohere",
            keychain: keychain,
            environment: ["DEEPSEEK_API_KEY": "other-provider-key"],
            localConfigURL: tempDir.appending(component: "missing.json")
        )
        XCTAssertEqual(resolved.source, .keychain)
        XCTAssertEqual(resolved.key, "cohere-kc-key")
        XCTAssertEqual(resolved.environment, ["COHERE_API_KEY": "cohere-kc-key", "CO_API_KEY": "cohere-kc-key"])
        XCTAssertNil(resolved.environment["DEEPSEEK_API_KEY"])
    }

    func testConnectionProbeSupportAndHTTPStatusEvaluation() {
        XCTAssertTrue(ProviderConnectionProbe.supportsConnectionProbe(for: "z.ai"))
        XCTAssertTrue(ProviderConnectionProbe.supportsConnectionProbe(for: "openrouter"))
        XCTAssertTrue(ProviderConnectionProbe.supportsConnectionProbe(for: "deepseek"))
        XCTAssertFalse(ProviderConnectionProbe.supportsConnectionProbe(for: "my-private-gateway"))

        let successResult = ProviderConnectionProbe.evaluateHTTPStatus(
            200,
            providerKey: "openrouter",
            source: .keychain
        )
        if case let .success(probe) = successResult {
            XCTAssertEqual(probe.status, .connectedWithoutQuota)
            XCTAssertEqual(probe.source, .keychain)
        } else {
            XCTFail("Expected HTTP 200 to succeed")
        }

        let unauth = ProviderConnectionProbe.evaluateHTTPStatus(401, providerKey: "openrouter", source: .keychain)
        if case let .failure(error) = unauth {
            XCTAssertEqual(error as? ProviderConnectionTestError, .authenticationFailed(statusCode: 401))
        } else {
            XCTFail("Expected HTTP 401 to fail with authenticationFailed")
        }

        let forbidden = ProviderConnectionProbe.evaluateHTTPStatus(403, providerKey: "deepseek", source: .environment)
        if case let .failure(error) = forbidden {
            XCTAssertEqual(error as? ProviderConnectionTestError, .authenticationFailed(statusCode: 403))
        } else {
            XCTFail("Expected HTTP 403 to fail with authenticationFailed")
        }
    }
}

private final class InMemoryCatalogKeyStore: APIKeyStoring {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    func readKey(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return values[account]
    }

    @discardableResult
    func saveKey(_ value: String, account: String) -> Bool {
        lock.lock()
        values[account] = value
        lock.unlock()
        return true
    }

    @discardableResult
    func deleteKey(account: String) -> Bool {
        lock.lock()
        values.removeValue(forKey: account)
        lock.unlock()
        return true
    }
}
