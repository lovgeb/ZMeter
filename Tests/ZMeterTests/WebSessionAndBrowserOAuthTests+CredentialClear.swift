import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private final class GatedDeleteWebSessionKeychain: APIKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]
    let deleteStarted = DispatchSemaphore(value: 0)
    let allowDeleteFinish = DispatchSemaphore(value: 0)
    var gateDeletes = false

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
        if gateDeletes {
            deleteStarted.signal()
            _ = allowDeleteFinish.wait(timeout: .now() + 5)
        }
        lock.lock()
        storage.removeValue(forKey: account)
        lock.unlock()
        return true
    }
}

extension WebSessionAndBrowserOAuthTests {
    private func makeCredentialClearTestService(
        keychain: APIKeyStoring,
        defaults: UserDefaults
    ) -> TokscaleService {
        TokscaleService(
            keychain: keychain,
            localConfigURL: URL(filePath: "/tmp/nonexistent-zmeter-config.json"),
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil }
        )
    }

    @MainActor
    func testClearSavedSessionKeyResetsInFlightStateAndUpdatesPresence() throws {
        let keychain = InMemoryWebSessionKeychain()
        XCTAssertTrue(keychain.saveSessionKey("sk-ant-sid01-to-clear", forProvider: "claude"))

        let suiteName = "ZMeterTests.ClearSessionKey.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = makeCredentialClearTestService(keychain: keychain, defaults: defaults)
        let store = Store(service: service, defaults: defaults)
        store.providerKeySources["claude"] = .sessionKey
        store.updateWebCredentialPresence(for: "claude", hasAPIKey: false, hasSessionKey: true)
        store.setSessionKeyDraft("sk-ant-sid01-draft", forProvider: "claude")
        store.providerStatusNotices["claude"] = Store.QuotaStatusNotice(kind: .warning, message: "Stale warning")
        store.isQuotaRefreshing = true
        store.isTestingAPIKey = true
        store.testingKeyTargetID = "provider-session:claude"

        let initialRevision = store.apiKeyStateRevision
        let initialFetchGeneration = store.quotaFetchGeneration
        let initialNoticeGeneration = store.quotaNoticeGeneration

        let updated = expectation(description: "clearSavedSessionKey triggers main-queue update")
        store.onUpdate = {
            updated.fulfill()
        }

        store.clearSavedSessionKey(forProvider: "claude")

        XCTAssertEqual(store.apiKeyStateRevision, initialRevision &+ 1)
        XCTAssertEqual(store.quotaFetchGeneration, initialFetchGeneration &+ 1)
        XCTAssertEqual(store.quotaNoticeGeneration, initialNoticeGeneration &+ 1)
        XCTAssertFalse(store.isQuotaRefreshing)
        XCTAssertFalse(store.isTestingAPIKey)
        XCTAssertNil(store.testingKeyTargetID)
        XCTAssertEqual(store.sessionKeyDraft(forProvider: "claude"), "")
        XCTAssertNil(store.statusNotice(forProvider: "claude"))

        wait(for: [updated], timeout: 5)

        XCTAssertNil(keychain.readSessionKey(forProvider: "claude"))
        XCTAssertFalse(store.hasSessionKeyInKeychain(forProvider: "claude"))
        XCTAssertEqual(store.keySource(forProvider: "claude"), .none)
    }

    @MainActor
    func testClearSavedOAuthTokenResetsInFlightStateAndUpdatesPresence() throws {
        let keychain = InMemoryWebSessionKeychain()
        XCTAssertTrue(keychain.saveOAuthToken(
            OAuthTokenPayload(accessToken: "oauth-token-to-clear"),
            forProvider: "claude"
        ))

        let suiteName = "ZMeterTests.ClearOAuthToken.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = makeCredentialClearTestService(keychain: keychain, defaults: defaults)
        let store = Store(service: service, defaults: defaults)
        store.providerKeySources["claude"] = .oauthToken
        store.updateWebCredentialPresence(for: "claude", hasAPIKey: false, hasOAuthToken: true)
        store.setOAuthCallbackDraft("http://127.0.0.1:4321/callback?code=abc", forProvider: "claude")
        store.providerStatusNotices["claude"] = Store.QuotaStatusNotice(kind: .error, message: "Stale error")
        store.isQuotaRefreshing = true
        store.isTestingAPIKey = true
        store.testingKeyTargetID = "provider-oauth:claude"

        let initialRevision = store.apiKeyStateRevision
        let initialFetchGeneration = store.quotaFetchGeneration
        let initialNoticeGeneration = store.quotaNoticeGeneration

        let updated = expectation(description: "clearSavedOAuthToken triggers main-queue update")
        store.onUpdate = {
            updated.fulfill()
        }

        store.clearSavedOAuthToken(forProvider: "claude")

        XCTAssertEqual(store.apiKeyStateRevision, initialRevision &+ 1)
        XCTAssertEqual(store.quotaFetchGeneration, initialFetchGeneration &+ 1)
        XCTAssertEqual(store.quotaNoticeGeneration, initialNoticeGeneration &+ 1)
        XCTAssertFalse(store.isQuotaRefreshing)
        XCTAssertFalse(store.isTestingAPIKey)
        XCTAssertNil(store.testingKeyTargetID)
        XCTAssertEqual(store.oauthCallbackDraft(forProvider: "claude"), "")
        XCTAssertNil(store.statusNotice(forProvider: "claude"))

        wait(for: [updated], timeout: 5)

        XCTAssertNil(keychain.readOAuthToken(forProvider: "claude"))
        XCTAssertFalse(store.hasOAuthTokenInKeychain(forProvider: "claude"))
        XCTAssertEqual(store.keySource(forProvider: "claude"), .none)
    }

    @MainActor
    func testClearSavedSessionKeyAndOAuthTokenIgnoreStaleRevisionCallbacks() throws {
        let keychain = GatedDeleteWebSessionKeychain()
        XCTAssertTrue(keychain.saveSessionKey("sk-ant-sid01-gated", forProvider: "claude"))
        XCTAssertTrue(keychain.saveOAuthToken(
            OAuthTokenPayload(accessToken: "oauth-gated"),
            forProvider: "claude"
        ))
        keychain.gateDeletes = true

        let suiteName = "ZMeterTests.ClearStaleRevision.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = makeCredentialClearTestService(keychain: keychain, defaults: defaults)
        let store = Store(service: service, defaults: defaults)
        store.providerKeySources["claude"] = .sessionKey
        store.updateWebCredentialPresence(for: "claude", hasAPIKey: false, hasSessionKey: true, hasOAuthToken: true)

        var updateCallCount = 0
        store.onUpdate = {
            updateCallCount += 1
        }

        // 1. Stale session key clear must not overwrite newer state.
        store.clearSavedSessionKey(forProvider: "claude")
        XCTAssertEqual(keychain.deleteStarted.wait(timeout: .now() + 5), .success)
        store.apiKeyStateRevision &+= 1
        store.providerKeySources["claude"] = .keychain
        store.updateWebCredentialPresence(for: "claude", hasAPIKey: true, hasSessionKey: true, hasOAuthToken: true)
        keychain.allowDeleteFinish.signal()

        let sessionDrain = expectation(description: "drain main queue after stale session key clear")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            sessionDrain.fulfill()
        }
        wait(for: [sessionDrain], timeout: 5)

        XCTAssertEqual(store.keySource(forProvider: "claude"), .keychain)
        XCTAssertTrue(store.hasSessionKeyInKeychain(forProvider: "claude"))
        XCTAssertEqual(updateCallCount, 0)

        // 2. Stale OAuth token clear must not overwrite newer state.
        store.clearSavedOAuthToken(forProvider: "claude")
        XCTAssertEqual(keychain.deleteStarted.wait(timeout: .now() + 5), .success)
        store.apiKeyStateRevision &+= 1
        store.providerKeySources["claude"] = .keychain
        store.updateWebCredentialPresence(for: "claude", hasAPIKey: true, hasSessionKey: false, hasOAuthToken: true)
        keychain.allowDeleteFinish.signal()

        let oauthDrain = expectation(description: "drain main queue after stale OAuth clear")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            oauthDrain.fulfill()
        }
        wait(for: [oauthDrain], timeout: 5)

        XCTAssertEqual(store.keySource(forProvider: "claude"), .keychain)
        XCTAssertTrue(store.hasOAuthTokenInKeychain(forProvider: "claude"))
        XCTAssertEqual(updateCallCount, 0)
    }
}
