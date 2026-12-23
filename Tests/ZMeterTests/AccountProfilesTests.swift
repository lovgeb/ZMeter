import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
@testable import ZMeterShared

final class AccountProfilesTests: XCTestCase {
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
        XCTAssertEqual(claudeProfile.displayTitle, "Claude (Work)")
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

    @MainActor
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
        XCTAssertEqual(keychain.readKey(account: KeychainStore.glmAccount(forProfileID: "ent")), secret)

        let dump = String(describing: defaults.dictionaryRepresentation())
        XCTAssertFalse(dump.contains(secret))
        let rawData = try XCTUnwrap(defaults.data(forKey: AccountProfilePersistence.defaultsKey))
        let rawString = try XCTUnwrap(String(bytes: rawData, encoding: .utf8))
        XCTAssertFalse(rawString.contains(secret))
        XCTAssertTrue(rawString.contains("z.ai-glm-api-key.ent"))
    }

    func testProviderQuotaLegacyDecodingAndMergeRetainsDistinctAccounts() throws {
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
        XCTAssertEqual(decoded.displayTitle, "Claude Code")

        let workProfile = AccountProfile(
            id: "work",
            providerKey: "claude",
            label: "Work",
            credentialSource: .configDirectoryPath("/tmp/claude-work")
        )
        let workQuota = makeQuota(provider: "Claude", session: 41, weekly: 33)
            .withAccount(profile: workProfile)
        XCTAssertEqual(workQuota.canonicalKey, "claude")
        XCTAssertEqual(workQuota.accountKey, "claude:work")
        XCTAssertEqual(workQuota.id, "claude:work")
        XCTAssertEqual(workQuota.accountLabel, "Work")
        XCTAssertEqual(workQuota.displayTitle, "Claude (Work)")

        let merged = QuotaParser.merge(tokscale: [decoded, workQuota], omp: [])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(Set(merged.map(\.accountKey)), Set(["claude", "claude:work"]))
        XCTAssertEqual(QuotaParser.providerKey(fromAccountKey: "claude:work"), "claude")
        XCTAssertEqual(QuotaParser.profileID(fromAccountKey: "claude:work"), "work")
        XCTAssertNil(QuotaParser.profileID(fromAccountKey: "claude"))
    }

    func testQuotaDisplaySettingsSupportsTwoProfilesOfSameProviderWithDistinctStyles() throws {
        let legacyJSON = """
        {
          "statusBarStyle": "rings",
          "readoutMode": "percent",
          "statusBarProviderKeys": ["Claude Code", "codex"],
          "todayCardProviderKeys": ["z.ai"],
          "hiddenProviderKeys": [],
          "providerStyles": {"Claude Code": "rainbowRings"}
        }
        """
        let legacy = try JSONDecoder().decode(QuotaDisplaySettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(legacy.statusBarProviderKeys, ["claude", "codex"])
        XCTAssertEqual(legacy.providerStyles["claude"], .rainbowRings)

        var settings = QuotaDisplaySettings(
            statusBarStyle: .rings,
            providerStyles: ["claude": .rainbowRings, "claude:work": .bars],
            statusBarProviderKeys: ["claude", "claude:work"],
            hasCustomized: true
        )
        XCTAssertEqual(settings.statusBarProviderKeys, ["claude", "claude:work"])
        XCTAssertEqual(settings.resolvedStyle(forProvider: "claude"), .rainbowRings)
        XCTAssertEqual(settings.resolvedStyle(forProvider: "claude:work"), .bars)

        let defaultClaude = makeQuota(provider: "Claude", session: 90, weekly: 80)
        let workClaude = makeQuota(
            provider: "Claude",
            session: 40,
            weekly: 35,
            accountKey: "claude:work",
            accountLabel: "Work"
        )
        let resolved = StatusBarQuotaMode.resolve(from: [defaultClaude, workClaude], settings: settings)
        XCTAssertEqual(resolved.items.map(\.id), ["claude", "claude:work"])
        XCTAssertEqual(resolved.items.map(\.style), [.rainbowRings, .bars])

        let codexQuota = makeQuota(provider: "Codex", session: 55, weekly: 50)
        let zaiAltQuota = makeQuota(
            provider: "Z.ai",
            session: 70,
            weekly: 65,
            accountKey: "z.ai:alt",
            accountLabel: "Alt"
        )
        let allDetected = [defaultClaude, workClaude, codexQuota, zaiAltQuota]
        settings.toggleStatusBarProvider("codex", detected: allDetected)
        XCTAssertEqual(settings.statusBarProviderKeys, ["claude", "claude:work", "codex"])
        XCTAssertEqual(settings.statusBarProviderKeys.count, QuotaDisplaySettings.maxStatusBarProviders)
        settings.toggleStatusBarProvider("z.ai:alt", detected: allDetected)
        XCTAssertFalse(settings.statusBarProviderKeys.contains("z.ai:alt"))

        settings.removeAccount("claude:work")
        XCTAssertEqual(settings.statusBarProviderKeys, ["claude", "codex"])
        XCTAssertNil(settings.providerStyles["claude:work"])
    }

    func testQuotaAlertsTrackIndependentHysteresisPerAccountAndIncludeLabel() {
        var evaluator = QuotaAlertEvaluator()
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        let sessionReset = baseDate.addingTimeInterval(3600)
        let settings = QuotaDisplaySettings(alertsEnabled: true, lowThresholdPercent: 15, notifyOnReset: true)

        let defaultHigh = makeQuota(provider: "Claude", session: 50, weekly: 70, sessionResetsAt: sessionReset)
        let workHigh = makeQuota(
            provider: "Claude",
            session: 40,
            weekly: 60,
            accountKey: "claude:work",
            accountLabel: "Work",
            sessionResetsAt: sessionReset
        )
        XCTAssertTrue(evaluator.evaluate(quotas: [defaultHigh, workHigh], settings: settings, now: baseDate).isEmpty)

        let workLow = makeQuota(
            provider: "Claude",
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
        XCTAssertEqual(events.map(\.accountKey), ["claude:work"])
        XCTAssertEqual(events.first?.displayName, "Claude (Work)")

        if let event = events.first {
            let enContent = QuotaNotificationContentBuilder.content(for: event, chinese: false)
            XCTAssertTrue(enContent.title.contains("Claude (Work)"))
            let zhContent = QuotaNotificationContentBuilder.content(for: event, chinese: true)
            XCTAssertTrue(zhContent.title.contains("Claude (Work)"))
        }

        let defaultLow = makeQuota(provider: "Claude", session: 10, weekly: 70, sessionResetsAt: sessionReset)
        let secondEvents = evaluator.evaluate(
            quotas: [defaultLow, workLow],
            settings: settings,
            now: baseDate.addingTimeInterval(600)
        )
        XCTAssertEqual(secondEvents.map(\.accountKey), ["claude"])

        evaluator.clearAccount("claude:work")
        let afterClear = evaluator.evaluate(
            quotas: [defaultLow, workLow],
            settings: settings,
            now: baseDate.addingTimeInterval(900)
        )
        XCTAssertTrue(afterClear.isEmpty)
    }
}
