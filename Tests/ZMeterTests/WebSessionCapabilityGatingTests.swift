import Foundation
import XCTest
@testable import ZMeterCore

private final class RecordingAPIKeyStore: APIKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]
    private var readAccounts: [String] = []

    func seed(_ value: String, for account: String) {
        lock.withLock { storage[account] = value }
    }

    func recordedReads() -> [String] {
        lock.withLock { readAccounts }
    }

    func readKey(account: String) -> String? {
        lock.withLock {
            readAccounts.append(account)
            return storage[account]
        }
    }

    @discardableResult
    func saveKey(_ value: String, account: String) -> Bool {
        lock.withLock { storage[account] = value }
        return true
    }

    @discardableResult
    func deleteKey(account: String) -> Bool {
        lock.withLock { _ = storage.removeValue(forKey: account) }
        return true
    }
}

final class WebSessionCapabilityGatingTests: XCTestCase {
    private let testService = "com.zmeter.tests.keychain.web-session-gating"

    func testResolvedTokscaleEnvironmentUsesSingleKeychainCallOnColdCache() {
        let backend = BatchKeychainTestBackend()
        backend.set("sk-ant-key", for: KeychainStore.providerAccount(for: "claude"))
        backend.set("sk-kimi-key", for: KeychainStore.providerAccount(for: "kimi"))

        let store = KeychainStore(
            service: testService,
            operations: backend.makeOperations(),
            cacheTTL: 900,
            now: { Date(timeIntervalSince1970: 1_750_000_000) }
        )
        let missingConfig = URL(filePath: "/tmp/nonexistent-zmeter-batch-config.json")

        let env = ProviderCredentialRegistry.resolvedTokscaleEnvironment(
            keychain: store,
            environment: [:],
            localConfigURL: missingConfig,
            excludingProvider: "z.ai"
        )

        XCTAssertEqual(env["ANTHROPIC_API_KEY"], "sk-ant-key")
        XCTAssertEqual(env["KIMI_API_KEY"], "sk-kimi-key")
        XCTAssertEqual(backend.readCount(), 1)
    }

    func testLoadAllProviderKeyStatesAndWebSessionPresenceUseSingleCallOnColdCache() throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-batch-settings-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }
        try writeBatchExtension(in: rootDir)

        let suiteName = "ZMeterBatchSettings.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let backend = BatchKeychainTestBackend()
        backend.set("sk-claude-session", for: KeychainStore.providerSessionAccount(for: "claude"))
        let extAccount = KeychainStore.extensionSecretAccount(extensionID: "batch-ext", secretID: "token")
        backend.set("ext-secret-val", for: extAccount)
        let store = KeychainStore(
            service: testService,
            operations: backend.makeOperations(),
            cacheTTL: 900,
            now: { Date(timeIntervalSince1970: 1_750_000_000) }
        )
        let service = makeService(rootDir: rootDir, keychain: store, defaults: defaults)
        let discovered = service.discoverExtensions()

        let statesLoaded = expectation(description: "provider key states loaded")
        var loadedProviderKeys: [String] = []
        service.loadAllProviderKeyStates(
            for: discovered,
            additionalProviderKeys: ["openrouter", "deepseek"]
        ) { sources, _, extSources, _ in
            XCTAssertEqual(sources["claude"], .sessionKey)
            XCTAssertEqual(extSources["batch-ext::token"], .keychain)
            loadedProviderKeys = Array(sources.keys)
            statesLoaded.fulfill()
        }
        wait(for: [statesLoaded], timeout: 5)

        let presenceLoaded = expectation(description: "web session presence loaded")
        service.loadWebSessionKeychainPresence(for: loadedProviderKeys) { presence in
            XCTAssertEqual(presence["claude"]?.hasSessionKey, true)
            XCTAssertEqual(presence["kimi"]?.hasSessionKey, false)
            presenceLoaded.fulfill()
        }
        wait(for: [presenceLoaded], timeout: 5)
        XCTAssertEqual(backend.readCount(), 1)
    }

    func testWebSessionPresenceSkipsSessionAndOAuthReadsForUnsupportedProviders() throws {
        let suiteName = "ZMeterWebSessionGating.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let recordingStore = RecordingAPIKeyStore()
        recordingStore.seed("claude-session", for: KeychainStore.providerSessionAccount(for: "claude"))
        let service = makeService(
            rootDir: FileManager.default.temporaryDirectory,
            keychain: recordingStore,
            defaults: defaults
        )

        let providers = ["claude", "codex", "z.ai", "kimi", "cursor", "minimax", "openrouter"]
        let done = expectation(description: "presence sweep completed")
        service.loadWebSessionKeychainPresence(for: providers) { presence in
            XCTAssertEqual(presence["claude"]?.hasSessionKey, true)
            XCTAssertEqual(presence["kimi"]?.hasSessionKey, false)
            XCTAssertEqual(presence["kimi"]?.hasOAuthToken, false)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)

        XCTAssertFalse(service.hasSessionKeyInKeychain(forProvider: "kimi"))
        XCTAssertFalse(service.hasOAuthTokenInKeychain(forProvider: "cursor"))

        let reads = recordingStore.recordedReads()
        for provider in ["z.ai", "kimi", "minimax", "openrouter"] {
            XCTAssertFalse(reads.contains(KeychainStore.providerSessionAccount(for: provider)))
            XCTAssertFalse(reads.contains(KeychainStore.providerOAuthAccount(for: provider)))
        }
        XCTAssertTrue(reads.contains(KeychainStore.providerSessionAccount(for: "cursor")))
        XCTAssertFalse(reads.contains(KeychainStore.providerOAuthAccount(for: "cursor")))
        XCTAssertTrue(reads.contains(KeychainStore.providerSessionAccount(for: "claude")))
        XCTAssertTrue(reads.contains(KeychainStore.providerOAuthAccount(for: "claude")))
        XCTAssertTrue(reads.contains(KeychainStore.providerSessionAccount(for: "codex")))
        XCTAssertTrue(reads.contains(KeychainStore.providerOAuthAccount(for: "codex")))
    }

    private func writeBatchExtension(in rootDir: URL) throws {
        let extDir = rootDir.appending(component: "batch-ext", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        let scriptURL = extDir.appending(component: "probe.sh")
        try "#!/bin/sh\necho '[]'\n".write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: scriptURL.path(percentEncoded: false)
        )
        let manifest = """
        {
          "schemaVersion": 1,
          "id": "batch-ext",
          "name": "Batch Ext",
          "command": ["./probe.sh"],
          "secrets": [{"id": "token", "label": "Token", "required": false}]
        }
        """
        try manifest.write(to: extDir.appending(component: "manifest.json"), atomically: true, encoding: .utf8)
    }

    private func makeService(
        rootDir: URL,
        keychain: APIKeyStoring,
        defaults: UserDefaults
    ) -> TokscaleService {
        TokscaleService(
            keychain: keychain,
            localConfigURL: rootDir.appending(component: "missing.json"),
            extensionsDirectoryURL: rootDir,
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil }
        )
    }
}
