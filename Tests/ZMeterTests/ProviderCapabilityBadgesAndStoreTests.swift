import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private final class CapabilityStoreMockKeychain: APIKeyStoring {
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

final class ProviderCapabilityBadgesAndStoreTests: XCTestCase {
    private var suiteName: String?

    override func tearDown() {
        if let suiteName {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            self.suiteName = nil
        }
        super.tearDown()
    }

    // MARK: - Runtime Capability Classification & Badges

    func testBuiltInAndCatalogProviderCapabilities() {
        let claudeCap = ProviderCredentialRegistry.runtimeCapability(for: "claude")
        XCTAssertEqual(claudeCap, .webSessionAndLiveQuota(envVars: ["ANTHROPIC_API_KEY"]))
        XCTAssertTrue(claudeCap.hasRuntimeConsumer)
        XCTAssertFalse(claudeCap.supportsCustomEnvVarConfiguration)

        let zaiCap = ProviderCredentialRegistry.runtimeCapability(for: "z.ai")
        XCTAssertEqual(zaiCap, .liveQuota(envVars: ["GLM_API_KEY", "ZAI_API_KEY"]))
        XCTAssertTrue(zaiCap.hasRuntimeConsumer)

        let deepseekCap = ProviderCredentialRegistry.runtimeCapability(for: "deepseek")
        XCTAssertEqual(deepseekCap, .directBalanceAPI(envVars: ["DEEPSEEK_API_KEY"]))
        XCTAssertTrue(deepseekCap.hasRuntimeConsumer)

        let openrouterCap = ProviderCredentialRegistry.runtimeCapability(for: "openrouter")
        XCTAssertEqual(openrouterCap, .directBalanceAPI(envVars: ["OPENROUTER_API_KEY"]))

        let mistralCap = ProviderCredentialRegistry.runtimeCapability(for: "mistral")
        XCTAssertEqual(mistralCap, .connectionProbeAndTokscaleEnv(envVars: ["MISTRAL_API_KEY"]))
        XCTAssertTrue(mistralCap.hasRuntimeConsumer)

        let doubaoCap = ProviderCredentialRegistry.runtimeCapability(for: "doubao")
        XCTAssertEqual(doubaoCap, .tokscaleEnvMapped(envVars: ["ARK_API_KEY", "DOUBAO_API_KEY"]))
        XCTAssertTrue(doubaoCap.hasRuntimeConsumer)

        let ollamaUnmapped = ProviderCredentialRegistry.runtimeCapability(for: "ollama")
        XCTAssertEqual(ollamaUnmapped, .referenceOnly)
        XCTAssertFalse(ollamaUnmapped.hasRuntimeConsumer)
        XCTAssertTrue(ollamaUnmapped.supportsCustomEnvVarConfiguration)

        let clineCap = ProviderCredentialRegistry.runtimeCapability(for: "cline")
        XCTAssertEqual(clineCap, .referenceOnly)
        XCTAssertFalse(clineCap.hasRuntimeConsumer)
    }

    func testCustomProviderCapabilitiesAndBadgeLabels() {
        let customEndpoint = CustomProviderEndpointConfig(
            urlString: "https://gateway.example.com/v1/credits",
            remainingPath: "data.remaining"
        )
        let customProviders = [
            CustomProviderEntry(key: "my-endpoint", displayName: "My Endpoint", endpoint: customEndpoint),
            CustomProviderEntry(
                key: "my-gateway",
                displayName: "My Gateway",
                environmentVariable: "MY_GATEWAY_API_KEY"
            ),
            CustomProviderEntry(key: "my-unmapped", displayName: "My Unmapped")
        ]
        let customEnvVars = ["ollama": "OLLAMA_API_KEY"]

        let endpointCap = ProviderCredentialRegistry.runtimeCapability(
            for: "my-endpoint",
            customProviders: customProviders
        )
        XCTAssertEqual(endpointCap, .customEndpointPolling(envVar: nil))
        XCTAssertTrue(endpointCap.hasRuntimeConsumer)

        let customEnvCap = ProviderCredentialRegistry.runtimeCapability(
            for: "my-gateway",
            customProviders: customProviders
        )
        XCTAssertEqual(customEnvCap, .customTokscaleEnv(envVar: "MY_GATEWAY_API_KEY"))
        XCTAssertEqual(customEnvCap.badgeLabel(source: .keychain, chinese: false), "Env: MY_GATEWAY_API_KEY")

        let customUnmappedCap = ProviderCredentialRegistry.runtimeCapability(
            for: "my-unmapped",
            customProviders: customProviders
        )
        XCTAssertEqual(customUnmappedCap, .referenceOnly)
        XCTAssertEqual(customUnmappedCap.badgeLabel(source: .keychain, chinese: false), "Reference Only")

        let ollamaMappedCap = ProviderCredentialRegistry.runtimeCapability(
            for: "ollama",
            customProviderEnvVars: customEnvVars
        )
        XCTAssertEqual(ollamaMappedCap, .customTokscaleEnv(envVar: "OLLAMA_API_KEY"))
        XCTAssertEqual(ollamaMappedCap.badgeLabel(source: .keychain, chinese: false), "Env: OLLAMA_API_KEY")

        let distinctLabels = Set([
            ProviderCredentialRegistry.runtimeCapability(for: "claude").badgeLabel(source: .none, chinese: false),
            ProviderCredentialRegistry.runtimeCapability(for: "deepseek").badgeLabel(source: .none, chinese: false),
            ProviderCredentialRegistry.runtimeCapability(for: "mistral").badgeLabel(source: .none, chinese: false),
            ProviderCredentialRegistry.runtimeCapability(for: "doubao").badgeLabel(source: .none, chinese: false),
            endpointCap.badgeLabel(source: .none, chinese: false),
            customEnvCap.badgeLabel(source: .none, chinese: false),
            customUnmappedCap.badgeLabel(source: .none, chinese: false)
        ])
        XCTAssertEqual(distinctLabels.count, 7)
    }

    // MARK: - Store Save Notices & Env Var Configuration

    @MainActor
    private func makeIsolatedStore(tempDir: URL) throws -> (store: Store, keychain: CapabilityStoreMockKeychain) {
        let name = "com.zmeter.tests.envmapping.\(UUID().uuidString)"
        suiteName = name
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let keychain = CapabilityStoreMockKeychain()
        let service = TokscaleService(
            keychain: keychain,
            localConfigURL: tempDir.appending(component: "missing.json"),
            extensionsDirectoryURL: tempDir.appending(component: "extensions", directoryHint: .isDirectory),
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil },
            connectionProbeRunner: { _ in 200 }
        )
        return (Store(service: service, defaults: defaults), keychain)
    }

    @MainActor
    func testStoreSaveNoticesDistinguishReferenceOnlyFromMappedEnvVar() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-env-mapping-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (store, _) = try makeIsolatedStore(tempDir: tempDir)
        store.addProviderKey("ollama")

        let savedUnmapped = await store.saveAPIKeyOnly("sk-ollama-key", forProvider: "ollama")
        XCTAssertTrue(savedUnmapped)
        let unmappedNotice = try XCTUnwrap(store.statusNotice(forProvider: "ollama"))
        XCTAssertEqual(unmappedNotice.kind, .info)
        XCTAssertEqual(
            unmappedNotice.message,
            L("Saved in Keychain (not wired to runtime. Add an env var to inject into tokscale).")
        )

        let rejectedReserved = await store.saveUnmappedProviderConfiguration(
            forProvider: "ollama",
            rawAPIKey: "",
            rawEnvVar: "PATH"
        )
        XCTAssertFalse(rejectedReserved)
        XCTAssertEqual(store.statusNotice(forProvider: "ollama")?.kind, .error)
        XCTAssertNil(store.quotaSettings.customEnvironmentVariable(forProvider: "ollama"))

        let savedMapped = await store.saveUnmappedProviderConfiguration(
            forProvider: "ollama",
            rawAPIKey: "sk-ollama-mapped",
            rawEnvVar: "OLLAMA_API_KEY"
        )
        XCTAssertTrue(savedMapped)
        XCTAssertEqual(store.quotaSettings.customEnvironmentVariable(forProvider: "ollama"), "OLLAMA_API_KEY")
        let mappedNotice = try XCTUnwrap(store.statusNotice(forProvider: "ollama"))
        XCTAssertEqual(mappedNotice.kind, .success)
        XCTAssertTrue(mappedNotice.message.contains("OLLAMA_API_KEY"))

        let custom = try XCTUnwrap(store.addCustomProvider(displayName: "My Gateway"))
        let savedCustomUnmapped = await store.saveAPIKeyOnly("sk-gw-1", forProvider: custom.key)
        XCTAssertTrue(savedCustomUnmapped)
        XCTAssertEqual(store.statusNotice(forProvider: custom.key)?.kind, .info)

        let savedCustomMapped = await store.saveCustomProviderConfiguration(
            forProvider: custom.key,
            rawAPIKey: "sk-gw-2",
            draft: CustomProviderEndpointDraft(from: nil),
            rawEnvVar: "MY_GATEWAY_API_KEY"
        )
        XCTAssertTrue(savedCustomMapped)
        XCTAssertEqual(store.quotaSettings.customEnvironmentVariable(forProvider: custom.key), "MY_GATEWAY_API_KEY")
        let customNotice = try XCTUnwrap(store.statusNotice(forProvider: custom.key))
        XCTAssertEqual(customNotice.kind, .success)
        XCTAssertTrue(customNotice.message.contains("MY_GATEWAY_API_KEY"))
    }
}
