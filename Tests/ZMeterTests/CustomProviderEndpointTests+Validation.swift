import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private final class ValidationMockKeychain: APIKeyStoring {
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

extension CustomProviderEndpointTests {
    func testUnconfiguredDraftDefaultsToCustomAndAppliesPresetOnFirstSelection() {
        var draft = CustomProviderEndpointDraft(from: nil)
        XCTAssertEqual(draft.preset, .custom)
        XCTAssertTrue(draft.urlString.isEmpty)
        XCTAssertTrue(draft.remainingPath.isEmpty)
        XCTAssertTrue(draft.limitPath.isEmpty)
        XCTAssertTrue(draft.usedPath.isEmpty)
        XCTAssertFalse(draft.hasAnyEndpointInput)
        XCTAssertFalse(draft.isConfiguredForPolling)

        draft.applyPreset(.openRouterCredits)
        XCTAssertEqual(draft.preset, .openRouterCredits)
        XCTAssertEqual(draft.remainingPath, "data.remaining_usd")
        XCTAssertEqual(draft.limitPath, "data.limit_usd")
        XCTAssertEqual(draft.usedPath, "")
        XCTAssertTrue(draft.hasAnyValuePath)

        let readiness = draft.readiness(hasAPIKey: true)
        XCTAssertFalse(readiness.isReadyForPolling)
        XCTAssertTrue(readiness.hasURLIssue)
        XCTAssertFalse(readiness.isMissingValuePath)
        XCTAssertEqual(
            readiness.inlineMessage(chinese: false),
            "Add an Endpoint URL to enable polling and testing."
        )
    }

    func testDraftReadinessCoversURLValuePathLoopbackAndAPIKey() {
        var draft = CustomProviderEndpointDraft(from: nil)
        let emptyReadiness = draft.readiness(hasAPIKey: false)
        XCTAssertFalse(emptyReadiness.isReadyForPolling)
        XCTAssertFalse(emptyReadiness.isReadyForLiveProbe)
        XCTAssertEqual(
            emptyReadiness.inlineMessage(chinese: false),
            "Add an Endpoint URL and at least one JSON value path to enable polling and testing."
        )

        draft.urlString = "https://gateway.example.com/v1/credits"
        let missingPathReadiness = draft.readiness(hasAPIKey: true)
        XCTAssertFalse(missingPathReadiness.isReadyForPolling)
        XCTAssertFalse(missingPathReadiness.hasURLIssue)
        XCTAssertTrue(missingPathReadiness.isMissingValuePath)
        XCTAssertEqual(
            missingPathReadiness.inlineMessage(chinese: false),
            "Add at least one JSON value path to enable polling and testing."
        )

        draft.urlString = "http://localhost:8080/v1/credits"
        draft.remainingPath = "data.remaining_usd"
        let loopbackBlocked = draft.readiness(hasAPIKey: true)
        XCTAssertFalse(loopbackBlocked.isReadyForPolling)
        XCTAssertTrue(loopbackBlocked.issues.contains(.invalidURL(requiresLoopbackOptIn: true)))
        XCTAssertEqual(
            loopbackBlocked.inlineMessage(chinese: false),
            "Enable Allow local HTTP to use localhost or 127.0.0.1."
        )

        draft.allowLoopbackHTTP = true
        let loopbackAllowedNoKey = draft.readiness(hasAPIKey: false)
        XCTAssertTrue(loopbackAllowedNoKey.isReadyForPolling)
        XCTAssertFalse(loopbackAllowedNoKey.isReadyForLiveProbe)
        XCTAssertEqual(
            loopbackAllowedNoKey.inlineMessage(chinese: false),
            "Add an API key to test this endpoint."
        )

        let loopbackAllowedWithKey = draft.readiness(hasAPIKey: true)
        XCTAssertTrue(loopbackAllowedWithKey.isReadyForPolling)
        XCTAssertTrue(loopbackAllowedWithKey.isReadyForLiveProbe)
        XCTAssertNil(loopbackAllowedWithKey.inlineMessage(chinese: false))
    }

    @MainActor
    func testSaveCustomProviderConfigurationEmitsWarningForIncompleteEndpoint() async throws {
        let suiteName = "com.zmeter.tests.custom-endpoint-warning.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let keychain = ValidationMockKeychain()
        let service = TokscaleService(
            keychain: keychain,
            localConfigURL: URL(filePath: "/tmp/nonexistent-zcode.json"),
            userDefaults: defaults,
            environmentProvider: { [:] }
        )
        let store = Store(service: service, defaults: defaults)
        let custom = try XCTUnwrap(store.addCustomProvider(displayName: "My Gateway"))

        var urlOnlyDraft = CustomProviderEndpointDraft(from: nil)
        urlOnlyDraft.urlString = "https://gateway.example.com/v1/credits"

        let saved = await store.saveCustomProviderConfiguration(
            forProvider: custom.key,
            rawAPIKey: "",
            draft: urlOnlyDraft
        )
        XCTAssertTrue(saved)
        let notice = try XCTUnwrap(store.statusNotice(forProvider: custom.key))
        XCTAssertEqual(notice.kind, .warning)
        XCTAssertEqual(
            notice.message,
            L("Endpoint saved — polling is paused until both a valid URL and at least one JSON value path are set.")
        )
        XCTAssertEqual(
            store.customProviderEntry(for: custom.key)?.endpoint?.urlString,
            "https://gateway.example.com/v1/credits"
        )
    }

    func testKeychainActionConfirmationGuardProtectsKeyAndProviderRemoval() {
        var guardState = KeychainActionConfirmationGuard()
        XCTAssertNil(guardState.pendingAction)
        XCTAssertFalse(guardState.confirm(.removeProvider))

        guardState.requestProviderRemoval(isBusy: false)
        XCTAssertEqual(guardState.pendingAction, .removeProvider)
        guardState.cancel()
        XCTAssertNil(guardState.pendingAction)
        XCTAssertFalse(guardState.confirm(.removeProvider))

        guardState.requestProviderRemoval(isBusy: false)
        XCTAssertTrue(guardState.confirm(.removeProvider))
        XCTAssertNil(guardState.pendingAction)

        guardState.requestKeyRemoval(hasSavedKey: true, canRemoveSavedKey: true, isBusy: false)
        XCTAssertEqual(guardState.pendingAction, .removeSavedKey)
        guardState.sync(hasSavedKey: false, isBusy: false)
        XCTAssertNil(guardState.pendingAction)

        guardState.requestProviderRemoval(isBusy: false)
        guardState.sync(hasSavedKey: false, isBusy: true)
        XCTAssertNil(guardState.pendingAction)
    }

    func testCustomEndpointValidationLocalizationStringsHaveChineseTranslations() {
        let keys = [
            "Endpoint saved — polling is paused until both a valid URL and at least one JSON value path are set.",
            "Add an Endpoint URL and at least one JSON value path to enable polling and testing.",
            "Add an Endpoint URL to enable polling and testing.",
            "Enable Allow local HTTP and add at least one JSON value path to enable polling and testing.",
            "Enable Allow local HTTP to use localhost or 127.0.0.1.",
            "Enter a valid HTTPS Endpoint URL and at least one JSON value path to enable polling and testing.",
            "Enter a valid HTTPS Endpoint URL to enable polling and testing.",
            "Add at least one JSON value path to enable polling and testing.",
            "Add an API key to test this endpoint.",
            "Remove provider and saved key?",
            "Remove provider?"
        ]
        for key in keys {
            let localized = L(key, chinese: true)
            XCTAssertFalse(localized.isEmpty, "Missing Chinese translation for \(key)")
            XCTAssertNotEqual(localized, key, "Expected Chinese translation distinct from English for \(key)")
        }
    }
}
