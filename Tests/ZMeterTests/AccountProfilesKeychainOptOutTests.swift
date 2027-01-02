import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private final class SpyAccountProfileKeyStore: APIKeyStoring, @unchecked Sendable {
    var storage: [String: String] = [:]
    private(set) var saveCalls: [String] = []
    private(set) var readCalls: [String] = []
    private(set) var deleteCalls: [String] = []

    func readKey(account: String) -> String? {
        readCalls.append(account)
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
}

final class AccountProfilesKeychainOptOutTests: XCTestCase {
    override func tearDown() {
        KeychainAccessPolicy.setUserPreferenceDisabled(false)
        super.tearDown()
    }

    private func makeIsolatedDefaults() throws -> (UserDefaults, String) {
        let suite = "ZMeterTests.AccountProfilesKeychainOptOut.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (defaults, suite)
    }

    private func makeService(keychain: APIKeyStoring, defaults: UserDefaults) -> TokscaleService {
        TokscaleService(
            keychain: keychain,
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil }
        )
    }

    @MainActor
    func testAddAccountProfileReturnsKeychainAccessDisabledForZaiWhenOptedOut() async throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let keychain = SpyAccountProfileKeyStore()
        let store = Store(service: makeService(keychain: keychain, defaults: defaults), defaults: defaults)
        store.setDisableKeychainAccess(true)

        let zaiResult = await store.addAccountProfile(
            providerKey: "z.ai",
            label: "Work",
            apiKey: "zai-secret-key",
            profileID: "work"
        )
        guard case let .failure(error) = zaiResult else {
            return XCTFail("Expected keychainAccessDisabled error")
        }
        XCTAssertEqual(error, .keychainAccessDisabled)
        XCTAssertEqual(
            error.localizedDescription(chinese: false),
            "Keychain access is disabled. Enable Keychain access to save API keys."
        )
        XCTAssertEqual(
            error.localizedDescription(chinese: true),
            "钥匙串访问已禁用。启用钥匙串访问以保存 API 密钥。"
        )
        XCTAssertTrue(keychain.saveCalls.isEmpty)
        XCTAssertTrue(store.accountProfiles.isEmpty)
    }

    @MainActor
    func testFolderBackedProfilesRemainActiveWhenKeychainDisabled() async throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let keychain = SpyAccountProfileKeyStore()
        let store = Store(service: makeService(keychain: keychain, defaults: defaults), defaults: defaults)
        store.setDisableKeychainAccess(true)

        let claudeResult = await store.addAccountProfile(
            providerKey: "claude",
            label: "Personal",
            configDirectoryPath: "/tmp/claude-personal",
            profileID: "personal"
        )
        let codexResult = await store.addAccountProfile(
            providerKey: "codex",
            label: "Work Codex",
            configDirectoryPath: "/tmp/codex-work",
            profileID: "codex-work"
        )
        XCTAssertNoThrow(try claudeResult.get())
        XCTAssertNoThrow(try codexResult.get())
        XCTAssertEqual(store.accountProfiles.count, 2)
    }

    @MainActor
    func testSaveAPIKeyAndTestProfilePostOptOutNoticeWhenKeychainDisabled() async throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let keychain = SpyAccountProfileKeyStore()
        let store = Store(service: makeService(keychain: keychain, defaults: defaults), defaults: defaults)
        let created = try await store.addAccountProfile(
            providerKey: "z.ai",
            label: "Work",
            apiKey: "initial-secret",
            profileID: "work"
        ).get()
        store.setDisableKeychainAccess(true)

        let saved = await store.saveAccountProfileAPIKey("replacement-secret", forProfileID: created.id)
        XCTAssertFalse(saved)
        XCTAssertEqual(keychain.saveCalls.count, 1)
        XCTAssertEqual(
            store.profileStatusNotices[created.id]?.message,
            L("Keychain access is disabled. Enable Keychain access to save API keys.")
        )

        store.testAccountProfile(id: created.id)
        XCTAssertNil(store.testingProfileID)
        XCTAssertEqual(
            store.profileStatusNotices[created.id]?.message,
            L("Keychain access is disabled. Enable Keychain access to test this profile.")
        )

        store.setDisableKeychainAccess(false)
        let savedAfterReenable = await store.saveAccountProfileAPIKey("replacement-secret", forProfileID: created.id)
        XCTAssertTrue(savedAfterReenable)
        XCTAssertEqual(keychain.saveCalls.count, 2)
        XCTAssertTrue(store.hasKeychainAPIKey(forProfile: created))
    }

    @MainActor
    func testAccountProfileAddFormNoticeCopyHelpers() {
        XCTAssertEqual(
            AccountProfilesSectionView.keychainDisabledNoticeMessage(hasEnvironmentOverride: false, chinese: false),
            "Enable Keychain access above to save keys in macOS Keychain"
        )
        XCTAssertEqual(
            AccountProfilesSectionView.keychainDisabledNoticeMessage(hasEnvironmentOverride: true, chinese: false),
            "Keychain access is disabled by ZMETER_DISABLE_KEYCHAIN_ACCESS. " +
                "Unset it to save keys in macOS Keychain."
        )
        XCTAssertTrue(
            AccountProfilesSectionView.keychainDisabledNoticeMessage(hasEnvironmentOverride: true, chinese: true)
                .contains("ZMETER_DISABLE_KEYCHAIN_ACCESS")
        )
    }

    @MainActor
    func testAccountProfileRowSubtitleCopyHelpers() {
        XCTAssertEqual(
            AccountProfileRowView.keychainSubtitle(
                hasSavedKey: false,
                isKeychainAccessDisabled: true,
                chinese: false
            ),
            "Keychain access disabled"
        )
        XCTAssertEqual(
            AccountProfileRowView.keychainSubtitle(
                hasSavedKey: true,
                isKeychainAccessDisabled: true,
                chinese: true
            ),
            "钥匙串访问已禁用"
        )
        XCTAssertEqual(
            AccountProfileRowView.keychainSubtitle(
                hasSavedKey: true,
                isKeychainAccessDisabled: false,
                chinese: false
            ),
            "Saved in Keychain"
        )
        XCTAssertEqual(
            AccountProfileRowView.keychainSubtitle(
                hasSavedKey: false,
                isKeychainAccessDisabled: false,
                chinese: false
            ),
            "No key saved"
        )
    }
}
