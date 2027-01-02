import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class QuotaOrderingAndVisibilityTests: XCTestCase {
    let fixedNow = Date(timeIntervalSince1970: 1_770_000_000)

    func makeQuota(
        provider: String,
        canonicalKey: String,
        accountKey: String? = nil,
        plan: String = "Pro",
        sessionPercent: Double? = 80,
        weeklyPercent: Double? = 60,
        metrics: [QuotaMetricItem]? = nil
    ) -> ProviderQuota {
        let defaultMetrics = [
            QuotaMetricItem(
                label: "5h",
                remainingPercent: sessionPercent,
                remainingLabel: nil,
                resetsAt: fixedNow.addingTimeInterval(3600)
            ),
            QuotaMetricItem(
                label: "Weekly",
                remainingPercent: weeklyPercent,
                remainingLabel: nil,
                resetsAt: fixedNow.addingTimeInterval(86400)
            ),
            QuotaMetricItem(
                label: "Opus",
                remainingPercent: 40,
                remainingLabel: nil,
                resetsAt: fixedNow.addingTimeInterval(86400)
            )
        ]
        return ProviderQuota(
            provider: provider,
            canonicalKey: canonicalKey,
            accountKey: accountKey ?? canonicalKey,
            plan: plan,
            sessionRemainingPercent: sessionPercent,
            sessionResetsAt: sessionPercent == nil ? nil : fixedNow.addingTimeInterval(3600),
            weeklyRemainingPercent: weeklyPercent,
            weeklyResetsAt: weeklyPercent == nil ? nil : fixedNow.addingTimeInterval(86400),
            metrics: metrics ?? defaultMetrics
        )
    }

    func makeIsolatedDefaults() throws -> UserDefaults {
        let suiteName = "QuotaOrderingAndVisibilityTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return defaults
    }
}

extension QuotaOrderingAndVisibilityTests {
    func testBackwardCompatibleDecodingWithoutHiddenMetricLabels() throws {
        let legacyJSON = """
        {
          "statusBarStyle": "rings",
          "statusBarProviderKeys": ["z.ai", "claude"],
          "todayCardProviderKeys": ["copilot"],
          "hiddenProviderKeys": ["codex"],
          "hasCustomized": true
        }
        """
        let data = try XCTUnwrap(legacyJSON.data(using: .utf8))
        let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: data)
        XCTAssertEqual(decoded.statusBarProviderKeys, ["z.ai", "claude"])
        XCTAssertEqual(decoded.todayCardProviderKeys, ["copilot"])
        XCTAssertEqual(decoded.hiddenProviderKeys, ["codex"])
        XCTAssertTrue(decoded.hiddenMetricLabels.isEmpty)
        XCTAssertFalse(decoded.popoverOverviewEnabled)
        XCTAssertEqual(decoded.popoverOverviewStyle, .bars)
        XCTAssertEqual(decoded.providerSortMode, .defaultOrder)
        XCTAssertTrue(decoded.restWhenEmptyProviderKeys.isEmpty)
    }

    func testHiddenMetricLabelsRoundTripSanitizationAndRemoveAccountCleanup() throws {
        var settings = QuotaDisplaySettings(
            hiddenMetricLabels: [
                "Claude": [" Opus ", "opus", "", "   ", "Weekly"],
                "copilot": ["  "]
            ]
        )
        XCTAssertEqual(settings.hiddenMetricLabels, ["claude": ["Opus", "Weekly"]])

        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: encoded)
        XCTAssertEqual(decoded.hiddenMetricLabels, ["claude": ["Opus", "Weekly"]])

        settings.setMetricHidden(true, label: "5h", forProvider: "claude::work")
        XCTAssertTrue(settings.isMetricHidden("5H", forProvider: "claude::work"))
        XCTAssertFalse(settings.isMetricHidden("5h", forProvider: "claude"))

        settings.removeAccount("claude")
        XCTAssertNil(settings.hiddenMetricLabels["claude"])
        XCTAssertEqual(settings.hiddenMetricLabels["claude::work"], ["5h"])
    }

    func testArbitraryIndexMovesForStatusBarAndTodayCard() {
        let detected = [
            makeQuota(provider: "Z.ai", canonicalKey: "z.ai"),
            makeQuota(provider: "Claude", canonicalKey: "claude"),
            makeQuota(provider: "Google One", canonicalKey: "google-one"),
            makeQuota(provider: "Copilot", canonicalKey: "copilot", sessionPercent: nil, weeklyPercent: nil),
            makeQuota(provider: "Codex", canonicalKey: "codex", sessionPercent: nil, weeklyPercent: nil),
            makeQuota(provider: "Kimi", canonicalKey: "kimi", sessionPercent: nil, weeklyPercent: nil)
        ]

        var settings = QuotaDisplaySettings(
            statusBarProviderKeys: ["z.ai", "claude", "google-one"],
            todayCardProviderKeys: ["copilot", "codex", "kimi"],
            hasCustomized: true
        )

        settings.moveStatusBarProvider("google-one", toIndex: 0, detected: detected)
        XCTAssertEqual(settings.statusBarProviderKeys, ["google-one", "z.ai", "claude"])

        settings.moveStatusBarProvider("google-one", toIndex: 2, detected: detected)
        XCTAssertEqual(settings.statusBarProviderKeys, ["z.ai", "claude", "google-one"])

        settings.moveStatusBarProvider("z.ai", toPositionOf: "google-one", detected: detected)
        XCTAssertEqual(settings.statusBarProviderKeys, ["claude", "google-one", "z.ai"])

        settings.moveTodayCardProvider("kimi", toIndex: 0, detected: detected)
        XCTAssertEqual(settings.todayCardProviderKeys, ["kimi", "copilot", "codex"])

        settings.moveTodayCardProvider("kimi", offset: 1, detected: detected)
        XCTAssertEqual(settings.todayCardProviderKeys, ["copilot", "kimi", "codex"])

        settings.moveTodayCardProvider("codex", toPositionOf: "copilot", detected: detected)
        XCTAssertEqual(settings.todayCardProviderKeys, ["codex", "copilot", "kimi"])

        // Out-of-bounds index is a safe no-op
        settings.moveTodayCardProvider("codex", toIndex: 99, detected: detected)
        XCTAssertEqual(settings.todayCardProviderKeys, ["codex", "copilot", "kimi"])
    }

    func testRestoreDefaultProviderOrderPreservesOtherSettings() {
        let detected = [
            makeQuota(provider: "Z.ai", canonicalKey: "z.ai"),
            makeQuota(provider: "Claude", canonicalKey: "claude"),
            makeQuota(provider: "Google One", canonicalKey: "google-one"),
            makeQuota(provider: "Copilot", canonicalKey: "copilot", sessionPercent: nil, weeklyPercent: nil),
            makeQuota(provider: "Codex", canonicalKey: "codex", sessionPercent: nil, weeklyPercent: nil)
        ]
        let context = QuotaDefaultContext(
            subscribedProviderKeys: ["z.ai"],
            providerTokenUsage: ["google-one": 5000, "claude": 1000]
        )

        var settings = QuotaDisplaySettings(
            providerStyles: ["claude": .bars],
            statusBarProviderKeys: ["claude", "google-one", "z.ai"],
            todayCardProviderKeys: ["copilot", "codex"],
            hiddenProviderKeys: ["kimi"],
            hiddenMetricLabels: ["claude": ["Opus"]],
            hasCustomized: true
        )

        XCTAssertTrue(settings.isStatusBarOrderCustomized(detected: detected, context: context))
        XCTAssertTrue(settings.isTodayCardOrderCustomized(detected: detected, context: context))

        settings.restoreDefaultProviderOrder(detected: detected, context: context)
        XCTAssertEqual(settings.statusBarProviderKeys, ["z.ai", "google-one", "claude"])
        XCTAssertEqual(settings.todayCardProviderKeys, ["codex", "copilot"])
        XCTAssertFalse(settings.isProviderOrderCustomized(detected: detected, context: context))
        XCTAssertEqual(settings.providerStyles, ["claude": .bars])
        XCTAssertEqual(settings.hiddenProviderKeys, ["kimi"])
        XCTAssertEqual(settings.hiddenMetricLabels, ["claude": ["Opus"]])
    }

    @MainActor
    func testStoreReorderUndoAndDismissal() throws {
        let defaults = try makeIsolatedDefaults()
        let store = Store(defaults: defaults)
        store.quotas = [
            makeQuota(provider: "Z.ai", canonicalKey: "z.ai"),
            makeQuota(provider: "Claude", canonicalKey: "claude"),
            makeQuota(provider: "Google One", canonicalKey: "google-one"),
            makeQuota(provider: "Copilot", canonicalKey: "copilot", sessionPercent: nil, weeklyPercent: nil),
            makeQuota(provider: "Codex", canonicalKey: "codex", sessionPercent: nil, weeklyPercent: nil)
        ]
        store.applyQuotaSettings(
            QuotaDisplaySettings(
                statusBarProviderKeys: ["z.ai", "claude", "google-one"],
                todayCardProviderKeys: ["copilot", "codex"],
                hasCustomized: true
            )
        )

        XCTAssertNil(store.providerOrderUndoSnapshot)

        store.moveStatusBarProvider("google-one", toIndex: 0)
        XCTAssertEqual(store.quotaSettings.statusBarProviderKeys, ["google-one", "z.ai", "claude"])
        XCTAssertNotNil(store.providerOrderUndoSnapshot)

        store.undoLastProviderReorder()
        XCTAssertEqual(store.quotaSettings.statusBarProviderKeys, ["z.ai", "claude", "google-one"])
        XCTAssertNil(store.providerOrderUndoSnapshot)

        store.moveTodayCardProvider("codex", toIndex: 0)
        XCTAssertEqual(store.quotaSettings.todayCardProviderKeys, ["codex", "copilot"])
        let snapshotID = try XCTUnwrap(store.providerOrderUndoSnapshot?.id)

        // Mismatched ID does not dismiss active banner
        store.dismissProviderOrderUndoBanner(matchingID: UUID())
        XCTAssertNotNil(store.providerOrderUndoSnapshot)

        store.dismissProviderOrderUndoBanner(matchingID: snapshotID)
        XCTAssertNil(store.providerOrderUndoSnapshot)
    }

    func testVisibleMetricsFilteringAndRestoreDefaults() {
        let claude = makeQuota(provider: "Claude", canonicalKey: "claude")
        var settings = QuotaDisplaySettings()

        XCTAssertEqual(settings.visibleMetrics(for: claude).map(\.label), ["5h", "Weekly", "Opus"])

        settings.setMetricHidden(true, label: "Opus", forProvider: "claude")
        XCTAssertEqual(settings.visibleMetrics(for: claude).map(\.label), ["5h", "Weekly"])
        XCTAssertEqual(settings.hiddenMetricCount(forProvider: "claude"), 1)

        settings.setMetricHidden(true, label: "5h", forProvider: "claude")
        settings.setMetricHidden(true, label: "Weekly", forProvider: "claude")
        XCTAssertTrue(settings.visibleMetrics(for: claude).isEmpty)

        settings.restoreVisibleMetrics(forProvider: "claude")
        XCTAssertEqual(settings.visibleMetrics(for: claude).map(\.label), ["5h", "Weekly", "Opus"])
        XCTAssertEqual(settings.hiddenMetricCount(forProvider: "claude"), 0)
    }

    @MainActor
    func testPopoverTooltipFiltersSomeAndAllHiddenMetrics() {
        let claude = makeQuota(provider: "Claude", canonicalKey: "claude")

        let partialHidden = ["claude": ["Opus"]]
        let popoverPartial = DashboardView.otherQuotaTooltip(
            claude,
            hiddenMetricLabels: partialHidden,
            now: fixedNow,
            chinese: false
        )
        XCTAssertTrue(popoverPartial.contains("5h"))
        XCTAssertTrue(popoverPartial.contains("Weekly"))
        XCTAssertFalse(popoverPartial.contains("Opus"))

        let allHidden = ["claude": ["5h", "Weekly", "Opus"]]
        let popoverAllHidden = DashboardView.otherQuotaTooltip(
            claude,
            hiddenMetricLabels: allHidden,
            now: fixedNow,
            chinese: false
        )
        XCTAssertTrue(popoverAllHidden.isEmpty)
    }

    @MainActor
    func testStatusBarTooltipFiltersSomeAndAllHiddenMetrics() {
        let claude = makeQuota(provider: "Claude", canonicalKey: "claude")
        let zai = makeQuota(provider: "Z.ai", canonicalKey: "z.ai")
        let snapshot = SnapshotBuilder.build(
            from: GraphJSON(summary: GraphJSON.Summary(totalTokens: 12000), contributions: [])
        )

        let partialHidden = ["claude": ["Opus"]]
        let statusPartial = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: nil,
            statusBarQuotas: [zai],
            activeQuotas: [zai, claude],
            statusBarStyle: .rings,
            allQuotas: [zai, claude],
            hiddenMetricLabels: partialHidden,
            chinese: false,
            now: fixedNow
        )
        XCTAssertTrue(statusPartial.contains("Claude"))
        XCTAssertTrue(statusPartial.contains("5h"))
        XCTAssertTrue(statusPartial.contains("Weekly"))
        print("DEBUG statusPartial:\n\(statusPartial)")
        XCTAssertTrue(statusPartial.contains("Opus 40%"))
        let claudeSection = statusPartial.components(separatedBy: "Popover header").last ?? ""
        XCTAssertTrue(claudeSection.contains("Claude"))
        XCTAssertFalse(claudeSection.contains("Opus"))

        let allHidden = ["claude": ["5h", "Weekly", "Opus"]]
        let statusAllHidden = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: nil,
            statusBarQuotas: [zai],
            activeQuotas: [zai, claude],
            statusBarStyle: .rings,
            allQuotas: [zai, claude],
            hiddenMetricLabels: allHidden,
            chinese: false,
            now: fixedNow
        )
        XCTAssertTrue(statusAllHidden.contains("Z.ai"))
        XCTAssertFalse(statusAllHidden.contains("Popover header"))
        XCTAssertFalse(statusAllHidden.contains("Claude"))
    }

    func testDragPayloadRejectsCrossSectionDrops() {
        let menuPayload = QuotaSettingsView.dragPayload(section: .menuBar, key: "claude")
        XCTAssertEqual(
            QuotaSettingsView.parseDragPayload(menuPayload, expectedSection: .menuBar),
            "claude"
        )
        XCTAssertNil(
            QuotaSettingsView.parseDragPayload(menuPayload, expectedSection: .todayCard)
        )

        let todayPayload = QuotaSettingsView.dragPayload(section: .todayCard, key: "copilot::work")
        XCTAssertEqual(
            QuotaSettingsView.parseDragPayload(todayPayload, expectedSection: .todayCard),
            "copilot::work"
        )
        XCTAssertNil(
            QuotaSettingsView.parseDragPayload(todayPayload, expectedSection: .menuBar)
        )
        XCTAssertNil(
            QuotaSettingsView.parseDragPayload("arbitrary external text", expectedSection: .menuBar)
        )
    }
}
