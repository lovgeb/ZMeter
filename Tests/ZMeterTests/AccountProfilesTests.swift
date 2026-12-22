import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
@testable import ZMeterShared

final class AccountProfilesTests: XCTestCase {
    private final class InMemoryProfileKeyStore: APIKeyStoring, @unchecked Sendable {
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

        func allAccounts() -> Set<String> {
            lock.lock()
            defer { lock.unlock() }
            return Set(storage.keys)
        }
    }

    private func makeQuota(
        provider: String,
        session: Double? = 80,
        weekly: Double? = 60,
        accountKey: String? = nil,
        accountLabel: String? = nil,
        sessionResetsAt: Date? = nil,
        weeklyResetsAt: Date? = nil
    ) -> ProviderQuota {
        ProviderQuota(
            provider: provider,
            accountKey: accountKey,
            accountLabel: accountLabel,
            plan: "Pro",
            sessionRemainingPercent: session,
            sessionResetsAt: sessionResetsAt,
            weeklyRemainingPercent: weekly,
            weeklyResetsAt: weeklyResetsAt,
            metrics: []
        )
    }

    private func makeIsolatedDefaults() throws -> (UserDefaults, String) {
        let suite = "ZMeterTests.AccountProfiles.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (defaults, suite)
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-profile-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    // MARK: - Model & Persistence

    func testAccountProfileIdentifiersAndPersistenceRoundTrip() throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let claudeProfile = AccountProfile(
            id: "work-1",
            providerKey: "Claude Code",
            label: "Work",
            isPaused: false,
            credentialSource: .configDirectoryPath("/Users/test/.claude-work")
        )
        let codexProfile = AccountProfile(
            id: "team_2",
            providerKey: "codex",
            label: "Team",
            isPaused: true,
            credentialSource: .configDirectoryPath("/Users/test/.codex-team")
        )
        let zaiProfile = AccountProfile(
            id: "client",
            providerKey: "z.ai",
            label: "Client",
            isPaused: false,
            credentialSource: .keychainSlot(KeychainStore.glmAccount(forProfileID: "client"))
        )

        XCTAssertEqual(claudeProfile.providerKey, "claude")
        XCTAssertEqual(claudeProfile.accountKey, "claude:work-1")
        XCTAssertEqual(claudeProfile.displayTitle, "Claude · Work")
        XCTAssertEqual(AccountProfile.configEnvironmentVariable(for: "claude"), "CLAUDE_CONFIG_DIR")
        XCTAssertEqual(AccountProfile.configEnvironmentVariable(for: "codex"), "CODEX_HOME")
        XCTAssertNil(AccountProfile.configEnvironmentVariable(for: "z.ai"))
        XCTAssertTrue(AccountProfile.supportsKeychainSlot(for: "z.ai"))
        XCTAssertFalse(AccountProfile.supportsKeychainSlot(for: "claude"))

        AccountProfilePersistence.save([claudeProfile, codexProfile, zaiProfile], to: defaults)
        let loaded = AccountProfilePersistence.load(from: defaults)
        XCTAssertEqual(loaded, [claudeProfile, codexProfile, zaiProfile])
    }

    func testKeychainProfileSlotIsolationPreservesLegacyAccount() {
        XCTAssertEqual(KeychainStore.glmAccount, "z.ai-glm-api-key")
        XCTAssertEqual(KeychainStore.glmAccount(forProfileID: "work"), "z.ai-glm-api-key.work")
        XCTAssertEqual(KeychainStore.glmAccount(forProfileID: "  "), KeychainStore.glmAccount)

        let keychain = InMemoryProfileKeyStore()
        XCTAssertTrue(keychain.saveKey("default-secret", account: KeychainStore.glmAccount))
        XCTAssertTrue(keychain.saveKey("work-secret", account: KeychainStore.glmAccount(forProfileID: "work")))
        XCTAssertTrue(keychain.saveKey("alt-secret", account: KeychainStore.glmAccount(forProfileID: "alt")))

        XCTAssertEqual(keychain.readKey(account: KeychainStore.glmAccount), "default-secret")
        XCTAssertEqual(keychain.readKey(account: KeychainStore.glmAccount(forProfileID: "work")), "work-secret")
        XCTAssertEqual(keychain.readKey(account: KeychainStore.glmAccount(forProfileID: "alt")), "alt-secret")
    }

    func testZaiProfilePersistenceNeverWritesSecretToUserDefaults() throws {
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
        let secret = "zai-super-secret-token-987654"

        let created = store.addAccountProfile(
            providerKey: "z.ai",
            label: "Enterprise",
            apiKey: secret,
            profileID: "ent"
        )
        XCTAssertNotNil(created)
        XCTAssertEqual(
            keychain.readKey(account: KeychainStore.glmAccount(forProfileID: "ent")),
            secret
        )

        // Verify the secret never appears in any persisted UserDefaults value.
        let dump = String(describing: defaults.dictionaryRepresentation())
        XCTAssertFalse(dump.contains(secret))
        if let rawData = defaults.data(forKey: AccountProfilePersistence.storageKey),
           let rawString = String(data: rawData, encoding: .utf8)
        {
            XCTAssertFalse(rawString.contains(secret))
            XCTAssertTrue(rawString.contains("z.ai-glm-api-key.ent"))
        } else {
            XCTFail("Expected accountProfiles.v1 data in UserDefaults")
        }
    }

    // MARK: - ProviderQuota & QuotaParser

    func testProviderQuotaLegacyDecodingAndMergeRetainsDistinctAccounts() throws {
        // Legacy JSON without accountKey / accountLabel decodes with accountKey == canonicalKey.
        let legacyJSON = """
        {
          "provider": "Claude Code",
          "plan": "Max",
          "sessionRemainingPercent": 72,
          "weeklyRemainingPercent": 54,
          "metrics": []
        }
        """
        let decoded = try JSONDecoder().decode(ProviderQuota.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.canonicalKey, "claude")
        XCTAssertEqual(decoded.accountKey, "claude")
        XCTAssertEqual(decoded.id, "claude")
        XCTAssertNil(decoded.accountLabel)
        XCTAssertEqual(decoded.displayTitle, "Claude")

        let workProfile = AccountProfile(
            id: "work",
            providerKey: "claude",
            label: "Work",
            credentialSource: .configDirectoryPath("/tmp/claude-work")
        )
        let workQuota = makeQuota(provider: "Claude Code", session: 41, weekly: 33)
            .withAccount(profile: workProfile)
        XCTAssertEqual(workQuota.canonicalKey, "claude")
        XCTAssertEqual(workQuota.accountKey, "claude:work")
        XCTAssertEqual(workQuota.id, "claude:work")
        XCTAssertEqual(workQuota.accountLabel, "Work")
        XCTAssertEqual(workQuota.displayTitle, "Claude · Work")

        let merged = QuotaParser.merge(tokscale: [decoded, workQuota], omp: [])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(Set(merged.map(\.accountKey)), Set(["claude", "claude:work"]))
        XCTAssertEqual(QuotaParser.providerKey(fromAccountKey: "claude:work"), "claude")
        XCTAssertEqual(QuotaParser.profileID(fromAccountKey: "claude:work"), "work")
        XCTAssertNil(QuotaParser.profileID(fromAccountKey: "claude"))
    }

    // MARK: - QuotaDisplaySettings & StatusBarQuotaMode

    func testQuotaDisplaySettingsSupportsTwoProfilesOfSameProviderWithDistinctStyles() throws {
        let legacyJSON = """
        {
          "style": "rings",
          "readout": "percent",
          "statusBarProviderKeys": ["Claude Code", "codex"],
          "todayCardProviderKeys": ["z.ai"],
          "hiddenProviderKeys": [],
          "providerStyles": {"Claude Code": "ringsRainbow"}
        }
        """
        let legacy = try JSONDecoder().decode(QuotaDisplaySettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(legacy.statusBarProviderKeys, ["claude", "codex"])
        XCTAssertEqual(legacy.providerStyles["claude"], .ringsRainbow)

        var settings = QuotaDisplaySettings(
            style: .rings,
            statusBarProviderKeys: ["claude", "claude:work"],
            providerStyles: [
                "claude": .ringsRainbow,
                "claude:work": .bars
            ]
        )
        XCTAssertEqual(settings.statusBarProviderKeys, ["claude", "claude:work"])
        XCTAssertEqual(settings.resolvedStyle(for: "claude"), .ringsRainbow)
        XCTAssertEqual(settings.resolvedStyle(for: "claude:work"), .bars)

        let defaultClaude = makeQuota(provider: "claude", session: 90, weekly: 80)
        let workClaude = makeQuota(
            provider: "claude",
            session: 40,
            weekly: 35,
            accountKey: "claude:work",
            accountLabel: "Work"
        )
        let resolved = StatusBarQuotaMode.resolve(
            quotas: [defaultClaude, workClaude],
            settings: settings
        )
        XCTAssertEqual(resolved.map(\.id), ["claude", "claude:work"])
        XCTAssertEqual(resolved.map(\.style), [.ringsRainbow, .bars])

        // Max 3 status bar slots still enforced across default + profiled accounts.
        XCTAssertTrue(settings.toggleStatusBar(providerKey: "codex"))
        XCTAssertEqual(settings.statusBarProviderKeys.count, QuotaDisplaySettings.maxStatusBarProviders)
        XCTAssertFalse(settings.toggleStatusBar(providerKey: "z.ai:alt"))

        // Deleting an account cleans all display settings references.
        settings.removeAccount("claude:work")
        XCTAssertEqual(settings.statusBarProviderKeys, ["claude", "codex"])
        XCTAssertNil(settings.providerStyles["claude:work"])
    }

    // MARK: - Alerts & Notification Titles

    func testQuotaAlertsTrackIndependentHysteresisPerAccountAndIncludeLabel() {
        var evaluator = QuotaAlertEvaluator()
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        let sessionReset = baseDate.addingTimeInterval(3600)
        let settings = QuotaDisplaySettings(alertsEnabled: true, lowThresholdPercent: 15, notifyOnReset: true)

        let defaultHigh = makeQuota(provider: "claude", session: 50, weekly: 70, sessionResetsAt: sessionReset)
        let workHigh = makeQuota(
            provider: "claude",
            session: 40,
            weekly: 60,
            accountKey: "claude:work",
            accountLabel: "Work",
            sessionResetsAt: sessionReset
        )

        // Baseline establishes independent state for both accounts.
        XCTAssertTrue(
            evaluator.evaluate(quotas: [defaultHigh, workHigh], settings: settings, now: baseDate).isEmpty
        )

        // Only claude:work crosses below threshold.
        let workLow = makeQuota(
            provider: "claude",
            session: 12,
            weekly: 60,
            accountKey: "claude:work",
            accountLabel: "Work",
            sessionResetsAt: sessionReset
        )
        let events = evaluator.evaluate(
            quotas: [defaultHigh, workLow],
            settings: settings,
            now: baseDate.addingTimeInterval(300)
        )
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.accountKey, "claude:work")
        XCTAssertEqual(events.first?.accountLabel, "Work")
        XCTAssertEqual(events.first?.displayName, "Claude · Work")

        if let event = events.first {
            let en = QuotaNotificationContentBuilder.makeContent(for: event, now: baseDate, chinese: false)
            XCTAssertTrue(en.title.contains("Claude · Work"))
            let zh = QuotaNotificationContentBuilder.makeContent(for: event, now: baseDate, chinese: true)
            XCTAssertTrue(zh.title.contains("Claude · Work"))
        }

        // Default claude still fires independently when it later crosses below threshold.
        let defaultLow = makeQuota(provider: "claude", session: 10, weekly: 70, sessionResetsAt: sessionReset)
        let secondEvents = evaluator.evaluate(
            quotas: [defaultLow, workLow],
            settings: settings,
            now: baseDate.addingTimeInterval(600)
        )
        XCTAssertEqual(secondEvents.map(\.accountKey), ["claude"])

        // Clearing claude:work resets its state without disturbing default claude.
        evaluator.clearAccount("claude:work")
        let afterClear = evaluator.evaluate(
            quotas: [defaultLow, workLow],
            settings: settings,
            now: baseDate.addingTimeInterval(900)
        )
        XCTAssertTrue(afterClear.isEmpty)
    }

    // MARK: - TokscaleService Profile Polling & Environment Injection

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

    func testFetchQuotaPollsActiveProfilesWithIsolatedEnvAndSkipsPaused() throws {
        let dir = try makeTempDir()
        let fakeScript = dir.appending(component: "fake-tokscale")
        let logFile = dir.appending(component: "invocations.log")
        let logPath = logFile.path(percentEncoded: false)
        let script = """
        #!/bin/sh
        echo "CLAUDE=${CLAUDE_CONFIG_DIR:-}|CODEX=${CODEX_HOME:-}|GLM=${GLM_API_KEY:-}" >> "\(logPath)"
        if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
          cat <<'EOF'
        {"providers":[{"provider":"claude","plan":"Max",\
        "session":{"remainingPercent":35},"weekly":{"remainingPercent":45}}]}
        EOF
        elif [ -n "${CODEX_HOME:-}" ]; then
          cat <<'EOF'
        {"providers":[{"provider":"codex","plan":"Plus",\
        "session":{"remainingPercent":25},"weekly":{"remainingPercent":55}}]}
        EOF
        elif [ "${GLM_API_KEY:-}" = "alt-zai-key" ]; then
          cat <<'EOF'
        {"providers":[{"provider":"z.ai","plan":"Pro",\
        "session":{"remainingPercent":65},"weekly":{"remainingPercent":75}}]}
        EOF
        else
          cat <<'EOF'
        {"providers":[{"provider":"claude","plan":"Pro",\
        "session":{"remainingPercent":90},"weekly":{"remainingPercent":85}}]}
        EOF
        fi
        """
        try script.write(to: fakeScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fakeScript.path(percentEncoded: false)
        )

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

        let claudeWorkDir = dir.appending(component: "claude-work").path(percentEncoded: false)
        let codexTeamDir = dir.appending(component: "codex-team").path(percentEncoded: false)
        let pausedDir = dir.appending(component: "claude-paused").path(percentEncoded: false)

        let profiles = [
            AccountProfile(
                id: "work",
                providerKey: "claude",
                label: "Work",
                isPaused: false,
                credentialSource: .configDirectoryPath(claudeWorkDir)
            ),
            AccountProfile(
                id: "team",
                providerKey: "codex",
                label: "Team",
                isPaused: false,
                credentialSource: .configDirectoryPath(codexTeamDir)
            ),
            AccountProfile(
                id: "alt",
                providerKey: "z.ai",
                label: "Alt",
                isPaused: false,
                credentialSource: .keychainSlot(altZaiSlot)
            ),
            AccountProfile(
                id: "paused",
                providerKey: "claude",
                label: "Paused",
                isPaused: true,
                credentialSource: .configDirectoryPath(pausedDir)
            )
        ]

        let expectation = expectation(description: "fetchQuota completes")
        var fetchedQuotas: [ProviderQuota] = []
        service.fetchQuota(profiles: profiles) { result in
            if case let .success(quotas) = result {
                fetchedQuotas = quotas
            }
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 10.0)

        let byAccount = Dictionary(uniqueKeysWithValues: fetchedQuotas.map { ($0.accountKey, $0) })
        XCTAssertEqual(byAccount["claude"]?.sessionRemainingPercent, 90)
        XCTAssertEqual(byAccount["claude:work"]?.sessionRemainingPercent, 35)
        XCTAssertEqual(byAccount["claude:work"]?.accountLabel, "Work")
        XCTAssertEqual(byAccount["codex:team"]?.sessionRemainingPercent, 25)
        XCTAssertEqual(byAccount["codex:team"]?.accountLabel, "Team")
        XCTAssertEqual(byAccount["z.ai:alt"]?.sessionRemainingPercent, 65)
        XCTAssertEqual(byAccount["z.ai:alt"]?.accountLabel, "Alt")
        XCTAssertNil(byAccount["claude:paused"])

        let logContents = try String(contentsOf: logFile, encoding: .utf8)
        XCTAssertTrue(logContents.contains("CLAUDE=\(claudeWorkDir)"))
        XCTAssertTrue(logContents.contains("CODEX=\(codexTeamDir)"))
        XCTAssertTrue(logContents.contains("GLM=alt-zai-key"))
        XCTAssertFalse(logContents.contains(pausedDir))
    }

    // MARK: - Store Lifecycle (Pause, Rename, Delete)

    func testStoreProfileRenamePauseAndDeleteLifecycle() throws {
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

        guard let profile = store.addAccountProfile(
            providerKey: "z.ai",
            label: "Personal",
            apiKey: "zai-personal-key",
            profileID: "personal"
        ) else {
            return XCTFail("Failed to add profile")
        }

        let slot = KeychainStore.glmAccount(forProfileID: "personal")
        XCTAssertTrue(keychain.hasKey(account: slot))

        // Seed live quota and pin the profile in status bar settings.
        store.quotas = [
            makeQuota(provider: "z.ai", session: 50, weekly: 60).withAccount(profile: profile)
        ]
        var settings = store.quotaSettings
        settings.statusBarProviderKeys = [profile.accountKey]
        settings.providerStyles[profile.accountKey] = .bars
        store.applyQuotaSettings(settings)

        // Rename updates both stored profile and live quota label.
        store.renameAccountProfile(id: profile.id, label: "Studio")
        XCTAssertEqual(store.accountProfiles.first?.label, "Studio")
        XCTAssertEqual(store.quotas.first?.accountLabel, "Studio")

        // Pause hides live quota while preserving Keychain key and profile configuration.
        store.setAccountProfilePaused(true, id: profile.id)
        XCTAssertTrue(store.accountProfiles.first?.isPaused == true)
        XCTAssertTrue(store.quotas.isEmpty)
        XCTAssertTrue(keychain.hasKey(account: slot))

        // Delete removes profile, deletes Keychain slot, and cleans QuotaDisplaySettings.
        store.deleteAccountProfile(id: profile.id)
        XCTAssertTrue(store.accountProfiles.isEmpty)
        XCTAssertFalse(keychain.hasKey(account: slot))
        XCTAssertFalse(store.quotaSettings.statusBarProviderKeys.contains(profile.accountKey))
        XCTAssertNil(store.quotaSettings.providerStyles[profile.accountKey])
    }
}
