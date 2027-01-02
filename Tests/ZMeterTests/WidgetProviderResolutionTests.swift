import Foundation
import XCTest
import ZMeterShared

final class WidgetProviderResolutionTests: XCTestCase {
    private func makeQuota(
        provider: String,
        canonicalKey: String,
        plan: String = "Max",
        session: Double = 82,
        weekly: Double = 61,
        sessionReset: Date? = nil,
        weeklyReset: Date? = nil
    ) -> ProviderQuota {
        ProviderQuota(
            provider: provider,
            canonicalKey: canonicalKey,
            plan: plan,
            sessionRemainingPercent: session,
            sessionResetsAt: sessionReset,
            sessionWindowDuration: QuotaWindowDuration.session,
            weeklyRemainingPercent: weekly,
            weeklyResetsAt: weeklyReset,
            weeklyWindowDuration: QuotaWindowDuration.weekly,
            metrics: [
                QuotaMetricItem(
                    label: "5h",
                    remainingPercent: session,
                    remainingLabel: nil,
                    resetsAt: sessionReset,
                    windowDuration: QuotaWindowDuration.session
                ),
                QuotaMetricItem(
                    label: "Weekly",
                    remainingPercent: weekly,
                    remainingLabel: nil,
                    resetsAt: weeklyReset,
                    windowDuration: QuotaWindowDuration.weekly
                )
            ]
        )
    }

    func testUsedOrientationFormattingAndGaugeModeParity() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let claude = makeQuota(
            provider: "Claude", canonicalKey: "claude", session: 82, weekly: 61,
            sessionReset: now.addingTimeInterval(2 * 3600), weeklyReset: now.addingTimeInterval(3 * 86400)
        )
        let settings = QuotaDisplaySettings(
            statusBarStyle: .rings, ringStyle: .rainbowSegments,
            quotaOrientation: .used, statusBarProviderKeys: ["claude"], hasCustomized: true
        )
        let snapshot = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: WidgetTokenTotals(
                todayTokens: 42_800_000, weekTokens: 312_400_000,
                todayInputTokens: 9_200_000, todayOutputTokens: 2_600_000, todayCacheTokens: 31_000_000
            ),
            quotas: [claude],
            displaySettings: settings
        )

        XCTAssertEqual(snapshot.schemaVersion, WidgetSnapshot.currentSchemaVersion)
        XCTAssertEqual(snapshot.displaySettings.quotaOrientation, .used)
        XCTAssertEqual(snapshot.statusBarQuotaMode.quotaOrientation, .used)

        let orientation = snapshot.displaySettings.quotaOrientation
        XCTAssertEqual(QuotaOrientationFormatter.suffixLabel(orientation: orientation, chinese: false), "used")
        XCTAssertEqual(QuotaOrientationFormatter.suffixLabel(orientation: orientation, chinese: true), "已用")
        XCTAssertEqual(QuotaOrientationFormatter.percentText(fromRemaining: 82, orientation: orientation), "18%")
        XCTAssertEqual(QuotaOrientationFormatter.percentText(fromRemaining: 61, orientation: orientation), "39%")
        XCTAssertEqual(
            QuotaOrientationFormatter.labeledPercent(fromRemaining: 82, orientation: orientation, chinese: false),
            "18% used"
        )
        XCTAssertEqual(
            QuotaOrientationFormatter.labeledPercent(fromRemaining: 61, orientation: orientation, chinese: true),
            "已用 39%"
        )
        XCTAssertEqual(
            QuotaOrientationFormatter.barFillFraction(fromRemaining: 82, orientation: orientation) ?? -1,
            0.18,
            accuracy: 0.0001
        )
    }

    func testHiddenPinnedProviderUsesDefaultRefreshIntervalAcrossAllScopes() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let zai = makeQuota(
            provider: "Z.ai", canonicalKey: "z.ai",
            sessionReset: now.addingTimeInterval(2 * 60), weeklyReset: now.addingTimeInterval(3 * 86400)
        )
        let claude = makeQuota(
            provider: "Claude", canonicalKey: "claude",
            sessionReset: now.addingTimeInterval(3 * 60), weeklyReset: now.addingTimeInterval(4 * 86400)
        )
        let snapshot = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: nil,
            quotas: [zai, claude],
            displaySettings: QuotaDisplaySettings(
                statusBarProviderKeys: ["z.ai", "claude"],
                hiddenProviderKeys: ["claude"],
                hasCustomized: true
            )
        )

        let resolution = snapshot.resolveProvider(forProviderKey: "claude", uncapped: true)
        XCTAssertEqual(resolution, .pinnedHidden(canonicalKey: "claude", displayName: "Claude"))
        XCTAssertEqual(resolution.unavailableReason, .hidden)

        let expectedDefault = now.addingTimeInterval(WidgetRefreshSchedule.defaultRefreshInterval)
        for scope in [WidgetDisplayScope.small, .medium, .large] {
            XCTAssertEqual(
                WidgetRefreshSchedule.nextRefreshDate(for: snapshot, providerKey: "claude", scope: scope, now: now),
                expectedDefault
            )
        }
    }

    func testFallbackEntityResolutionPreservesLabelsForHiddenNonWindowAndAbsentProviders() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let balanceOnly = ProviderQuota(
            provider: "OpenRouter", canonicalKey: "openrouter", plan: "Credits",
            sessionRemainingPercent: nil, sessionResetsAt: nil, weeklyRemainingPercent: nil, weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(label: "Balance", remainingPercent: nil, remainingLabel: "$12.50", resetsAt: nil)]
        )
        let snapshot = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: nil,
            quotas: [
                makeQuota(provider: "Z.ai", canonicalKey: "z.ai"),
                makeQuota(provider: "Claude", canonicalKey: "claude"),
                balanceOnly
            ],
            displaySettings: QuotaDisplaySettings(
                statusBarProviderKeys: ["z.ai"], hiddenProviderKeys: ["claude"], hasCustomized: true
            )
        )

        XCTAssertEqual(WidgetProviderPickerResolver.suggestedOptions(from: snapshot).map(\.id), ["", "z.ai"])

        let resolved = WidgetProviderPickerResolver.resolveOptions(
            for: ["", "z.ai", "claude", "openrouter", "google-one", "my-custom-agent"],
            snapshot: snapshot
        )
        XCTAssertEqual(
            resolved,
            [
                WidgetProviderOption.followMenuBar,
                WidgetProviderOption(id: "z.ai", displayName: "Z.ai"),
                WidgetProviderOption(id: "claude", displayName: "Claude"),
                WidgetProviderOption(id: "openrouter", displayName: "OpenRouter"),
                WidgetProviderOption(id: "google-one", displayName: "Google One"),
                WidgetProviderOption(id: "my-custom-agent", displayName: "My Custom Agent")
            ]
        )
    }

    func testFallbackEntityResolutionWorksWhenSnapshotIsNil() {
        let resolvedWithoutSnapshot = WidgetProviderPickerResolver.resolveOptions(
            for: ["", "claude", "z.ai", "custom_provider"],
            snapshot: nil
        )
        XCTAssertEqual(
            resolvedWithoutSnapshot,
            [
                WidgetProviderOption.followMenuBar,
                WidgetProviderOption(id: "claude", displayName: "Claude"),
                WidgetProviderOption(id: "z.ai", displayName: "Z.ai"),
                WidgetProviderOption(id: "custom_provider", displayName: "Custom Provider")
            ]
        )
    }
}

extension WidgetProviderResolutionTests {
    private func makeNamedAccountQuota(
        accountKey: String,
        accountLabel: String,
        session: Double,
        weekly: Double
    ) -> ProviderQuota {
        ProviderQuota(
            provider: "Claude",
            canonicalKey: "claude",
            accountKey: accountKey,
            accountLabel: accountLabel,
            plan: "Max",
            sessionRemainingPercent: session,
            sessionResetsAt: nil,
            weeklyRemainingPercent: weekly,
            weeklyResetsAt: nil,
            metrics: []
        )
    }

    func testMultiAccountPickerOptionsAndAccountKeyResolutionWithLegacyFallback() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let work = makeNamedAccountQuota(accountKey: "claude:work", accountLabel: "Work", session: 82, weekly: 61)
        let personal = makeNamedAccountQuota(
            accountKey: "claude:personal", accountLabel: "Personal", session: 8, weekly: 19
        )
        let snapshot = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: nil,
            quotas: [work, personal],
            displaySettings: QuotaDisplaySettings(
                providerStyles: ["claude:personal": .bars],
                statusBarProviderKeys: ["claude:work"],
                hasCustomized: true
            )
        )

        let suggested = WidgetProviderPickerResolver.suggestedOptions(from: snapshot)
        XCTAssertEqual(
            suggested,
            [
                .followMenuBar,
                WidgetProviderOption(id: "claude:work", displayName: "Claude (Work)"),
                WidgetProviderOption(id: "claude:personal", displayName: "Claude (Personal)")
            ]
        )

        let pinnedPersonal = snapshot.resolveProvider(forProviderKey: "claude:personal", uncapped: true)
        XCTAssertEqual(pinnedPersonal.items.map(\.id), ["claude:personal"])
        XCTAssertEqual(pinnedPersonal.items.first?.quota.displayTitle, "Claude (Personal)")
        XCTAssertEqual(pinnedPersonal.items.first?.style, .bars)

        // Legacy widget pinned by bare canonicalKey resolves to the first visible matching account.
        let legacyPinned = snapshot.resolveProvider(forProviderKey: "claude", uncapped: true)
        XCTAssertEqual(legacyPinned.items.map(\.id), ["claude:work"])
        XCTAssertEqual(legacyPinned.items.first?.quota.displayTitle, "Claude (Work)")

        // Absent named profile falls back to QuotaParser.displayName(forAccountKey:).
        XCTAssertEqual(
            snapshot.resolveProvider(forProviderKey: "claude:team", uncapped: true),
            .pinnedAbsent(canonicalKey: "claude:team", displayName: "Claude (team)")
        )
        XCTAssertEqual(
            WidgetProviderPickerResolver.resolveOptions(for: ["claude:team"], snapshot: snapshot),
            [WidgetProviderOption(id: "claude:team", displayName: "Claude (team)")]
        )
    }

    func testHiddenNamedProfileResolvesHiddenWhileLegacyPinFallsBackToVisibleSibling() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let work = makeNamedAccountQuota(accountKey: "claude:work", accountLabel: "Work", session: 82, weekly: 61)
        let personal = makeNamedAccountQuota(
            accountKey: "claude:personal", accountLabel: "Personal", session: 8, weekly: 19
        )
        let snapshot = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: nil,
            quotas: [work, personal],
            displaySettings: QuotaDisplaySettings(
                statusBarProviderKeys: ["claude:work"],
                hiddenProviderKeys: ["claude:work"],
                hasCustomized: true
            )
        )

        XCTAssertEqual(
            snapshot.resolveProvider(forProviderKey: "claude:work", uncapped: true),
            .pinnedHidden(canonicalKey: "claude:work", displayName: "Claude (Work)")
        )
        let legacyPinned = snapshot.resolveProvider(forProviderKey: "claude", uncapped: true)
        XCTAssertEqual(legacyPinned.items.map(\.id), ["claude:personal"])
        XCTAssertEqual(
            WidgetProviderPickerResolver.resolveOptions(for: ["claude:work", "claude:personal"], snapshot: snapshot),
            [
                WidgetProviderOption(id: "claude:work", displayName: "Claude (Work)"),
                WidgetProviderOption(id: "claude:personal", displayName: "Claude (Personal)")
            ]
        )
    }

    func testHidePersonalInfoInvalidatesRenderFingerprint() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let work = makeNamedAccountQuota(accountKey: "claude:work", accountLabel: "Work", session: 82, weekly: 61)
        var settings = QuotaDisplaySettings(statusBarProviderKeys: ["claude:work"], hasCustomized: true)
        settings.setHidePersonalInfo(false)
        let visibleSnapshot = WidgetSnapshot(
            generatedAt: now, tokenTotals: nil, quotas: [work], displaySettings: settings
        )
        settings.setHidePersonalInfo(true)
        let redactedSnapshot = WidgetSnapshot(
            generatedAt: now, tokenTotals: nil, quotas: [work], displaySettings: settings
        )

        XCTAssertNotEqual(visibleSnapshot.renderFingerprint, redactedSnapshot.renderFingerprint)
        XCTAssertFalse(visibleSnapshot.renderFingerprint.hidePersonalInfo)
        XCTAssertTrue(redactedSnapshot.renderFingerprint.hidePersonalInfo)
    }

    func testHidePersonalInfoRedactsPickerOptionsAndProviderDisplayName() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let work = makeNamedAccountQuota(accountKey: "claude:work", accountLabel: "Work", session: 82, weekly: 61)
        let personal = makeNamedAccountQuota(
            accountKey: "claude:personal", accountLabel: "Personal", session: 45, weekly: 30
        )
        let codex = ProviderQuota(
            provider: "Codex", canonicalKey: "codex", accountKey: "codex:team", accountLabel: "Team",
            plan: "Pro", sessionRemainingPercent: 64, sessionResetsAt: nil,
            weeklyRemainingPercent: 51, weeklyResetsAt: nil, metrics: []
        )
        var settings = QuotaDisplaySettings(
            statusBarProviderKeys: ["claude:work", "codex:team"],
            hasCustomized: true
        )
        settings.setHidePersonalInfo(true)
        let snapshot = WidgetSnapshot(
            generatedAt: now, tokenTotals: nil, quotas: [work, personal, codex], displaySettings: settings
        )

        XCTAssertEqual(
            WidgetProviderPickerResolver.suggestedOptions(from: snapshot),
            [
                .followMenuBar,
                WidgetProviderOption(id: "claude:work", displayName: "Claude #1"),
                WidgetProviderOption(id: "codex:team", displayName: "Codex"),
                WidgetProviderOption(id: "claude:personal", displayName: "Claude #2")
            ]
        )
        XCTAssertEqual(snapshot.providerDisplayName(forKey: "claude:work"), "Claude #1")
        XCTAssertEqual(snapshot.providerDisplayName(forKey: "claude:personal"), "Claude #2")
        XCTAssertEqual(snapshot.providerDisplayName(forKey: "codex:team"), "Codex")
        XCTAssertEqual(snapshot.providerDisplayName(forKey: "claude:secret-org"), "Claude")
        XCTAssertEqual(
            snapshot.resolveProvider(forProviderKey: "claude:secret-org", uncapped: true),
            .pinnedAbsent(canonicalKey: "claude:secret-org", displayName: "Claude")
        )
    }
}
