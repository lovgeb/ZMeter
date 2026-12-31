import Foundation
import LocalAuthentication
import Security
import XCTest
@testable import ZMeterCore

private final class SpyInteractionKeychain: InteractionModeAPIKeyStoring {
    var storage: [String: String] = [:]
    private(set) var readCalls: [(account: String, mode: KeychainInteractionMode)] = []
    private(set) var saveCalls: [String] = []
    private(set) var deleteCalls: [String] = []
    private(set) var clearedCooldownAccounts: [String?] = []

    func readKey(account: String) -> String? {
        readKey(account: account, interactionMode: .interactive)
    }

    func readKey(account: String, interactionMode: KeychainInteractionMode) -> String? {
        readCalls.append((account, interactionMode))
        return storage[account]
    }

    func saveKey(_ value: String, account: String) -> Bool {
        saveCalls.append(account)
        storage[account] = value
        return true
    }

    func deleteKey(account: String) -> Bool {
        deleteCalls.append(account)
        storage.removeValue(forKey: account)
        return true
    }

    func clearDenialCooldown(account: String?) {
        clearedCooldownAccounts.append(account)
    }
}

final class KeychainOptOutAndFallbackTests: XCTestCase {
    override func tearDown() {
        KeychainAccessPolicy.setUserPreferenceDisabled(false)
        super.tearDown()
    }

    func testBackgroundReadQueryIncludesNonInteractiveAuthenticationFlag() {
        var capturedQueries: [[String: Any]] = []
        let operations = KeychainStore.Operations(
            copyMatching: { query in
                capturedQueries.append(query)
                return (errSecItemNotFound, nil)
            },
            update: { _, _ in errSecItemNotFound },
            add: { _ in errSecSuccess },
            delete: { _ in errSecSuccess }
        )
        let store = KeychainStore(
            service: "test.service",
            operations: operations,
            isAccessDisabled: { false }
        )

        _ = store.readKey(account: "acct-bg", interactionMode: .backgroundNonInteractive)
        XCTAssertEqual(capturedQueries.count, 1)
        let authContext = capturedQueries[0][kSecUseAuthenticationContext as String] as? LAContext
        XCTAssertEqual(authContext?.interactionNotAllowed, true)

        _ = store.readKey(account: "acct-fg", interactionMode: .interactive)
        XCTAssertEqual(capturedQueries.count, 2)
        XCTAssertNil(capturedQueries[1][kSecUseAuthenticationContext as String])
    }

    func testDenialCooldownSuppressesRepeatedReadsAndClearsOnInteractiveAction() {
        let statuses: [OSStatus] = [errSecInteractionNotAllowed, errSecUserCanceled, errSecAuthFailed]
        for denialStatus in statuses {
            var currentTime = Date(timeIntervalSince1970: 1_700_000_000)
            var readCallCount = 0
            var returnSuccess = false
            let operations = KeychainStore.Operations(
                copyMatching: { _ in
                    readCallCount += 1
                    if returnSuccess {
                        return (errSecSuccess, Data("recovered-key".utf8))
                    }
                    return (denialStatus, nil)
                },
                update: { _, _ in errSecSuccess },
                add: { _ in errSecSuccess },
                delete: { _ in errSecSuccess }
            )
            let store = KeychainStore(
                service: "test.cooldown.\(denialStatus)",
                operations: operations,
                denialCooldown: 6 * 3600,
                now: { currentTime },
                isAccessDisabled: { false }
            )

            // First read hits denial and enters 6-hour cooldown.
            XCTAssertNil(store.readKey(account: "provider:claude", interactionMode: .backgroundNonInteractive))
            XCTAssertEqual(readCallCount, 1)
            XCTAssertTrue(store.isInDenialCooldown(account: "provider:claude"))

            // Subsequent reads within 6 hours are suppressed without calling Security.
            currentTime = currentTime.addingTimeInterval(3600)
            XCTAssertNil(store.readKey(account: "provider:claude", interactionMode: .backgroundNonInteractive))
            XCTAssertNil(store.readKey(account: "provider:claude", interactionMode: .interactive))
            XCTAssertEqual(readCallCount, 1)

            // Clearing cooldown (e.g. explicit interactive test) allows reads again.
            returnSuccess = true
            store.clearDenialCooldown(account: "provider:claude")
            XCTAssertFalse(store.isInDenialCooldown(account: "provider:claude"))
            XCTAssertEqual(store.readKey(account: "provider:claude", interactionMode: .interactive), "recovered-key")
            XCTAssertEqual(readCallCount, 2)

            // Cooldown also expires automatically after 6 hours.
            returnSuccess = false
            store.invalidateCache()
            XCTAssertNil(store.readKey(account: "provider:openai", interactionMode: .backgroundNonInteractive))
            XCTAssertEqual(readCallCount, 3)
            currentTime = currentTime.addingTimeInterval(6 * 3600 + 1)
            XCTAssertFalse(store.isInDenialCooldown(account: "provider:openai"))
            returnSuccess = true
            XCTAssertEqual(
                store.readKey(account: "provider:openai", interactionMode: .backgroundNonInteractive),
                "recovered-key"
            )
            XCTAssertEqual(readCallCount, 4)
        }
    }

    func testSaveAndDeleteClearDenialCooldown() {
        var readCalls = 0
        let operations = KeychainStore.Operations(
            copyMatching: { _ in
                readCalls += 1
                return (errSecUserCanceled, nil)
            },
            update: { _, _ in errSecSuccess },
            add: { _ in errSecSuccess },
            delete: { _ in errSecSuccess }
        )
        let store = KeychainStore(
            service: "test.save-delete-cooldown",
            operations: operations,
            isAccessDisabled: { false }
        )

        _ = store.readKey(account: "provider:kimi", interactionMode: .backgroundNonInteractive)
        XCTAssertTrue(store.isInDenialCooldown(account: "provider:kimi"))

        XCTAssertTrue(store.saveKey("new-secret", account: "provider:kimi"))
        XCTAssertFalse(store.isInDenialCooldown(account: "provider:kimi"))

        store.invalidateCache()
        _ = store.readKey(account: "provider:kimi", interactionMode: .backgroundNonInteractive)
        XCTAssertTrue(store.isInDenialCooldown(account: "provider:kimi"))

        XCTAssertTrue(store.deleteKey(account: "provider:kimi"))
        XCTAssertFalse(store.isInDenialCooldown(account: "provider:kimi"))
        XCTAssertEqual(readCalls, 2)
    }

    func testDisabledKeychainShortCircuitsAllSecurityOperations() {
        var disabled = true
        var readCalls = 0
        var addCalls = 0
        var updateCalls = 0
        var deleteCalls = 0

        let operations = KeychainStore.Operations(
            copyMatching: { _ in
                readCalls += 1
                return (errSecSuccess, Data("should-not-be-read".utf8))
            },
            update: { _, _ in
                updateCalls += 1
                return errSecItemNotFound
            },
            add: { _ in
                addCalls += 1
                return errSecSuccess
            },
            delete: { _ in
                deleteCalls += 1
                return errSecSuccess
            }
        )
        let store = KeychainStore(
            service: "test.disabled",
            operations: operations,
            isAccessDisabled: { disabled }
        )

        XCTAssertNil(store.readKey(account: "provider:claude", interactionMode: .backgroundNonInteractive))
        XCTAssertNil(store.readKey(account: "provider:claude", interactionMode: .interactive))
        XCTAssertFalse(store.saveKey("secret-value", account: "provider:claude"))
        XCTAssertFalse(store.deleteKey(account: "provider:claude"))
        XCTAssertEqual(readCalls, 0)
        XCTAssertEqual(updateCalls, 0)
        XCTAssertEqual(addCalls, 0)
        XCTAssertEqual(deleteCalls, 0)

        disabled = false
        XCTAssertEqual(store.readKey(account: "provider:claude", interactionMode: .interactive), "should-not-be-read")
        XCTAssertEqual(readCalls, 1)
    }

    func testEnvironmentOverrideValuesForKeychainAccessPolicy() {
        KeychainAccessPolicy.setUserPreferenceDisabled(false)
        XCTAssertFalse(KeychainAccessPolicy.isDisabled(environment: [:]))
        XCTAssertFalse(KeychainAccessPolicy.hasEnvironmentOverride(in: [:]))
        XCTAssertFalse(KeychainAccessPolicy.isDisabled(environment: ["ZMETER_DISABLE_KEYCHAIN_ACCESS": "0"]))
        XCTAssertFalse(KeychainAccessPolicy.isDisabled(environment: ["ZMETER_DISABLE_KEYCHAIN_ACCESS": "false"]))

        for truthy in ["1", "true", "TRUE", "yes", "Yes", " 1 "] {
            let env = [KeychainAccessPolicy.environmentVariable: truthy]
            XCTAssertTrue(KeychainAccessPolicy.hasEnvironmentOverride(in: env), "Failed for \(truthy)")
            XCTAssertTrue(KeychainAccessPolicy.isDisabled(environment: env), "Failed for \(truthy)")
        }

        KeychainAccessPolicy.setUserPreferenceDisabled(true)
        XCTAssertTrue(KeychainAccessPolicy.isDisabled(environment: [:]))
        XCTAssertFalse(KeychainAccessPolicy.hasEnvironmentOverride(in: [:]))
    }

    func testEnvironmentAndLocalConfigAvoidKeychainProbes() throws {
        let spy = SpyInteractionKeychain()
        spy.storage[KeychainStore.providerAccount(for: "claude")] = "keychain-claude"
        spy.storage[KeychainStore.glmAccount] = "keychain-zai"

        let tempDir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterKeychainOptOutTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appending(component: "config.json")
        try #"{"model":{"main":{"apiKey":"local-config-zai"}}}"#.write(
            to: configURL,
            atomically: true,
            encoding: .utf8
        )

        let claudeRes = ProviderCredentialRegistry.resolveCredential(
            for: "claude",
            keychain: spy,
            environment: ["ANTHROPIC_API_KEY": "env-claude-key"],
            localConfigURL: configURL
        )
        XCTAssertEqual(claudeRes.key, "env-claude-key")
        XCTAssertEqual(claudeRes.source, .environment)
        XCTAssertTrue(spy.readCalls.isEmpty)

        let zaiRes = ProviderCredentialRegistry.resolveCredential(
            for: "z.ai",
            keychain: spy,
            environment: [:],
            localConfigURL: configURL
        )
        XCTAssertEqual(zaiRes.key, "local-config-zai")
        XCTAssertEqual(zaiRes.source, .localConfig)
        XCTAssertTrue(spy.readCalls.isEmpty)
    }

    func testExtensionSecretEnvironmentAvoidsKeychainAndNonInteractiveFallback() {
        let spy = SpyInteractionKeychain()
        spy.storage[KeychainStore.extensionSecretAccount(extensionID: "demo", secretID: "token")] = "keychain-ext"
        let secret = ExtensionSecretDescriptor(id: "token", label: "Token", envVar: "DEMO_EXT_TOKEN", required: true)

        let extRes = LocalExtensionHost.resolveSecret(
            secret,
            extensionID: "demo",
            keychain: spy,
            environment: ["DEMO_EXT_TOKEN": "env-ext-token"]
        )
        XCTAssertEqual(extRes.value, "env-ext-token")
        XCTAssertEqual(extRes.source, .environment)
        XCTAssertTrue(spy.readCalls.isEmpty)

        let fallback = LocalExtensionHost.resolveSecret(
            secret,
            extensionID: "demo",
            keychain: spy.nonInteractive,
            environment: [:]
        )
        XCTAssertEqual(fallback.value, "keychain-ext")
        XCTAssertEqual(fallback.source, .keychain)
        XCTAssertEqual(spy.readCalls.count, 1)
        XCTAssertEqual(spy.readCalls[0].mode, .backgroundNonInteractive)
    }

    func testQuotaDisplaySettingsBackwardCompatibleDecodingAndPortablePreview() throws {
        // Legacy payload without disableKeychainAccess decodes to false.
        let legacyJSON = Data(#"{"statusBarProviderKeys":["claude"]}"#.utf8)
        let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: legacyJSON)
        XCTAssertFalse(decoded.disableKeychainAccess)

        // Round-trip when enabled.
        var updated = decoded
        updated.setDisableKeychainAccess(true)
        XCTAssertTrue(updated.disableKeychainAccess)
        let encoded = try JSONEncoder().encode(updated)
        let roundTripped = try JSONDecoder().decode(QuotaDisplaySettings.self, from: encoded)
        XCTAssertTrue(roundTripped.disableKeychainAccess)

        // PortablePreferencesImportPreview detects disableKeychainAccess change.
        let preview = PortablePreferencesImportPreview(
            fileURL: URL(filePath: "/tmp/prefs.json"),
            bundle: PortablePreferencesBundle(quotaSettings: updated, subscriptions: [:]),
            currentSettings: decoded,
            currentSubscriptions: [:]
        )
        XCTAssertEqual(preview.displayChangeCount, 1)
    }
}

extension KeychainOptOutAndFallbackTests {
    func testResolveAPIKeyStatePreservesHasKeychainKeyWhenEnvironmentWinsAndRespectsDisablePolicy() {
        let spy = SpyInteractionKeychain()
        spy.storage[KeychainStore.glmAccount] = "keychain-zai-secret"

        let service = TokscaleService(
            keychain: spy,
            localConfigURL: URL(filePath: "/tmp/nonexistent-zcode-state-test.json"),
            environmentProvider: { ["GLM_API_KEY": "env-zai-secret"] }
        )

        KeychainAccessPolicy.setUserPreferenceDisabled(false)
        let activeState = service.resolveAPIKeyState(interactionMode: .backgroundNonInteractive)
        XCTAssertEqual(activeState.source, .environment)
        XCTAssertTrue(activeState.hasKeychainKey)
        XCTAssertEqual(spy.readCalls.count, 1)
        XCTAssertEqual(spy.readCalls[0].mode, .backgroundNonInteractive)

        KeychainAccessPolicy.setUserPreferenceDisabled(true)
        let disabledState = service.resolveAPIKeyState(interactionMode: .backgroundNonInteractive)
        XCTAssertEqual(disabledState.source, .environment)
        XCTAssertFalse(disabledState.hasKeychainKey)
        XCTAssertEqual(spy.readCalls.count, 1)
    }
}
