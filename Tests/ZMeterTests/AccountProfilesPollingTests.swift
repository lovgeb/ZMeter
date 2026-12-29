import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class InMemoryProfileKeyStore: APIKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    func readKey(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[account]
    }

    func saveKey(_ key: String, account: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        storage[account] = trimmed
        return true
    }

    func deleteKey(account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: account)
        return true
    }

    func hasKey(account: String) -> Bool {
        readKey(account: account) != nil
    }
}

final class AccountProfilesPollingTests: XCTestCase {
    private func makeIsolatedDefaults() throws -> (UserDefaults, String) {
        let suite = "ZMeterTests.AccountProfilesPolling.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (defaults, suite)
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-profile-polling-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func writeFakeTokscaleScript(in dir: URL, logFile: URL) throws -> URL {
        let fakeScript = dir.appending(component: "fake-tokscale")
        let logPath = logFile.path(percentEncoded: false)
        let script = """
        #!/bin/sh
        echo "CLAUDE=${CLAUDE_CONFIG_DIR:-}|CODEX=${CODEX_HOME:-}|GLM=${GLM_API_KEY:-}" >> "\(logPath)"
        if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
          echo '[{"provider":"Claude","plan":"Max","metrics":[{"label":"5-hour","remaining_percent":35}]}]'
        elif [ -n "${CODEX_HOME:-}" ]; then
          echo '[{"provider":"Codex","plan":"Plus","metrics":[{"label":"5-hour","remaining_percent":25}]}]'
        elif [ "${GLM_API_KEY:-}" = "alt-zai-key" ]; then
          echo '[{"provider":"Z.ai","plan":"Pro","metrics":[{"label":"5-hour","remaining_percent":65}]}]'
        else
          echo '[{"provider":"Claude","plan":"Pro","metrics":[{"label":"5-hour","remaining_percent":90}]}]'
        fi
        """
        try script.write(to: fakeScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fakeScript.path(percentEncoded: false)
        )
        return fakeScript
    }

    func testExtraEnvironmentForProfiles() throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let keychain = InMemoryProfileKeyStore()
        let zaiSlot = KeychainStore.glmAccount(forProfileID: "alt")
        XCTAssertTrue(keychain.saveKey("alt-zai-secret", account: zaiSlot))

        let service = TokscaleService(
            keychain: keychain,
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil }
        )

        let claude = AccountProfile(
            id: "work",
            providerKey: "claude",
            label: "Work",
            credentialSource: .configDirectoryPath("/Users/dev/.claude-work")
        )
        XCTAssertEqual(service.extraEnvironment(for: claude), ["CLAUDE_CONFIG_DIR": "/Users/dev/.claude-work"])

        let codex = AccountProfile(
            id: "team",
            providerKey: "codex",
            label: "Team",
            credentialSource: .configDirectoryPath("/Users/dev/.codex-team")
        )
        XCTAssertEqual(service.extraEnvironment(for: codex), ["CODEX_HOME": "/Users/dev/.codex-team"])

        let zai = AccountProfile(
            id: "alt",
            providerKey: "z.ai",
            label: "Alt",
            credentialSource: .keychainSlot(zaiSlot)
        )
        XCTAssertEqual(
            service.extraEnvironment(for: zai),
            ["GLM_API_KEY": "alt-zai-secret", "ZAI_API_KEY": "alt-zai-secret"]
        )

        let missingZai = AccountProfile(
            id: "missing",
            providerKey: "z.ai",
            label: "Missing",
            credentialSource: .keychainSlot(KeychainStore.glmAccount(forProfileID: "missing"))
        )
        XCTAssertNil(service.extraEnvironment(for: missingZai))
    }

    private struct PollingFixture {
        let profiles: [AccountProfile]
        let claudeDir: String
        let codexDir: String
        let pausedDir: String
    }

    private func makePollingProfiles(dir: URL, altZaiSlot: String) -> PollingFixture {
        let claudeDir = dir.appending(component: "claude-work").path(percentEncoded: false)
        let codexDir = dir.appending(component: "codex-team").path(percentEncoded: false)
        let pausedDir = dir.appending(component: "claude-paused").path(percentEncoded: false)
        let profiles = [
            AccountProfile(
                id: "work", providerKey: "claude", label: "Work",
                credentialSource: .configDirectoryPath(claudeDir)
            ),
            AccountProfile(
                id: "team", providerKey: "codex", label: "Team",
                credentialSource: .configDirectoryPath(codexDir)
            ),
            AccountProfile(
                id: "alt", providerKey: "z.ai", label: "Alt",
                credentialSource: .keychainSlot(altZaiSlot)
            ),
            AccountProfile(
                id: "paused", providerKey: "claude", label: "Paused", isPaused: true,
                credentialSource: .configDirectoryPath(pausedDir)
            )
        ]
        return PollingFixture(profiles: profiles, claudeDir: claudeDir, codexDir: codexDir, pausedDir: pausedDir)
    }

    func testFetchQuotaPollsActiveProfilesWithIsolatedEnvAndSkipsPaused() throws {
        let dir = try makeTempDir()
        let logFile = dir.appending(component: "invocations.log")
        let fakeScript = try writeFakeTokscaleScript(in: dir, logFile: logFile)

        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let keychain = InMemoryProfileKeyStore()
        let altZaiSlot = KeychainStore.glmAccount(forProfileID: "alt")
        XCTAssertTrue(keychain.saveKey("alt-zai-key", account: altZaiSlot))

        let service = TokscaleService(
            keychain: keychain,
            userDefaults: defaults,
            tokscaleCandidatePaths: [fakeScript.path(percentEncoded: false)],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil }
        )

        let fixture = makePollingProfiles(dir: dir, altZaiSlot: altZaiSlot)
        let exp = expectation(description: "fetchQuota completes")
        var fetchedQuotas: [ProviderQuota] = []
        service.fetchQuota(profiles: fixture.profiles) { result in
            if case let .success(fetchResult) = result {
                fetchedQuotas = fetchResult.quotas
            }
            exp.fulfill()
        }
        wait(for: [exp], timeout: 10.0)

        let byAccount = Dictionary(uniqueKeysWithValues: fetchedQuotas.map { ($0.accountKey, $0) })
        XCTAssertEqual(byAccount["claude"]?.sessionRemainingPercent, 90)
        XCTAssertEqual(byAccount["claude:work"]?.sessionRemainingPercent, 35)
        XCTAssertEqual(byAccount["codex:team"]?.sessionRemainingPercent, 25)
        XCTAssertEqual(byAccount["z.ai:alt"]?.sessionRemainingPercent, 65)
        XCTAssertNil(byAccount["claude:paused"])

        let logContents = try String(contentsOf: logFile, encoding: .utf8)
        XCTAssertTrue(logContents.contains("CLAUDE=\(fixture.claudeDir)"))
        XCTAssertTrue(logContents.contains("CODEX=\(fixture.codexDir)"))
        XCTAssertTrue(logContents.contains("GLM=alt-zai-key"))
        XCTAssertFalse(logContents.contains(fixture.pausedDir))
    }

    @MainActor
    func testStoreProfileRenamePauseAndDeleteLifecycle() async throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let keychain = InMemoryProfileKeyStore()
        let service = TokscaleService(
            keychain: keychain,
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil }
        )
        let store = Store(service: service, defaults: defaults)

        let added = await store.addAccountProfile(
            providerKey: "z.ai",
            label: "Personal",
            apiKey: "zai-personal-key",
            profileID: "personal"
        )
        let profile = try XCTUnwrap(added)

        let slot = KeychainStore.glmAccount(forProfileID: "personal")
        XCTAssertTrue(keychain.hasKey(account: slot))
        XCTAssertTrue(store.hasKeychainAPIKey(forProfile: profile))

        let quota = ProviderQuota(
            provider: "Z.ai",
            plan: "Pro",
            sessionRemainingPercent: 50,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 60,
            weeklyResetsAt: nil,
            metrics: []
        ).withAccount(profile: profile)
        store.quotas = [quota]

        var settings = store.quotaSettings
        settings.statusBarProviderKeys = [profile.accountKey]
        settings.providerStyles[profile.accountKey] = .bars
        store.applyQuotaSettings(settings)

        store.renameAccountProfile(id: profile.id, label: "Studio")
        XCTAssertEqual(store.accountProfiles.first?.label, "Studio")
        XCTAssertEqual(store.quotas.first?.accountLabel, "Studio")

        store.setAccountProfilePaused(true, id: profile.id)
        XCTAssertTrue(store.accountProfiles.first?.isPaused == true)
        XCTAssertTrue(store.quotas.isEmpty)
        XCTAssertTrue(keychain.hasKey(account: slot))

        store.deleteAccountProfile(id: profile.id)
        XCTAssertTrue(store.accountProfiles.isEmpty)
        XCTAssertFalse(store.hasKeychainAPIKey(forProfile: profile))
        XCTAssertFalse(store.quotaSettings.statusBarProviderKeys.contains(profile.accountKey))
        XCTAssertNil(store.quotaSettings.providerStyles[profile.accountKey])
        try await waitUntilKeyDeleted(keychain: keychain, slot: slot)
    }

    @MainActor
    private func waitUntilKeyDeleted(keychain: InMemoryProfileKeyStore, slot: String) async throws {
        let deadline = Date().addingTimeInterval(5)
        while keychain.hasKey(account: slot), Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(keychain.hasKey(account: slot))
    }
}
