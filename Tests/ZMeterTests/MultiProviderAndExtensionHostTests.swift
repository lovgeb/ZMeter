import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private final class FakeAPIKeyStore: APIKeyStoring {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    func readKey(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[account]
    }

    @discardableResult
    func saveKey(_ value: String, account: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        lock.lock()
        storage[account] = trimmed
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

final class MultiProviderKeychainTests: XCTestCase {
    func testProviderAccountMappingPreservesZaiAndCoversAllKnownProviders() {
        XCTAssertEqual(KeychainStore.providerAccount(for: "z.ai"), KeychainStore.glmAccount)
        XCTAssertEqual(KeychainStore.providerAccount(for: "glm"), KeychainStore.glmAccount)
        XCTAssertEqual(KeychainStore.providerAccount(for: "zcode"), KeychainStore.glmAccount)
        XCTAssertEqual(KeychainStore.providerAccount(for: "kimi"), "provider.kimi.api-key")
        XCTAssertEqual(KeychainStore.providerAccount(for: "minimax"), "provider.minimax.api-key")
        XCTAssertEqual(
            KeychainStore.extensionSecretAccount(extensionID: "custom-demo", secretID: "api_key"),
            "ext:custom-demo:api_key"
        )

        let registeredKeys = ProviderCredentialRegistry.builtInProviders.map(\.canonicalKey)
        XCTAssertEqual(
            registeredKeys,
            [
                "z.ai", "google-one", "claude", "codex", "copilot",
                "kimi", "minimax", "opencode-go", "cursor", "kiro", "warp", "amp", "droid", "zed",
                "windsurf", "jetbrains-ai"
            ]
        )
        XCTAssertEqual(Set(ProviderCredentialRegistry.builtInProviders.map(\.keychainAccount)).count, 16)
    }

    func testMultiProviderResolutionPrecedenceAndTokscaleEnvInjection() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-multi-key-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let keychain = FakeAPIKeyStore()
        XCTAssertTrue(keychain.saveKey("legacy-zai-key", account: KeychainStore.glmAccount))
        XCTAssertTrue(keychain.saveKey("kimi-keychain-secret", account: KeychainStore.providerAccount(for: "kimi")))

        let suiteName = "ZMeterTests.MultiKey.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = TokscaleService(
            keychain: keychain,
            localConfigURL: tempDir.appending(component: "missing.json"),
            extensionsDirectoryURL: tempDir.appending(component: "extensions", directoryHint: .isDirectory),
            userDefaults: defaults,
            environmentProvider: {
                [
                    "MOONSHOT_API_KEY": "kimi-env-should-win",
                    "MINIMAX_API_KEY": "minimax-env-secret"
                ]
            },
            shellWhichProvider: { _ in nil }
        )

        XCTAssertEqual(service.resolveAPIKeyWithSource(forProvider: "z.ai").key, "legacy-zai-key")
        XCTAssertEqual(service.resolveAPIKeyWithSource(forProvider: "z.ai").source, .keychain)
        XCTAssertEqual(service.resolveAPIKeyWithSource(forProvider: "kimi").key, "kimi-env-should-win")
        XCTAssertEqual(service.resolveAPIKeyWithSource(forProvider: "kimi").source, .environment)
        XCTAssertEqual(service.resolveAPIKeyWithSource(forProvider: "minimax").key, "minimax-env-secret")
        XCTAssertEqual(service.resolveAPIKeyWithSource(forProvider: "minimax").source, .environment)
        XCTAssertEqual(service.resolveAPIKeyWithSource(forProvider: "claude").source, .none)

        let injected = service.resolvedTokscaleEnvironment()
        XCTAssertEqual(injected["GLM_API_KEY"], "legacy-zai-key")
        XCTAssertEqual(injected["ZAI_API_KEY"], "legacy-zai-key")
        XCTAssertEqual(injected["MOONSHOT_API_KEY"], "kimi-env-should-win")
        XCTAssertEqual(injected["KIMI_API_KEY"], "kimi-env-should-win")
        XCTAssertEqual(injected["MINIMAX_API_KEY"], "minimax-env-secret")
        XCTAssertNil(injected["ANTHROPIC_API_KEY"])
    }

    func testQuotaParserMergePrecedenceWithExtensions() {
        let agyGoogle = makeQuota(provider: "Google One", key: "google-one", session: 90)
        let tokZai = makeQuota(provider: "Z.ai", key: "z.ai", session: 80)
        let ompClaude = makeQuota(provider: "Claude", key: "claude", session: 70)
        let extGoogleOverrideAttempt = makeQuota(provider: "Google One", key: "google-one", session: 10)
        let extCustom = makeQuota(provider: "Custom Gateway", key: "custom-demo", session: 65)
        let tokMetricOnly = ProviderQuota(
            provider: "Kimi",
            canonicalKey: "kimi",
            plan: "Pro",
            sessionRemainingPercent: nil,
            sessionResetsAt: nil,
            weeklyRemainingPercent: nil,
            weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(label: "Balance", remainingPercent: nil, remainingLabel: "$12", resetsAt: nil)]
        )
        let extKimiWindow = makeQuota(provider: "Kimi", key: "kimi", session: 55)

        let merged = QuotaParser.merge(
            tokscale: [tokZai, tokMetricOnly],
            omp: [ompClaude],
            agy: [agyGoogle],
            extensions: [extGoogleOverrideAttempt, extCustom, extKimiWindow]
        )

        XCTAssertEqual(merged.map(\.canonicalKey), ["claude", "custom-demo", "google-one", "kimi", "z.ai"])
        XCTAssertEqual(merged.first { $0.canonicalKey == "google-one" }?.sessionRemainingPercent, 90)
        XCTAssertEqual(merged.first { $0.canonicalKey == "kimi" }?.sessionRemainingPercent, 55)
        XCTAssertEqual(merged.first { $0.canonicalKey == "custom-demo" }?.sessionRemainingPercent, 65)
    }

    private func makeQuota(provider: String, key: String, session: Double) -> ProviderQuota {
        ProviderQuota(
            provider: provider,
            canonicalKey: key,
            plan: "Pro",
            sessionRemainingPercent: session,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 75,
            weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(label: "5h", remainingPercent: session, remainingLabel: nil, resetsAt: nil)]
        )
    }
}

final class LocalExtensionHostTests: XCTestCase {
    func testManifestValidationRejectsPathTraversalNonExecutableAndBadSchema() throws {
        let rootDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let outsideScript = rootDir.appending(component: "outside.sh")
        try writeScript(at: outsideScript, executable: true)

        let extDir = rootDir.appending(component: "demo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)

        let nonExec = extDir.appending(component: "nonexec.sh")
        try writeScript(at: nonExec, executable: false)

        let symlinkEscape = extDir.appending(component: "escape.sh")
        try FileManager.default.createSymbolicLink(at: symlinkEscape, withDestinationURL: outsideScript)

        let validScript = extDir.appending(component: "probe.sh")
        try writeScript(at: validScript, executable: true)

        let host = LocalExtensionHost(extensionsDirectoryURL: rootDir)

        let traversalManifest = ExtensionManifest(id: "demo", name: "Demo", command: ["../outside.sh"])
        XCTAssertThrowsError(try host.validateManifest(traversalManifest, in: extDir)) { error in
            XCTAssertEqual(error as? ExtensionValidationError, .executableEscapesDirectory)
        }

        let symlinkManifest = ExtensionManifest(id: "demo", name: "Demo", command: ["./escape.sh"])
        XCTAssertThrowsError(try host.validateManifest(symlinkManifest, in: extDir)) { error in
            XCTAssertEqual(error as? ExtensionValidationError, .executableEscapesDirectory)
        }

        let nonExecManifest = ExtensionManifest(id: "demo", name: "Demo", command: ["./nonexec.sh"])
        XCTAssertThrowsError(try host.validateManifest(nonExecManifest, in: extDir)) { error in
            XCTAssertEqual(error as? ExtensionValidationError, .executableNotRunnable)
        }

        let badSchema = ExtensionManifest(schemaVersion: 2, id: "demo", name: "Demo", command: ["./probe.sh"])
        XCTAssertThrowsError(try host.validateManifest(badSchema, in: extDir)) { error in
            XCTAssertEqual(error as? ExtensionValidationError, .unsupportedSchemaVersion(2))
        }

        let longTimeout = ExtensionManifest(id: "demo", name: "Demo", command: ["./probe.sh"], timeoutSeconds: 99)
        XCTAssertEqual(longTimeout.effectiveTimeoutSeconds, LocalExtensionHost.maxTimeoutSeconds)
    }

    func testFetchQuotaExecutesExtensionInjectsSecretsAndIsolatesFailures() throws {
        let rootDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: rootDir) }
        try writeSampleExtensions(in: rootDir)

        let keychain = FakeAPIKeyStore()
        let suiteName = "ZMeterTests.ExtHost.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var capturedEnv: [String: String] = [:]
        var capturedTimeout: TimeInterval = 0
        let service = makeExtensionTestService(
            rootDir: rootDir,
            keychain: keychain,
            defaults: defaults,
            onCustomRun: { env, timeout in
                capturedEnv = env
                capturedTimeout = timeout
            }
        )
        XCTAssertTrue(
            service.saveExtensionSecret("super-secret-ext-token-999", extensionID: "custom-demo", secretID: "api_key")
        )
        service.setExtensionEnabled(true, extensionID: "custom-demo")
        service.setExtensionEnabled(true, extensionID: "broken-ext")

        let expectation = expectation(description: "fetchQuota completes")
        var fetched: Result<QuotaFetchResult, Error>?
        service.fetchQuota { result in
            fetched = result
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 5)

        guard case let .success(payload) = fetched else {
            return XCTFail("Expected healthy extension quota despite failing sibling extension")
        }
        XCTAssertEqual(capturedEnv["ZMETER_API_KEY"], "super-secret-ext-token-999")
        XCTAssertEqual(capturedTimeout, LocalExtensionHost.maxTimeoutSeconds)
        XCTAssertEqual(payload.quotas.map(\.canonicalKey), ["custom-demo"])
        let brokenHealth = try XCTUnwrap(payload.sourceHealth.first { $0.source == .localExtension(id: "broken-ext") })
        XCTAssertEqual(brokenHealth.status, .failed)
        XCTAssertEqual(brokenHealth.errorCategory, .timeout)
        XCTAssertFalse(brokenHealth.message?.contains("super-secret-ext-token-999") == true)
    }

    private func writeSampleExtensions(in rootDir: URL) throws {
        let goodDir = rootDir.appending(component: "custom-demo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: goodDir, withIntermediateDirectories: true)
        try writeScript(at: goodDir.appending(component: "probe.sh"), executable: true)
        let goodManifest = """
        {
          "schemaVersion": 1,
          "id": "custom-demo",
          "name": "Custom Demo",
          "command": ["./probe.sh", "--json"],
          "timeoutSeconds": 30,
          "secrets": [{"id": "api_key", "label": "API Key", "required": true}]
        }
        """
        try goodManifest.write(to: goodDir.appending(component: "manifest.json"), atomically: true, encoding: .utf8)

        let badDir = rootDir.appending(component: "broken-ext", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: badDir, withIntermediateDirectories: true)
        try writeScript(at: badDir.appending(component: "fail.sh"), executable: true)
        let badManifest = """
        {"schemaVersion": 1, "id": "broken-ext", "name": "Broken", "command": "./fail.sh", "timeoutSeconds": 5}
        """
        try badManifest.write(to: badDir.appending(component: "manifest.json"), atomically: true, encoding: .utf8)
    }

    private func makeExtensionTestService(
        rootDir: URL,
        keychain: FakeAPIKeyStore,
        defaults: UserDefaults,
        onCustomRun: @escaping ([String: String], TimeInterval) -> Void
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
            shellWhichProvider: { _ in nil },
            commandRunner: { _, env, timeout, label in
                if label == "custom-demo" {
                    onCustomRun(env, timeout)
                    let payload = """
                    {
                      "canonicalKey": "custom-demo",
                      "provider": "Custom Demo",
                      "plan": "Gateway",
                      "sessionRemainingPercent": 84,
                      "sessionResetsAt": "2026-12-22T18:00:00Z",
                      "weeklyRemainingPercent": 62,
                      "metrics": [{"label": "5h", "remainingPercent": 84}]
                    }
                    """
                    return Data(payload.utf8)
                }
                throw TokscaleError.timedOut(
                    tool: label,
                    seconds: Int(timeout),
                    stderr: "ZMETER_API_KEY=super-secret-ext-token-999"
                )
            }
        )
    }

    @MainActor
    func testStoreSaveAndTestAPIKeyTargetsRequestedCanonicalProvider() async throws {
        let rootDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let keychain = FakeAPIKeyStore()
        let suiteName = "ZMeterTests.StoreMultiKey.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let fakeTokscale = rootDir.appending(component: "tokscale")
        try writeScript(at: fakeTokscale, executable: true)

        let service = TokscaleService(
            keychain: keychain,
            localConfigURL: rootDir.appending(component: "missing.json"),
            extensionsDirectoryURL: rootDir.appending(component: "extensions", directoryHint: .isDirectory),
            userDefaults: defaults,
            tokscaleCandidatePaths: [fakeTokscale.path(percentEncoded: false)],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil },
            commandRunner: { _, env, _, _ in
                XCTAssertEqual(env["KIMI_API_KEY"], "kimi-live-key")
                let json = """
                [{"provider":"kimi","plan":"Coding","metrics":[{"label":"5h","remaining_percent":88}]}]
                """
                return Data(json.utf8)
            }
        )

        let store = Store(service: service, defaults: defaults)
        let saved = await store.saveAndTestAPIKey("kimi-live-key", forProvider: "kimi")
        XCTAssertTrue(saved)

        let expectation = expectation(description: "Store finishes Kimi key test")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            expectation.fulfill()
        }
        await fulfillment(of: [expectation], timeout: 3)

        XCTAssertEqual(store.keySource(forProvider: "kimi"), .keychain)
        XCTAssertEqual(store.statusNotice(forProvider: "kimi")?.kind, .success)
        XCTAssertNil(store.statusNotice(forProvider: "z.ai"))
    }

    func testNonBuiltInProviderEnvironmentInjectionInResolvedTokscaleEnvironment() throws {
        let rootDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let keychain = FakeAPIKeyStore()
        XCTAssertTrue(
            keychain.saveKey("or-keychain-secret", account: KeychainStore.providerAccount(for: "openrouter"))
        )
        let injected = ProviderCredentialRegistry.resolvedTokscaleEnvironment(
            keychain: keychain,
            environment: ["DEEPSEEK_API_KEY": "ds-env-secret", "OPENROUTER_API_KEY": "or-env-wins"],
            localConfigURL: rootDir.appending(component: "missing.json")
        )
        XCTAssertEqual(injected["OPENROUTER_API_KEY"], "or-env-wins")
        XCTAssertEqual(injected["DEEPSEEK_API_KEY"], "ds-env-secret")
        XCTAssertNil(injected["MISTRAL_API_KEY"])
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-ext-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeScript(at url: URL, executable: Bool) throws {
        try "#!/bin/sh\necho '{}'\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: executable ? 0o755 : 0o644],
            ofItemAtPath: url.path(percentEncoded: false)
        )
    }
}
