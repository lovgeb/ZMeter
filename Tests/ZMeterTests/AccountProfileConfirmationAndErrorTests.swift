import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private final class FailingSaveKeyStore: APIKeyStoring, @unchecked Sendable {
    func readKey(account _: String) -> String? { nil }
    func saveKey(_: String, account _: String) -> Bool { false }
    func deleteKey(account _: String) -> Bool { true }
    func hasKey(account _: String) -> Bool { false }
}

final class AccountProfileConfirmationAndErrorTests: XCTestCase {
    private func makeIsolatedDefaults() throws -> (UserDefaults, String) {
        let suite = "ZMeterTests.AccountProfileConfirm.\(UUID().uuidString)"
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
    func testAddAccountProfileKeychainFailureReturnsTypedErrorWithoutNoticeLeak() async throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let service = makeService(keychain: FailingSaveKeyStore(), defaults: defaults)
        let store = Store(service: service, defaults: defaults)

        let result = await store.addAccountProfile(
            providerKey: "z.ai",
            label: "Team",
            apiKey: "zai-secret-123",
            profileID: "team"
        )

        guard case let .failure(error) = result else {
            return XCTFail("Expected keychainSaveFailed error")
        }
        XCTAssertEqual(error, .keychainSaveFailed)
        XCTAssertTrue(error.localizedDescription(chinese: false).contains("Keychain"))
        XCTAssertTrue(store.accountProfiles.isEmpty)
        XCTAssertTrue(store.profileStatusNotices.isEmpty)
    }

    private func runProfileQuotaTest(
        service: TokscaleService,
        profile: AccountProfile
    ) -> Result<[ProviderQuota], Error>? {
        let exp = expectation(description: "profile quota test \(profile.id)")
        var captured: Result<[ProviderQuota], Error>?
        service.testProfileQuota(profile) { result in
            captured = result
            exp.fulfill()
        }
        wait(for: [exp], timeout: 3.0)
        return captured
    }

    func testProfileQuotaReturnsTypedFolderAndKeyErrorsInsteadOfNegativeExitCode() throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let service = makeService(keychain: InMemoryProfileKeyStore(), defaults: defaults)

        let emptyFolderProfile = AccountProfile(
            id: "empty-claude",
            providerKey: "claude",
            label: "Work",
            credentialSource: .configDirectoryPath("")
        )
        if case let .failure(error) = runProfileQuotaTest(service: service, profile: emptyFolderProfile) {
            XCTAssertEqual(error as? AccountProfileQuotaError, .missingConfigFolder(providerKey: "claude"))
        } else {
            XCTFail("Expected missingConfigFolder failure")
        }

        let missingPath = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-missing-\(UUID().uuidString)")
            .path(percentEncoded: false)
        let missingFolderProfile = AccountProfile(
            id: "missing-codex",
            providerKey: "codex",
            label: "Personal",
            credentialSource: .configDirectoryPath(missingPath)
        )
        if case let .failure(error) = runProfileQuotaTest(service: service, profile: missingFolderProfile) {
            XCTAssertEqual(error as? AccountProfileQuotaError, .configFolderNotFound(providerKey: "codex"))
        } else {
            XCTFail("Expected configFolderNotFound failure")
        }

        let missingKeyProfile = AccountProfile(
            id: "missing-zai",
            providerKey: "z.ai",
            label: "Team",
            credentialSource: .keychainSlot(KeychainStore.glmAccount(forProfileID: "missing-zai"))
        )
        if case let .failure(error) = runProfileQuotaTest(service: service, profile: missingKeyProfile) {
            XCTAssertEqual(error as? AccountProfileQuotaError, .missingAPIKey)
        } else {
            XCTFail("Expected missingAPIKey failure")
        }
    }

    @MainActor
    func testConciseQuotaErrorMessageForFolderProfilesAvoidsAPIKeyAndTimeoutCopy() {
        let folderSource = AccountProfileCredentialSource.configDirectoryPath("/tmp/nonexistent")

        let notFound = Store.conciseQuotaErrorMessage(
            from: AccountProfileQuotaError.configFolderNotFound(providerKey: "claude"),
            apiKeySource: .none,
            credentialSource: folderSource,
            chinese: false
        )
        XCTAssertEqual(notFound, "Config folder not found — choose a valid Claude folder.")
        XCTAssertFalse(notFound.lowercased().contains("api key"))
        XCTAssertFalse(notFound.lowercased().contains("timed out"))

        let authError = Store.conciseQuotaErrorMessage(
            from: TokscaleError.executionFailed(exitCode: 1, message: "401 Unauthorized"),
            apiKeySource: .none,
            credentialSource: folderSource,
            chinese: false
        )
        XCTAssertEqual(authError, "Quota authentication failed — check your config folder")
        XCTAssertFalse(authError.lowercased().contains("api key"))

        let genericError = Store.conciseQuotaErrorMessage(
            from: TokscaleError.executionFailed(exitCode: 2, message: "unreadable session"),
            apiKeySource: .none,
            credentialSource: folderSource,
            chinese: false
        )
        XCTAssertEqual(genericError, "Quota check failed — check your config folder")
        XCTAssertFalse(genericError.lowercased().contains("api key"))
    }

    @MainActor
    func testTwoStepInlineDeleteConfirmationArmsOneRowAtATime() async throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let keychain = InMemoryProfileKeyStore()
        let service = makeService(keychain: keychain, defaults: defaults)
        let store = Store(service: service, defaults: defaults)

        let first = try await store.addAccountProfile(
            providerKey: "z.ai",
            label: "Team",
            apiKey: "team-secret",
            profileID: "team"
        ).get()
        let second = try await store.addAccountProfile(
            providerKey: "claude",
            label: "Work",
            configDirectoryPath: "/tmp/claude-work",
            profileID: "work"
        ).get()

        var pendingID: String?
        XCTAssertFalse(AccountProfilesSectionView.confirmPendingDelete(first.id, pendingID: &pendingID, in: store))
        XCTAssertEqual(store.accountProfiles.count, 2)

        AccountProfilesSectionView.armPendingDelete(first.id, pendingID: &pendingID)
        XCTAssertEqual(pendingID, first.id)
        XCTAssertEqual(store.accountProfiles.count, 2)

        AccountProfilesSectionView.armPendingDelete(second.id, pendingID: &pendingID)
        XCTAssertEqual(pendingID, second.id)
        XCTAssertFalse(AccountProfilesSectionView.confirmPendingDelete(first.id, pendingID: &pendingID, in: store))

        AccountProfilesSectionView.cancelPendingDelete(pendingID: &pendingID)
        XCTAssertNil(pendingID)
        XCTAssertEqual(store.accountProfiles.count, 2)

        AccountProfilesSectionView.armPendingDelete(first.id, pendingID: &pendingID)
        XCTAssertTrue(AccountProfilesSectionView.confirmPendingDelete(first.id, pendingID: &pendingID, in: store))
        XCTAssertNil(pendingID)
        XCTAssertEqual(store.accountProfiles.map(\.id), [second.id])
    }

    @MainActor
    func testPlainConfigFolderLabelsAndKeyEditorCancel() {
        let claudeEn = AccountProfile.configFolderLabel(for: "claude", chinese: false)
        let codexEn = AccountProfile.configFolderLabel(for: "codex", chinese: false)
        XCTAssertEqual(claudeEn, "Claude config folder")
        XCTAssertEqual(codexEn, "Codex config folder")
        XCTAssertFalse(claudeEn.contains("CLAUDE_CONFIG_DIR"))
        XCTAssertFalse(codexEn.contains("CODEX_HOME"))

        var draft = "sk-draft-secret"
        var isEditing = true
        AccountProfileRowView.cancelKeyEdit(draft: &draft, isEditing: &isEditing)
        XCTAssertEqual(draft, "")
        XCTAssertFalse(isEditing)
    }

    func testPendingDeleteStateGenericTransitions() {
        var pending: String?
        var deleted: [String] = []
        XCTAssertFalse(PendingDeleteState.confirm("a", pendingID: &pending) { deleted.append("a") })
        PendingDeleteState.arm("a", pendingID: &pending)
        PendingDeleteState.arm("b", pendingID: &pending)
        XCTAssertEqual(pending, "b")
        XCTAssertFalse(PendingDeleteState.confirm("a", pendingID: &pending) { deleted.append("a") })
        PendingDeleteState.cancel(pendingID: &pending)
        XCTAssertNil(pending)

        let entryID = UUID()
        var pendingUUID: UUID?
        var confirmed = false
        PendingDeleteState.arm(entryID, pendingID: &pendingUUID)
        XCTAssertTrue(PendingDeleteState.confirm(entryID, pendingID: &pendingUUID) { confirmed = true })
        XCTAssertNil(pendingUUID)
        XCTAssertTrue(confirmed)
        XCTAssertTrue(deleted.isEmpty)
    }
}
