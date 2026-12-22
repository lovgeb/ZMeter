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

    func testCLIOptionParsingForOrientationFlag() throws {
        let used = try ZMeterCLIOptions.parse(["quota", "--orientation", "used"])
        XCTAssertEqual(used.orientation, .used)

        let remaining = try ZMeterCLIOptions.parse(["statusline", "--orientation=REMAINING"])
        XCTAssertEqual(remaining.orientation, .remaining)

        let defaultOpt = try ZMeterCLIOptions.parse(["usage"])
        XCTAssertNil(defaultOpt.orientation)

        XCTAssertThrowsError(try ZMeterCLIOptions.parse(["quota", "--orientation"])) { error in
            XCTAssertEqual(error as? ZMeterCLIParseError, .missingValue("--orientation"))
        }
        XCTAssertThrowsError(try ZMeterCLIOptions.parse(["quota", "--orientation=percent"])) { error in
            XCTAssertEqual(error as? ZMeterCLIParseError, .invalidOrientation("percent"))
        }
    }

    func testCLIFormattersHonorOrientationAndPreserveJSONRemainingSchema() throws {
        let snapshot = makeSnapshot(quotas: [makeQuota(session: 75, weekly: 40)])
        let usedSettings = QuotaDisplaySettings(quotaOrientation: .used)

        let statusUsed = CLIFormatter.formatStatusline(snapshot, settings: usedSettings, now: anchorDate)
        XCTAssertEqual(statusUsed, "Claude 5h 25% used · 7d 60% used | Today 1.2M tok")

        let quotaTextUsed = CLIFormatter.formatQuotaText(
            snapshot,
            settings: usedSettings,
            stale: false,
            ageSeconds: 10
        )
        XCTAssertTrue(quotaTextUsed.contains("Claude (Max): 5h 25% used · 7d 60% used"))

        let usageTextUsed = CLIFormatter.formatUsageText(
            snapshot,
            settings: usedSettings,
            stale: false,
            ageSeconds: 10
        )
        XCTAssertTrue(usageTextUsed.contains("Claude (Max): 5h 25% used · 7d 60% used"))

        let quotaJSON = try CLIFormatter.formatQuotaJSON(
            snapshot,
            settings: usedSettings,
            stale: false,
            ageSeconds: 10
        )
        let quotaPayload = try SnapshotCache.makeDecoder().decode(CLIQuotaPayload.self, from: Data(quotaJSON.utf8))
        XCTAssertEqual(quotaPayload.quotas.first?.sessionRemainingPercent, 75)
        XCTAssertEqual(quotaPayload.quotas.first?.weeklyRemainingPercent, 40)

        let usageJSON = try CLIFormatter.formatUsageJSON(snapshot, stale: false, ageSeconds: 10)
        let usagePayload = try SnapshotCache.makeDecoder().decode(CLIUsagePayload.self, from: Data(usageJSON.utf8))
        XCTAssertEqual(usagePayload.quotas.first?.sessionRemainingPercent, 75)
    }

    func testCLIRunnerUsesSavedOrientationAndAllowsFlagOverride() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "QuotaOrientationCLITests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let cache = SnapshotCache(cacheURL: dir.appending(component: "snapshot.json"))
        try cache.write(makeSnapshot(quotas: [makeQuota(session: 75, weekly: 40)]))

        let suiteName = "com.zmeter.tests.orientation.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        QuotaDisplayPersistence.save(QuotaDisplaySettings(quotaOrientation: .used), to: defaults)

        let runner = ZMeterCLIRunner(cache: cache, defaults: defaults, now: { self.anchorDate })

        let statusSaved = try runner.execute(ZMeterCLIOptions.parse(["statusline"]))
        XCTAssertEqual(statusSaved.exitCode, 0)
        XCTAssertTrue(statusSaved.stdout.contains("5h 25% used · 7d 60% used"))

        let usageSaved = try runner.execute(ZMeterCLIOptions.parse(["usage"]))
        XCTAssertEqual(usageSaved.exitCode, 0)
        XCTAssertTrue(usageSaved.stdout.contains("5h 25% used · 7d 60% used"))

        let quotaOverride = try runner.execute(ZMeterCLIOptions.parse(["quota", "--orientation", "remaining"]))
        XCTAssertEqual(quotaOverride.exitCode, 0)
        XCTAssertTrue(quotaOverride.stdout.contains("5h 75% left · 7d 40% left"))

        let statusOverride = try runner.execute(ZMeterCLIOptions.parse(["statusline", "--orientation=remaining"]))
        XCTAssertEqual(statusOverride.exitCode, 0)
        XCTAssertTrue(statusOverride.stdout.contains("5h 75% · 7d 40%"))
    }
}
