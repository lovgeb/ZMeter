import Foundation
import XCTest
@testable import ZMeterCore

final class HidePersonalInfoTests: XCTestCase {
    private func makeIsolatedDefaults() throws -> (suiteName: String, defaults: UserDefaults) {
        let suiteName = "com.zmeter.tests.hide-personal-info.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return (suiteName, defaults)
    }

    static func makeQuota(
        provider: String,
        canonicalKey: String,
        accountKey: String,
        accountLabel: String?,
        plan: String
    ) -> ProviderQuota {
        let metrics = [
            QuotaMetricItem(label: "5h", remainingPercent: 72, remainingLabel: nil, resetsAt: nil),
            QuotaMetricItem(label: "Weekly", remainingPercent: 55, remainingLabel: nil, resetsAt: nil)
        ]
        return ProviderQuota(
            provider: provider,
            canonicalKey: canonicalKey,
            accountKey: accountKey,
            accountLabel: accountLabel,
            plan: plan,
            sessionRemainingPercent: 72,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 55,
            weeklyResetsAt: nil,
            metrics: metrics
        )
    }

    func testQuotaDisplaySettingsDefaultsAndLegacyJSONDecoding() throws {
        XCTAssertFalse(QuotaDisplaySettings.default.hidePersonalInfo)

        var settings = QuotaDisplaySettings.default
        settings.setHidePersonalInfo(true)
        XCTAssertTrue(settings.hidePersonalInfo)
        XCTAssertTrue(settings.sanitized.hidePersonalInfo)

        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: encoded)
        XCTAssertTrue(decoded.hidePersonalInfo)

        let legacyJSON = Data(#"{"statusBarStyle":"rings","hasCustomized":true}"#.utf8)
        let legacyDecoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: legacyJSON)
        XCTAssertFalse(legacyDecoded.hidePersonalInfo)
    }

    func testPortablePreferencesPreservesHidePersonalInfoAndDecodesLegacyBundles() throws {
        let (_, sourceDefaults) = try makeIsolatedDefaults()
        let (_, destDefaults) = try makeIsolatedDefaults()

        var sourceSettings = QuotaDisplaySettings.default
        sourceSettings.setHidePersonalInfo(true)
        sourceSettings.setLocalAPIEnabled(true)
        sourceSettings.setLocalAPIPort(22222)
        QuotaDisplayPersistence.save(sourceSettings, to: sourceDefaults)

        let exported = PortablePreferencesStore.exportBundle(from: sourceDefaults)
        XCTAssertEqual(exported.schemaVersion, PortablePreferencesBundle.currentSchemaVersion)
        XCTAssertTrue(exported.quotaSettings.hidePersonalInfo)
        XCTAssertFalse(exported.quotaSettings.localAPIEnabled)

        let encoded = try PortablePreferencesStore.encode(exported)
        let decoded = try PortablePreferencesStore.decode(from: encoded)
        XCTAssertTrue(decoded.quotaSettings.hidePersonalInfo)

        var destLocal = QuotaDisplaySettings.default
        destLocal.setLocalAPIEnabled(true)
        destLocal.setLocalAPIPort(23456)
        QuotaDisplayPersistence.save(destLocal, to: destDefaults)

        let applied = try PortablePreferencesStore.applyBundle(decoded, into: destDefaults)
        XCTAssertTrue(applied.quotaSettings.hidePersonalInfo)
        XCTAssertTrue(applied.quotaSettings.localAPIEnabled)
        XCTAssertEqual(applied.quotaSettings.localAPIPort, 23456)

        let legacyPayload = Data(#"{"schemaVersion":1,"quotaSettings":{},"subscriptions":{}}"#.utf8)
        let legacyBundle = try PortablePreferencesStore.decode(from: legacyPayload)
        XCTAssertFalse(legacyBundle.quotaSettings.hidePersonalInfo)
    }

    func testProviderQuotaDisplayTitleAndPlanRedaction() {
        let claudeWork = Self.makeQuota(
            provider: "Claude", canonicalKey: "claude", accountKey: "claude", accountLabel: "Work", plan: "Max 20x"
        )
        let claudePersonal = Self.makeQuota(
            provider: "Claude",
            canonicalKey: "claude",
            accountKey: "claude::personal",
            accountLabel: "Personal",
            plan: "Pro"
        )
        let codexSolo = Self.makeQuota(
            provider: "Codex", canonicalKey: "codex", accountKey: "codex", accountLabel: "alice@example.com",
            plan: "Team"
        )
        let allQuotas = [claudeWork, claudePersonal, codexSolo]

        XCTAssertEqual(claudeWork.displayTitle(in: allQuotas, hidePersonalInfo: false), "Claude (Work)")
        XCTAssertEqual(claudeWork.headerTitle(in: allQuotas, hidePersonalInfo: false), "Claude (Work) · Max 20x")
        XCTAssertEqual(claudeWork.visiblePlan(hidePersonalInfo: false), "Max 20x")

        XCTAssertEqual(claudeWork.displayTitle(in: allQuotas, hidePersonalInfo: true), "Claude #1")
        XCTAssertEqual(claudePersonal.displayTitle(in: allQuotas, hidePersonalInfo: true), "Claude #2")
        XCTAssertEqual(codexSolo.displayTitle(in: allQuotas, hidePersonalInfo: true), "Codex")
        XCTAssertEqual(claudeWork.headerTitle(in: allQuotas, hidePersonalInfo: true), "Claude #1")
        XCTAssertNil(claudeWork.visiblePlan(hidePersonalInfo: true))
    }

    func testAccountProfileDisplayTitleRedaction() {
        let work = AccountProfile(
            id: "work-id", providerKey: "claude", label: "Work",
            credentialSource: .configDirectoryPath("/Users/alice/.claude-work")
        )
        let personal = AccountProfile(
            id: "personal-id", providerKey: "claude", label: "Personal",
            credentialSource: .configDirectoryPath("/Users/alice/.claude-personal")
        )
        let soloCodex = AccountProfile(
            id: "codex-id", providerKey: "codex", label: "Team",
            credentialSource: .configDirectoryPath("/Users/alice/.codex-team")
        )
        let allProfiles = [work, personal, soloCodex]

        XCTAssertEqual(
            PersonalInfoRedaction.displayTitle(for: work, in: allProfiles, hidePersonalInfo: false),
            "Claude (Work)"
        )
        XCTAssertEqual(
            PersonalInfoRedaction.displayTitle(for: work, in: allProfiles, hidePersonalInfo: true),
            "Claude #1"
        )
        XCTAssertEqual(
            PersonalInfoRedaction.displayTitle(for: personal, in: allProfiles, hidePersonalInfo: true),
            "Claude #2"
        )
        XCTAssertEqual(
            PersonalInfoRedaction.displayTitle(for: soloCodex, in: allProfiles, hidePersonalInfo: true),
            "Codex"
        )
    }

    func testConfigFolderRedaction() {
        let visiblePath = PersonalInfoRedaction.configFolderDisplayPath(
            "/Users/alice/.claude-work", abbreviate: { _ in "~/.claude-work" }, hidePersonalInfo: false, chinese: false
        )
        XCTAssertEqual(visiblePath, "~/.claude-work")
        XCTAssertEqual(
            PersonalInfoRedaction.configFolderDisplayPath(
                "/Users/alice/.claude-work", abbreviate: { _ in "~/.claude-work" }, hidePersonalInfo: true,
                chinese: false
            ),
            "Hidden folder"
        )
        XCTAssertEqual(
            PersonalInfoRedaction.configFolderDisplayPath(
                "/Users/alice/.claude-work", abbreviate: { _ in "~/.claude-work" }, hidePersonalInfo: true,
                chinese: true
            ),
            "已隐藏文件夹"
        )
    }

    func testProjectDisplayTitleRedactionPreservesUnattributed() {
        let secretRepo = ProjectPeriodUsage(id: "repo-1", name: "secret-internal-repo", tokens: 5000)
        let unattributed = ProjectPeriodUsage(
            id: ProjectPeriodUsage.unattributedID, name: "Unattributed", isUnattributed: true, tokens: 1200
        )
        XCTAssertEqual(
            PersonalInfoRedaction.projectDisplayTitle(
                for: secretRepo,
                position: 1,
                hidePersonalInfo: false,
                chinese: false
            ),
            "secret-internal-repo"
        )
        XCTAssertEqual(
            PersonalInfoRedaction.projectDisplayTitle(
                for: secretRepo,
                position: 1,
                hidePersonalInfo: true,
                chinese: false
            ),
            "Project 1"
        )
        XCTAssertEqual(
            PersonalInfoRedaction.projectDisplayTitle(
                for: secretRepo,
                position: 2,
                hidePersonalInfo: true,
                chinese: true
            ),
            "项目 2"
        )
        XCTAssertEqual(
            PersonalInfoRedaction.projectDisplayTitle(
                for: unattributed,
                position: 0,
                hidePersonalInfo: true,
                chinese: false
            ),
            "Unattributed"
        )
    }

    func testLoggerRedactionRemainsActiveRegardlessOfSetting() {
        let secret = "Bearer sk-ant-secret1234567890 in /Users/alice/.claude/config.json"
        let redacted = ZMeterLogger.redact(secret)
        XCTAssertFalse(redacted.contains("sk-ant-secret1234567890"))
        XCTAssertFalse(redacted.contains("/Users/alice"))
    }
}

extension HidePersonalInfoTests {
    func testProjectLabelRedaction() {
        XCTAssertEqual(
            PersonalInfoRedaction.projectLabel("acme-secret", position: 1, hidePersonalInfo: false, chinese: false),
            "acme-secret"
        )
        XCTAssertEqual(
            PersonalInfoRedaction.projectLabel("acme-secret", position: 1, hidePersonalInfo: true, chinese: false),
            "Project 1"
        )
        XCTAssertEqual(
            PersonalInfoRedaction.projectLabel("acme-secret", position: 3, hidePersonalInfo: true, chinese: true),
            "项目 3"
        )
        XCTAssertEqual(
            PersonalInfoRedaction.projectLabel(
                "Unattributed", isUnattributed: true, position: 1, hidePersonalInfo: true, chinese: false
            ),
            "Unattributed"
        )
        XCTAssertEqual(
            PersonalInfoRedaction.projectLabel("   ", position: 1, hidePersonalInfo: true, chinese: false),
            "   "
        )
    }

    func testBranchDisplayTitleRedaction() {
        XCTAssertEqual(
            PersonalInfoRedaction.branchDisplayTitle(
                "feat/secret-billing", position: 1, hidePersonalInfo: false, chinese: false
            ),
            "feat/secret-billing"
        )
        XCTAssertEqual(
            PersonalInfoRedaction.branchDisplayTitle(
                "feat/secret-billing", position: 1, hidePersonalInfo: true, chinese: false
            ),
            "Branch 1"
        )
        XCTAssertEqual(
            PersonalInfoRedaction.branchDisplayTitle(
                "fix/customer-123", position: 2, hidePersonalInfo: true, chinese: true
            ),
            "分支 2"
        )
        XCTAssertEqual(
            PersonalInfoRedaction.branchDisplayTitle(
                "feat/zero-index", position: 0, hidePersonalInfo: true, chinese: false
            ),
            "Branch 1"
        )
        XCTAssertEqual(
            PersonalInfoRedaction.branchDisplayTitle("", position: 1, hidePersonalInfo: true, chinese: false),
            ""
        )
    }
}
