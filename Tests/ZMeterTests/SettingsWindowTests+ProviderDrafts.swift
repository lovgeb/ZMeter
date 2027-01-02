import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class SettingsWindowProviderDraftTests: XCTestCase {
    private var suiteName: String?

    override func tearDown() {
        if let suiteName {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            self.suiteName = nil
        }
        super.tearDown()
    }

    @MainActor
    func makeIsolatedStore() -> Store {
        let name = "com.zmeter.tests.settings.drafts.\(UUID().uuidString)"
        suiteName = name
        let defaults = UserDefaults(suiteName: name) ?? UserDefaults()
        return Store(defaults: defaults)
    }

    @MainActor
    private func makeStoreWithFakeKeychain(
        tempDir: URL
    ) throws -> (store: Store, keychain: SettingsDraftFakeKeychain) {
        let name = "com.zmeter.tests.settings.drafts.kc.\(UUID().uuidString)"
        suiteName = name
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let keychain = SettingsDraftFakeKeychain()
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
    func testProviderAndExtensionDraftsSurviveTabSwitchCloseAndPopoverDismiss() throws {
        _ = NSApplication.shared
        let store = makeIsolatedStore()
        let delegate = AppDelegate(store: store, activateApp: {})
        delegate.setupStatusItem()
        delegate.setupPopover()
        delegate.popover.animates = false
        delegate.popover.behavior = .applicationDefined
        defer {
            delegate.popover.performClose(nil)
            if let item = delegate.statusItem {
                NSStatusBar.system.removeStatusItem(item)
                delegate.statusItem = nil
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }

        store.addProviderKey("openrouter")
        let custom = try XCTUnwrap(store.addCustomProvider(displayName: "My Local Proxy"))

        delegate.openSettings(tab: .providers)
        store.settingsExpandedProviderKey = "kimi"
        store.setProviderKeyDraft("sk-kimi-draft", forProvider: "kimi")
        store.setProviderKeyDraft("sk-or-draft", forProvider: "openrouter")
        store.setProviderKeyDraft("sk-custom-draft", forProvider: custom.key)
        store.setExtensionSecretDraft("ext-secret-draft", extensionID: "acme", secretID: "api_key")

        let extSlot = Store.extensionSecretKey(extensionID: "acme", secretID: "api_key")
        XCTAssertEqual(store.settingsExtensionSecretDrafts[extSlot], "ext-secret-draft")
        XCTAssertTrue(store.hasUnsavedProviderOrExtensionDrafts)

        delegate.openSettings(tab: .general)
        delegate.openSettings(tab: .menuBar)
        delegate.openSettings(tab: .providers)
        delegate.dismissPopover()
        store.closeSettings()
        XCTAssertFalse(store.isShowingSettings)
        store.openSettings(tab: .providers)

        XCTAssertEqual(store.settingsExpandedProviderKey, "kimi")
        XCTAssertEqual(store.providerKeyDraft(forProvider: "kimi"), "sk-kimi-draft")
        XCTAssertEqual(store.providerKeyDraft(forProvider: "openrouter"), "sk-or-draft")
        XCTAssertEqual(store.providerKeyDraft(forProvider: custom.key), "sk-custom-draft")
        XCTAssertEqual(store.extensionSecretDraft(extensionID: "acme", secretID: "api_key"), "ext-secret-draft")

        let persisted = String(describing: store.defaults.dictionaryRepresentation())
        XCTAssertFalse(persisted.contains("sk-kimi-draft"))
        XCTAssertFalse(persisted.contains("sk-or-draft"))
        XCTAssertFalse(persisted.contains("sk-custom-draft"))
        XCTAssertFalse(persisted.contains("ext-secret-draft"))
    }

    @MainActor
    func testProviderDraftCleanupOnSaveClearAndRemoval() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-settings-draft-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (store, keychain) = try makeStoreWithFakeKeychain(tempDir: tempDir)

        keychain.shouldSucceedOnSave = false
        store.setProviderKeyDraft("sk-or-unsaved", forProvider: "openrouter")
        let failedSave = await store.saveAPIKeyOnly("sk-or-unsaved", forProvider: "openrouter")
        XCTAssertFalse(failedSave)
        XCTAssertEqual(store.providerKeyDraft(forProvider: "openrouter"), "sk-or-unsaved")

        keychain.shouldSucceedOnSave = true
        let succeededSave = await store.saveAPIKeyOnly("sk-or-unsaved", forProvider: "openrouter")
        XCTAssertTrue(succeededSave)
        XCTAssertNil(store.settingsProviderKeyDrafts["openrouter"])

        store.settingsAPIKeyInput = "sk-z-ai-live"
        let zAiSaved = await store.saveAndTestAPIKey("sk-z-ai-live", forProvider: "z.ai")
        XCTAssertTrue(zAiSaved)
        XCTAssertEqual(store.settingsAPIKeyInput, "")
        XCTAssertNil(store.settingsProviderKeyDrafts["z.ai"])

        store.setProviderKeyDraft("sk-clear-me", forProvider: "kimi")
        store.clearSavedAPIKey(forProvider: "kimi")
        XCTAssertNil(store.settingsProviderKeyDrafts["kimi"])

        store.addProviderKey("deepseek")
        store.settingsExpandedProviderKey = "deepseek"
        store.setProviderKeyDraft("sk-deepseek-draft", forProvider: "deepseek")
        store.removeAddedProviderKey("deepseek")
        XCTAssertNil(store.settingsProviderKeyDrafts["deepseek"])
        XCTAssertNil(store.settingsExpandedProviderKey)

        let custom = try XCTUnwrap(store.addCustomProvider(displayName: "Custom Gateway"))
        store.settingsExpandedProviderKey = custom.key
        store.setProviderKeyDraft("sk-gateway-draft", forProvider: custom.key)
        store.removeCustomProvider(key: custom.key)
        XCTAssertNil(store.settingsProviderKeyDrafts[custom.key])
        XCTAssertNil(store.settingsExpandedProviderKey)
    }

    @MainActor
    func testExtensionSecretDraftCleanupOnSaveAndClear() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-settings-ext-draft-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (store, keychain) = try makeStoreWithFakeKeychain(tempDir: tempDir)
        let extSlot = Store.extensionSecretKey(extensionID: "acme", secretID: "api_key")

        keychain.shouldSucceedOnSave = false
        store.setExtensionSecretDraft("ext-token-1", extensionID: "acme", secretID: "api_key")
        let failedExtSave = await store.saveAndTestExtensionSecret(
            "ext-token-1",
            extensionID: "acme",
            secretID: "api_key"
        )
        XCTAssertFalse(failedExtSave)
        XCTAssertEqual(store.settingsExtensionSecretDrafts[extSlot], "ext-token-1")

        keychain.shouldSucceedOnSave = true
        let okExtSave = await store.saveAndTestExtensionSecret("ext-token-1", extensionID: "acme", secretID: "api_key")
        XCTAssertTrue(okExtSave)
        XCTAssertNil(store.settingsExtensionSecretDrafts[extSlot])

        store.setExtensionSecretDraft("ext-token-2", extensionID: "acme", secretID: "api_key")
        store.clearSavedExtensionSecret(extensionID: "acme", secretID: "api_key")
        XCTAssertNil(store.settingsExtensionSecretDrafts[extSlot])
        XCTAssertFalse(store.hasUnsavedProviderOrExtensionDrafts)
    }

    @MainActor
    func testSettingsWindowRendersUnsavedDraftIndicatorsCleanlyAndLocalizesLabels() {
        _ = NSApplication.shared
        let store = makeIsolatedStore()
        store.addProviderKey("openrouter")
        store.setProviderKeyDraft("sk-or-unsaved", forProvider: "openrouter")

        XCTAssertNotEqual(L("Unsaved draft", chinese: false), L("Unsaved draft", chinese: true))
        XCTAssertNotEqual(L("%@, unsaved draft", chinese: false), L("%@, unsaved draft", chinese: true))

        for appearanceName in [NSAppearance.Name.darkAqua, NSAppearance.Name.aqua] {
            let state = SettingsWindowState(selectedTab: .providers)
            let hosting = NSHostingView(
                rootView: SettingsWindowView(state: state, onBack: {})
                    .environmentObjects(from: store)
                    .frame(width: ZMetrics.popoverWidth)
            )
            hosting.appearance = NSAppearance(named: appearanceName)
            hosting.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(hosting.fittingSize.width, ZMetrics.popoverWidth + 1)
        }
    }

    @MainActor
    func testExtensionSecretDraftRoutesWarningDotToAdvancedTabInsteadOfProviders() {
        let store = makeIsolatedStore()
        XCTAssertFalse(store.hasUnsavedProviderKeyDrafts)
        XCTAssertFalse(store.hasUnsavedExtensionSecretDrafts)

        store.setExtensionSecretDraft("ext-token-draft", extensionID: "acme", secretID: "api_key")
        XCTAssertFalse(store.hasUnsavedProviderKeyDrafts)
        XCTAssertTrue(store.hasUnsavedExtensionSecretDrafts)
        XCTAssertTrue(store.hasUnsavedProviderOrExtensionDrafts)

        XCTAssertFalse(
            SettingsNavigationHeader.showsUnsavedDot(
                for: .providers,
                hasUnsavedProviderDrafts: store.hasUnsavedProviderKeyDrafts,
                hasUnsavedAdvancedDrafts: store.hasUnsavedExtensionSecretDrafts
            )
        )
        XCTAssertTrue(
            SettingsNavigationHeader.showsUnsavedDot(
                for: .advanced,
                hasUnsavedProviderDrafts: store.hasUnsavedProviderKeyDrafts,
                hasUnsavedAdvancedDrafts: store.hasUnsavedExtensionSecretDrafts
            )
        )

        store.setProviderKeyDraft("sk-kimi-draft", forProvider: "kimi")
        XCTAssertTrue(store.hasUnsavedProviderKeyDrafts)
        XCTAssertTrue(
            SettingsNavigationHeader.showsUnsavedDot(
                for: .providers,
                hasUnsavedProviderDrafts: store.hasUnsavedProviderKeyDrafts,
                hasUnsavedAdvancedDrafts: store.hasUnsavedExtensionSecretDrafts
            )
        )
        XCTAssertTrue(
            SettingsNavigationHeader.showsUnsavedDot(
                for: .advanced,
                hasUnsavedProviderDrafts: store.hasUnsavedProviderKeyDrafts,
                hasUnsavedAdvancedDrafts: store.hasUnsavedExtensionSecretDrafts
            )
        )
    }
}

@MainActor
extension SettingsWindowProviderDraftTests {
    func testHasUnsavedProviderDraftsAggregatesAllFourDraftTypes() throws {
        let store = makeIsolatedStore()
        let custom = try XCTUnwrap(store.addCustomProvider(displayName: "Gateway"))
        XCTAssertFalse(store.hasUnsavedProviderDrafts)
        assertProviderDotState(store: store, expectedProviders: false, expectedAdvanced: false)

        store.setProviderKeyDraft("sk-kimi-draft", forProvider: "kimi")
        XCTAssertTrue(store.hasUnsavedProviderDrafts)
        assertProviderDotState(store: store, expectedProviders: true, expectedAdvanced: false)
        store.clearProviderKeyDraft(forProvider: "kimi")
        XCTAssertFalse(store.hasUnsavedProviderDrafts)

        store.setSessionKeyDraft("sk-ant-sid01-draft", forProvider: "claude")
        XCTAssertTrue(store.hasUnsavedProviderDrafts)
        assertProviderDotState(store: store, expectedProviders: true, expectedAdvanced: false)
        store.clearSessionKeyDraft(forProvider: "claude")
        XCTAssertFalse(store.hasUnsavedProviderDrafts)

        store.setOAuthCallbackDraft("http://127.0.0.1:4321/callback?code=abc", forProvider: "claude")
        XCTAssertTrue(store.hasUnsavedProviderDrafts)
        assertProviderDotState(store: store, expectedProviders: true, expectedAdvanced: false)
        store.setOAuthCallbackDraft("", forProvider: "claude")
        XCTAssertFalse(store.hasUnsavedProviderDrafts)

        var endpointDraft = CustomProviderEndpointDraft(from: nil)
        endpointDraft.urlString = "https://gateway.example.com/v1/credits"
        store.setCustomEndpointDraft(endpointDraft, forProvider: custom.key)
        XCTAssertTrue(store.hasUnsavedProviderDrafts)
        assertProviderDotState(store: store, expectedProviders: true, expectedAdvanced: false)
        store.clearCustomEndpointDraft(forProvider: custom.key)
        XCTAssertFalse(store.hasUnsavedProviderDrafts)

        store.setProviderEnvVarDraft("GATEWAY_API_KEY", forProvider: custom.key)
        XCTAssertTrue(store.hasUnsavedProviderDrafts)
        assertProviderDotState(store: store, expectedProviders: true, expectedAdvanced: false)
        store.clearProviderEnvVarDraft(forProvider: custom.key)
        XCTAssertFalse(store.hasUnsavedProviderDrafts)

        store.setExtensionSecretDraft("ext-token-draft", extensionID: "acme", secretID: "api_key")
        XCTAssertFalse(store.hasUnsavedProviderDrafts)
        assertProviderDotState(store: store, expectedProviders: false, expectedAdvanced: true)
    }

    private func assertProviderDotState(
        store: Store,
        expectedProviders: Bool,
        expectedAdvanced: Bool
    ) {
        XCTAssertEqual(
            SettingsNavigationHeader.showsUnsavedDot(
                for: .providers,
                hasUnsavedProviderDrafts: store.hasUnsavedProviderDrafts,
                hasUnsavedAdvancedDrafts: store.hasUnsavedExtensionSecretDrafts
            ),
            expectedProviders
        )
        XCTAssertEqual(
            SettingsNavigationHeader.showsUnsavedDot(
                for: .advanced,
                hasUnsavedProviderDrafts: store.hasUnsavedProviderDrafts,
                hasUnsavedAdvancedDrafts: store.hasUnsavedExtensionSecretDrafts
            ),
            expectedAdvanced
        )
    }
}

private final class SettingsDraftFakeKeychain: APIKeyStoring {
    private let lock = NSLock()
    private var storage: [String: String] = [:]
    var shouldSucceedOnSave = true

    func readKey(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[account]
    }

    @discardableResult
    func saveKey(_ value: String, account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard shouldSucceedOnSave else { return false }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        storage[account] = trimmed
        return true
    }

    @discardableResult
    func deleteKey(account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: account)
        return true
    }
}
