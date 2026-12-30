import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
import ZMeterShared

final class QuotaOrientationFormattingTests: XCTestCase {
    private let anchorDate = Date(timeIntervalSince1970: 1_760_000_000)

    private func makeQuota(session: Double = 75, weekly: Double = 40) -> ProviderQuota {
        ProviderQuota(
            provider: "Claude",
            canonicalKey: "claude",
            plan: "Max",
            sessionRemainingPercent: session,
            sessionResetsAt: anchorDate.addingTimeInterval(3600),
            sessionWindowDuration: QuotaWindowDuration.session,
            weeklyRemainingPercent: weekly,
            weeklyResetsAt: anchorDate.addingTimeInterval(86400),
            weeklyWindowDuration: QuotaWindowDuration.weekly,
            metrics: [
                QuotaMetricItem(
                    label: "5h",
                    remainingPercent: session,
                    remainingLabel: nil,
                    resetsAt: anchorDate.addingTimeInterval(3600),
                    windowDuration: QuotaWindowDuration.session
                ),
                QuotaMetricItem(
                    label: "Weekly",
                    remainingPercent: weekly,
                    remainingLabel: nil,
                    resetsAt: anchorDate.addingTimeInterval(86400),
                    windowDuration: QuotaWindowDuration.weekly
                )
            ]
        )
    }

    private func makeSnapshot(quotas: [ProviderQuota]) -> CachedSnapshot {
        let bucket = Bucket(tokens: 1_200_000, messages: 20, input: 400_000, output: 200_000, cacheRead: 600_000)
        return CachedSnapshot(
            generatedAt: anchorDate,
            quotaUpdatedAt: anchorDate,
            isQuotaStale: false,
            activeDays: 10,
            today: bucket,
            week: bucket,
            month: bucket,
            all: bucket,
            agents: [],
            liveAgents: [],
            quotas: quotas,
            statusBarProviderKeys: quotas.map(\.canonicalKey)
        )
    }

    func testFormatterProjectsPercentsFillsAndLocalizedLabels() throws {
        XCTAssertEqual(
            try XCTUnwrap(QuotaOrientationFormatter.displayedPercent(fromRemaining: 75, orientation: .remaining)),
            75,
            accuracy: 0.001
        )
        XCTAssertEqual(
            try XCTUnwrap(QuotaOrientationFormatter.displayedPercent(fromRemaining: 75, orientation: .used)),
            25,
            accuracy: 0.001
        )
        XCTAssertNil(QuotaOrientationFormatter.displayedPercent(fromRemaining: nil, orientation: .used))
        XCTAssertNil(QuotaOrientationFormatter.displayedPercent(fromRemaining: .nan, orientation: .used))

        XCTAssertEqual(QuotaOrientationFormatter.roundedPercent(fromRemaining: 75, orientation: .remaining), 75)
        XCTAssertEqual(QuotaOrientationFormatter.roundedPercent(fromRemaining: 75, orientation: .used), 25)
        XCTAssertEqual(QuotaOrientationFormatter.roundedPercent(fromRemaining: -10, orientation: .used), 100)
        XCTAssertEqual(QuotaOrientationFormatter.roundedPercent(fromRemaining: 150, orientation: .used), 0)

        XCTAssertEqual(
            try XCTUnwrap(QuotaOrientationFormatter.barFillFraction(fromRemaining: 75, orientation: .remaining)),
            0.75,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            try XCTUnwrap(QuotaOrientationFormatter.barFillFraction(fromRemaining: 75, orientation: .used)),
            0.25,
            accuracy: 0.0001
        )

        XCTAssertEqual(QuotaOrientationFormatter.percentText(fromRemaining: 75, orientation: .remaining), "75%")
        XCTAssertEqual(QuotaOrientationFormatter.percentText(fromRemaining: 75, orientation: .used), "25%")

        XCTAssertEqual(QuotaOrientationFormatter.suffixLabel(orientation: .remaining, chinese: false), "left")
        XCTAssertEqual(QuotaOrientationFormatter.suffixLabel(orientation: .used, chinese: false), "used")
        XCTAssertEqual(QuotaOrientationFormatter.suffixLabel(orientation: .remaining, chinese: true), "剩余")
        XCTAssertEqual(QuotaOrientationFormatter.suffixLabel(orientation: .used, chinese: true), "已用")

        XCTAssertEqual(
            QuotaOrientationFormatter.labeledPercent(fromRemaining: 75, orientation: .remaining, chinese: false),
            "75% left"
        )
        XCTAssertEqual(
            QuotaOrientationFormatter.labeledPercent(fromRemaining: 75, orientation: .used, chinese: false),
            "25% used"
        )
        XCTAssertEqual(
            QuotaOrientationFormatter.labeledPercent(fromRemaining: 75, orientation: .remaining, chinese: true),
            "剩 75%"
        )
        XCTAssertEqual(
            QuotaOrientationFormatter.labeledPercent(fromRemaining: 75, orientation: .used, chinese: true),
            "已用 25%"
        )
    }

    @MainActor
    func testStatusBarQuotaModeAndWidgetSnapshotPropagateOrientation() {
        let quota = makeQuota()
        let usedSettings = QuotaDisplaySettings(quotaOrientation: .used)
        let mode = StatusBarQuotaMode.resolve(from: [quota], settings: usedSettings)

        XCTAssertEqual(mode.quotaOrientation, .used)
        let inheritedGauge = StatusBarQuotaGauge(mode: mode, now: anchorDate)
        XCTAssertEqual(inheritedGauge.quotaOrientation, .used)

        let overriddenGauge = StatusBarQuotaGauge(mode: mode, quotaOrientation: .remaining, now: anchorDate)
        XCTAssertEqual(overriddenGauge.quotaOrientation, .remaining)

        let widgetSnapshot = WidgetSnapshot(
            generatedAt: anchorDate,
            tokenTotals: WidgetTokenTotals(todayTokens: 1000, weekTokens: 5000),
            quotas: [quota],
            displaySettings: usedSettings
        )
        XCTAssertEqual(WidgetSnapshot.currentSchemaVersion, 1)
        XCTAssertEqual(widgetSnapshot.statusBarQuotaMode.quotaOrientation, .used)
    }

    @MainActor
    func testTooltipAndSettingsMetricsSummaryHonorOrientation() {
        let quota = makeQuota(session: 75, weekly: 40)
        let calendar = Calendar(identifier: .gregorian)

        let tooltipUsedEN = DashboardView.otherQuotaTooltip(
            quota,
            orientation: .used,
            now: anchorDate,
            chinese: false,
            calendar: calendar
        )
        XCTAssertTrue(tooltipUsedEN.contains("5h 25% used"))
        XCTAssertTrue(tooltipUsedEN.contains("Weekly 60% used"))

        let tooltipUsedZH = DashboardView.otherQuotaTooltip(
            quota,
            orientation: .used,
            now: anchorDate,
            chinese: true,
            calendar: calendar
        )
        XCTAssertTrue(tooltipUsedZH.contains("5h 已用 25%"))
        XCTAssertTrue(tooltipUsedZH.contains("Weekly 已用 60%"))

        XCTAssertEqual(
            QuotaSettingsView.metricsSummary(for: quota, orientation: .remaining, chinese: false),
            "5h 75% left · Weekly 40% left"
        )
        XCTAssertEqual(
            QuotaSettingsView.metricsSummary(for: quota, orientation: .used, chinese: false),
            "5h 25% used · Weekly 60% used"
        )
        XCTAssertEqual(
            QuotaSettingsView.metricsSummary(for: quota, orientation: .used, chinese: true),
            "5h 已用 25% · Weekly 已用 60%"
        )
    }

    func testSharedPlanFormatterStripsTrailingRenewalClauses() {
        XCTAssertEqual(
            SharedPlanFormatter.compactLabel("GLM Coding Max (renews 2027-01-23)"),
            "GLM Coding Max"
        )
        XCTAssertEqual(
            SharedPlanFormatter.compactLabel("Pro (Renews Jan 12)"),
            "Pro"
        )
        XCTAssertEqual(
            SharedPlanFormatter.compactLabel("Plus (expires 2027-02-01)"),
            "Plus"
        )
        XCTAssertEqual(
            SharedPlanFormatter.compactLabel("Team（续费 2027-01-23）"),
            "Team"
        )
        XCTAssertEqual(
            SharedPlanFormatter.compactLabel("Claude Pro (5x)"),
            "Claude Pro (5x)"
        )
        XCTAssertEqual(
            SharedPlanFormatter.compactLabel("Pro (Annual)"),
            "Pro (Annual)"
        )
        XCTAssertEqual(SharedPlanFormatter.compactLabel("  "), "")
        XCTAssertEqual(SharedPlanFormatter.compactLabel("(renews 2027-01-23)"), "")
    }
}
