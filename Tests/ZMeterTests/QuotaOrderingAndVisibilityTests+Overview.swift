import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

extension QuotaOrderingAndVisibilityTests {
    func testOverviewSortAndRestCodableRoundTripAndRemoveAccountCleanup() throws {
        var settings = QuotaDisplaySettings(
            popoverOverviewEnabled: true,
            popoverOverviewStyle: .rings,
            providerSortMode: .nextReset,
            restWhenEmptyProviderKeys: ["Gemini", "gemini", "  ", "claude::work"]
        )
        XCTAssertEqual(settings.restWhenEmptyProviderKeys, ["gemini", "claude::work"])

        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: encoded)
        XCTAssertTrue(decoded.popoverOverviewEnabled)
        XCTAssertEqual(decoded.popoverOverviewStyle, .rings)
        XCTAssertEqual(decoded.providerSortMode, .nextReset)
        XCTAssertEqual(decoded.restWhenEmptyProviderKeys, ["gemini", "claude::work"])

        settings.removeAccount("gemini")
        XCTAssertEqual(settings.restWhenEmptyProviderKeys, ["claude::work"])
    }

    func testResolvedAllOverviewQuotasIncludesMenuBarAndExcludesHidden() {
        let zai = makeQuota(provider: "Z.ai", canonicalKey: "z.ai")
        let claude = makeQuota(provider: "Claude", canonicalKey: "claude")
        let codex = makeQuota(provider: "Codex", canonicalKey: "codex")
        let hiddenProvider = makeQuota(provider: "Kimi", canonicalKey: "kimi")
        let allMetricsHidden = makeQuota(provider: "Copilot", canonicalKey: "copilot")

        let settings = QuotaDisplaySettings(
            statusBarProviderKeys: ["z.ai", "claude"],
            todayCardProviderKeys: ["codex"],
            hiddenProviderKeys: ["kimi"],
            hiddenMetricLabels: ["copilot": ["5h", "Weekly", "Opus"]],
            hasCustomized: true
        )
        let detected = [zai, claude, codex, hiddenProvider, allMetricsHidden]

        // Today card still excludes menu bar providers
        XCTAssertEqual(settings.resolvedTodayCardQuotas(from: detected).map(\.accountKey), ["codex"])

        // All-Providers overview includes menu bar providers, excludes hidden & all-metrics-hidden
        let overview = settings.resolvedAllOverviewQuotas(from: detected, now: fixedNow)
        XCTAssertEqual(overview.map(\.accountKey), ["z.ai", "claude", "codex"])
    }

    private func metric(
        _ label: String,
        percent: Double? = nil,
        remainingLabel: String? = nil,
        resetsIn seconds: TimeInterval? = nil
    ) -> QuotaMetricItem {
        QuotaMetricItem(
            label: label,
            remainingPercent: percent,
            remainingLabel: remainingLabel,
            resetsAt: seconds.map { fixedNow.addingTimeInterval($0) }
        )
    }

    func testNextResetSortingOrdersEarliestFirstAndPlacesNilAndPastLast() {
        let claude = makeQuota(
            provider: "Claude",
            canonicalKey: "claude",
            metrics: [metric("5h", percent: 18, resetsIn: 42 * 60)]
        )
        let codex = makeQuota(
            provider: "Codex",
            canonicalKey: "codex",
            metrics: [metric("5h", percent: 52, resetsIn: 75 * 60)]
        )
        let noResetSubscribed = makeQuota(
            provider: "Cursor",
            canonicalKey: "cursor",
            sessionPercent: nil,
            weeklyPercent: nil,
            metrics: [metric("Monthly", percent: 80)]
        )
        let pastReset = makeQuota(
            provider: "Copilot",
            canonicalKey: "copilot",
            sessionPercent: nil,
            weeklyPercent: nil,
            metrics: [metric("7d", percent: 71, resetsIn: -600)]
        )

        let context = QuotaDefaultContext(subscribedProviderKeys: ["cursor"])
        let settings = QuotaDisplaySettings(providerSortMode: .nextReset)
        let ordered = settings.resolvedAllOverviewQuotas(
            from: [pastReset, codex, noResetSubscribed, claude],
            context: context,
            now: fixedNow
        )
        XCTAssertEqual(ordered.map(\.accountKey), ["claude", "codex", "cursor", "copilot"])
    }

    func testIsProviderRestingTransitionsAndIgnoresSpendOnlyProviders() {
        let depleted = makeQuota(
            provider: "Gemini",
            canonicalKey: "gemini",
            sessionPercent: 0,
            weeklyPercent: 0,
            metrics: [metric("5h", percent: 0, resetsIn: 7800), metric("7d", percent: 0, resetsIn: 86400)]
        )
        let recovered = makeQuota(
            provider: "Gemini",
            canonicalKey: "gemini",
            sessionPercent: 15,
            weeklyPercent: 0,
            metrics: [metric("5h", percent: 15, resetsIn: 7800), metric("7d", percent: 0, resetsIn: 86400)]
        )
        let spendOnly = makeQuota(
            provider: "OpenRouter",
            canonicalKey: "openrouter",
            sessionPercent: nil,
            weeklyPercent: nil,
            metrics: [metric("Balance", remainingLabel: "$0.00")]
        )

        var settings = QuotaDisplaySettings()
        XCTAssertFalse(QuotaDisplaySettings.isProviderResting(depleted, settings: settings))

        settings.setRestWhenEmpty(true, forProvider: "gemini")
        settings.setRestWhenEmpty(true, forProvider: "openrouter")

        XCTAssertTrue(QuotaDisplaySettings.isProviderResting(depleted, settings: settings))
        XCTAssertFalse(QuotaDisplaySettings.isProviderResting(recovered, settings: settings))
        XCTAssertFalse(QuotaDisplaySettings.isProviderResting(spendOnly, settings: settings))
    }

    @MainActor
    func testDashboardViewStatePrunesRestingOverridesOnRecovery() {
        let depleted = makeQuota(
            provider: "Gemini",
            canonicalKey: "gemini",
            sessionPercent: 0,
            weeklyPercent: 0,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 0, remainingLabel: nil, resetsAt: nil)
            ]
        )
        let recovered = makeQuota(
            provider: "Gemini",
            canonicalKey: "gemini",
            sessionPercent: 25,
            weeklyPercent: 25,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 25, remainingLabel: nil, resetsAt: nil)
            ]
        )
        let settings = QuotaDisplaySettings(restWhenEmptyProviderKeys: ["gemini"])
        let state = DashboardViewState()

        state.setRestingOverride(true, for: "gemini")
        XCTAssertTrue(state.isRestingOverridden(for: "gemini"))

        // Still resting: override remains active
        state.pruneRestingOverrides(quotas: [depleted], settings: settings)
        XCTAssertTrue(state.isRestingOverridden(for: "gemini"))

        // Recovered above 0%: override clears automatically
        state.pruneRestingOverrides(quotas: [recovered], settings: settings)
        XCTAssertFalse(state.isRestingOverridden(for: "gemini"))
    }

    @MainActor
    func testStoreOverviewSortAndRestSetters() throws {
        let defaults = try makeIsolatedDefaults()
        let store = Store(defaults: defaults)
        store.quotas = [
            makeQuota(provider: "Claude", canonicalKey: "claude"),
            makeQuota(provider: "Gemini", canonicalKey: "gemini")
        ]

        XCTAssertFalse(store.quotaSettings.popoverOverviewEnabled)
        store.togglePopoverOverview()
        XCTAssertTrue(store.quotaSettings.popoverOverviewEnabled)

        store.setPopoverOverviewStyle(.rings)
        XCTAssertEqual(store.quotaSettings.popoverOverviewStyle, .rings)

        store.toggleProviderSortMode()
        XCTAssertEqual(store.quotaSettings.providerSortMode, .nextReset)

        store.setRestWhenEmpty(true, forProvider: "gemini")
        XCTAssertTrue(store.quotaSettings.isRestWhenEmptyEnabled(forProvider: "gemini"))
        XCTAssertEqual(store.allOverviewQuotas.count, 2)
    }
}
