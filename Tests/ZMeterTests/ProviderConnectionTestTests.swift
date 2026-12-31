import Combine
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private final class ProbeKeychainStore: APIKeyStoring {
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

private final class LockedHeaderBox: @unchecked Sendable {
    private let lock = NSLock()
    private var headerValue: String?

    func set(_ value: String?) {
        lock.lock()
        headerValue = value
        lock.unlock()
    }

    func get() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return headerValue
    }
}

final class ProviderConnectionTestTests: XCTestCase {
    @MainActor
    func testStandaloneBuiltInConnectionTestMergesQuotaWithoutClobberingOtherProviders() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fakeTokscale = try writeFakeTokscale(in: dir)

        let keychain = ProbeKeychainStore()
        XCTAssertTrue(keychain.saveKey("kimi-saved-key", account: KeychainStore.providerAccount(for: "kimi")))
        XCTAssertTrue(keychain.saveKey("zai-other-key", account: KeychainStore.glmAccount))

        let defaults = try makeIsolatedDefaults()
        var capturedEnv: [String: String] = [:]
        let service = makeService(
            dir: dir,
            tokscalePath: fakeTokscale.path(percentEncoded: false),
            keychain: keychain,
            defaults: defaults,
            commandRunner: { _, env, _, _ in
                capturedEnv = env
                let json = """
                [{"provider":"kimi","plan":"Pro","metrics":[{"label":"5h","remaining_percent":91}]}]
                """
                return Data(json.utf8)
            }
        )

        let store = Store(service: service, defaults: defaults)
        store.quotas = [makeQuota(provider: "Claude", key: "claude", session: 72)]
        store.providerStatusNotices["claude"] = Store.QuotaStatusNotice(kind: .warning, message: "Keep me")

        await runAndWaitForConnectionTest(store: store, provider: "kimi")

        XCTAssertEqual(capturedEnv["KIMI_API_KEY"], "kimi-saved-key")
        XCTAssertNil(capturedEnv["GLM_API_KEY"])
        XCTAssertEqual(store.statusNotice(forProvider: "kimi")?.kind, .success)
        XCTAssertEqual(store.statusNotice(forProvider: "claude")?.message, "Keep me")
        XCTAssertEqual(Set(store.quotas.map(\.canonicalKey)), ["claude", "kimi"])
        XCTAssertEqual(store.quotas.first { $0.canonicalKey == "kimi" }?.sessionRemainingPercent, 91)
    }

    @MainActor
    func testStandaloneConnectionTestWithEnvironmentKeyAndHTTPProbe() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let keychain = ProbeKeychainStore()
        let defaults = try makeIsolatedDefaults()

        let capturedAuthHeader = LockedHeaderBox()
        let service = makeService(
            dir: dir,
            tokscalePath: nil,
            keychain: keychain,
            defaults: defaults,
            environment: ["OPENROUTER_API_KEY": "or-env-token"],
            connectionProbeRunner: { request in
                capturedAuthHeader.set(request.value(forHTTPHeaderField: "Authorization"))
                return 200
            }
        )

        let store = Store(service: service, defaults: defaults)
        await runAndWaitForConnectionTest(store: store, provider: "openrouter")

        XCTAssertEqual(capturedAuthHeader.get(), "Bearer or-env-token")
        XCTAssertEqual(store.keySource(forProvider: "openrouter"), .environment)
        XCTAssertEqual(store.statusNotice(forProvider: "openrouter")?.kind, .success)
    }

    @MainActor
    func testStandaloneConnectionTestHandlesAuthFailureMissingKeyAndCustomProvider() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let keychain = ProbeKeychainStore()
        XCTAssertTrue(keychain.saveKey("bad-ds-key", account: KeychainStore.providerAccount(for: "deepseek")))
        XCTAssertTrue(keychain.saveKey("custom-token", account: KeychainStore.providerAccount(for: "my-gateway")))
        let defaults = try makeIsolatedDefaults()

        let service = makeService(
            dir: dir,
            tokscalePath: nil,
            keychain: keychain,
            defaults: defaults,
            connectionProbeRunner: { _ in 401 }
        )

        let store = Store(service: service, defaults: defaults)

        await runAndWaitForConnectionTest(store: store, provider: "deepseek")
        XCTAssertEqual(store.statusNotice(forProvider: "deepseek")?.kind, .error)

        await runAndWaitForConnectionTest(store: store, provider: "mistral")
        XCTAssertEqual(store.statusNotice(forProvider: "mistral")?.kind, .error)
        XCTAssertEqual(store.keySource(forProvider: "mistral"), .none)

        await runAndWaitForConnectionTest(store: store, provider: "my-gateway")
        XCTAssertEqual(store.statusNotice(forProvider: "my-gateway")?.kind, .warning)
    }

    @MainActor
    private func runAndWaitForConnectionTest(
        store: Store,
        provider: String,
        overrideAPIKey: String? = nil
    ) async {
        let done = expectation(description: "connection test finishes for \(provider)")
        let sub = store.settingsStore.$isTestingAPIKey
            .dropFirst()
            .filter { !$0 }
            .first()
            .sink { _ in done.fulfill() }
        store.testProviderConnection(forProvider: provider, overrideAPIKey: overrideAPIKey)
        await fulfillment(of: [done], timeout: 5)
        sub.cancel()
    }

    private func makeService(
        dir: URL,
        tokscalePath: String?,
        keychain: ProbeKeychainStore,
        defaults: UserDefaults,
        environment: [String: String] = [:],
        commandRunner: (([String], [String: String], TimeInterval, String) throws -> Data)? = nil,
        connectionProbeRunner: (@Sendable (URLRequest) throws -> Int)? = nil
    ) -> TokscaleService {
        TokscaleService(
            keychain: keychain,
            localConfigURL: dir.appending(component: "missing.json"),
            extensionsDirectoryURL: dir.appending(component: "extensions", directoryHint: .isDirectory),
            userDefaults: defaults,
            tokscaleCandidatePaths: tokscalePath.map { [$0] } ?? [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { environment },
            shellWhichProvider: { _ in nil },
            commandRunner: commandRunner,
            connectionProbeRunner: connectionProbeRunner
        )
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-conn-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeFakeTokscale(in dir: URL) throws -> URL {
        let url = dir.appending(component: "tokscale")
        try "#!/bin/sh\necho '[]'\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: url.path(percentEncoded: false)
        )
        return url
    }

    private func makeIsolatedDefaults() throws -> UserDefaults {
        let suiteName = "ZMeterTests.ConnTest.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return defaults
    }

    private func makeQuota(provider: String, key: String, session: Double) -> ProviderQuota {
        ProviderQuota(
            provider: provider,
            canonicalKey: key,
            plan: "Pro",
            sessionRemainingPercent: session,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 80,
            weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(label: "5h", remainingPercent: session, remainingLabel: nil, resetsAt: nil)]
        )
    }
}

@MainActor
extension ProviderConnectionTestTests {
    func testDraftOverrideHTTPProbeUsesDraftWithoutMutatingPersistedState() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let keychain = ProbeKeychainStore()
        XCTAssertTrue(keychain.saveKey("ds-saved-key", account: KeychainStore.providerAccount(for: "deepseek")))
        let defaults = try makeIsolatedDefaults()

        let capturedAuthHeader = LockedHeaderBox()
        let service = makeService(
            dir: dir,
            tokscalePath: nil,
            keychain: keychain,
            defaults: defaults,
            connectionProbeRunner: { request in
                capturedAuthHeader.set(request.value(forHTTPHeaderField: "Authorization"))
                return 200
            }
        )

        let store = Store(service: service, defaults: defaults)
        store.providerKeySources["deepseek"] = .keychain
        store.providerKeychainPresence["deepseek"] = true
        store.quotas = [makeQuota(provider: "DeepSeek", key: "deepseek", session: 42)]
        store.setProviderKeyDraft("  ds-new-draft-key  ", forProvider: "deepseek")

        await runAndWaitForConnectionTest(store: store, provider: "deepseek", overrideAPIKey: "  ds-new-draft-key  ")

        XCTAssertEqual(capturedAuthHeader.get(), "Bearer ds-new-draft-key")
        XCTAssertEqual(keychain.readKey(account: KeychainStore.providerAccount(for: "deepseek")), "ds-saved-key")
        XCTAssertEqual(store.keySource(forProvider: "deepseek"), .keychain)
        XCTAssertTrue(store.hasKeychainKey(forProvider: "deepseek"))
        XCTAssertEqual(store.quotas.first { $0.canonicalKey == "deepseek" }?.sessionRemainingPercent, 42)
        XCTAssertEqual(store.providerKeyDraft(forProvider: "deepseek"), "  ds-new-draft-key  ")
        XCTAssertEqual(store.statusNotice(forProvider: "deepseek")?.kind, .success)
        XCTAssertEqual(
            store.statusNotice(forProvider: "deepseek")?.message,
            L("Draft verified — click Save & Test to store in Keychain")
        )
    }

    func testDraftOverrideBuiltInProbeUsesDraftEnvWithoutMutatingQuotasOrKeychain() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fakeTokscale = try writeFakeTokscale(in: dir)
        let keychain = ProbeKeychainStore()
        XCTAssertTrue(keychain.saveKey("kimi-saved-key", account: KeychainStore.providerAccount(for: "kimi")))
        let defaults = try makeIsolatedDefaults()

        var capturedEnv: [String: String] = [:]
        let service = makeService(
            dir: dir,
            tokscalePath: fakeTokscale.path(percentEncoded: false),
            keychain: keychain,
            defaults: defaults,
            commandRunner: { _, env, _, _ in
                capturedEnv = env
                let json = """
                [{"provider":"kimi","plan":"Pro","metrics":[{"label":"5h","remaining_percent":99}]}]
                """
                return Data(json.utf8)
            }
        )

        let store = Store(service: service, defaults: defaults)
        store.providerKeySources["kimi"] = .keychain
        store.providerKeychainPresence["kimi"] = true
        store.quotas = [makeQuota(provider: "Kimi", key: "kimi", session: 55)]

        await runAndWaitForConnectionTest(store: store, provider: "kimi", overrideAPIKey: "kimi-draft-key")

        XCTAssertEqual(capturedEnv["KIMI_API_KEY"], "kimi-draft-key")
        XCTAssertEqual(capturedEnv["MOONSHOT_API_KEY"], "kimi-draft-key")
        XCTAssertEqual(keychain.readKey(account: KeychainStore.providerAccount(for: "kimi")), "kimi-saved-key")
        XCTAssertEqual(store.keySource(forProvider: "kimi"), .keychain)
        XCTAssertTrue(store.hasKeychainKey(forProvider: "kimi"))
        XCTAssertEqual(store.quotas.first { $0.canonicalKey == "kimi" }?.sessionRemainingPercent, 55)
        XCTAssertEqual(store.statusNotice(forProvider: "kimi")?.kind, .success)
    }

    func testDraftOverrideFailureAndDiscardPreserveSavedKeychainKey() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let keychain = ProbeKeychainStore()
        XCTAssertTrue(keychain.saveKey("ds-saved-key", account: KeychainStore.providerAccount(for: "deepseek")))
        let defaults = try makeIsolatedDefaults()

        let service = makeService(
            dir: dir,
            tokscalePath: nil,
            keychain: keychain,
            defaults: defaults,
            connectionProbeRunner: { _ in 401 }
        )

        let store = Store(service: service, defaults: defaults)
        store.providerKeySources["deepseek"] = .keychain
        store.providerKeychainPresence["deepseek"] = true
        store.setProviderKeyDraft("ds-bad-draft", forProvider: "deepseek")

        await runAndWaitForConnectionTest(store: store, provider: "deepseek", overrideAPIKey: "   ")
        XCTAssertEqual(store.statusNotice(forProvider: "deepseek")?.kind, .error)
        XCTAssertEqual(store.keySource(forProvider: "deepseek"), .keychain)
        XCTAssertTrue(store.hasKeychainKey(forProvider: "deepseek"))

        await runAndWaitForConnectionTest(store: store, provider: "deepseek", overrideAPIKey: "ds-bad-draft")
        XCTAssertEqual(store.statusNotice(forProvider: "deepseek")?.kind, .error)
        XCTAssertEqual(store.keySource(forProvider: "deepseek"), .keychain)
        XCTAssertTrue(store.hasKeychainKey(forProvider: "deepseek"))
        XCTAssertEqual(keychain.readKey(account: KeychainStore.providerAccount(for: "deepseek")), "ds-saved-key")

        store.clearProviderKeyDraft(forProvider: "deepseek")
        XCTAssertEqual(store.providerKeyDraft(forProvider: "deepseek"), "")
        XCTAssertEqual(keychain.readKey(account: KeychainStore.providerAccount(for: "deepseek")), "ds-saved-key")
        XCTAssertTrue(store.hasKeychainKey(forProvider: "deepseek"))
        XCTAssertFalse(ProviderConnectionProbe.supportsConnectionProbe(for: "my-custom-gateway"))
        XCTAssertTrue(ProviderConnectionProbe.supportsConnectionProbe(for: "deepseek"))
    }
}
