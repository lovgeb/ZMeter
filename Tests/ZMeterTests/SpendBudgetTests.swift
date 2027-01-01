import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class SpendBudgetTests: XCTestCase {
    private func makeIsolatedDefaults() throws -> UserDefaults {
        let suiteName = "com.zmeter.tests.spendbudget.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return defaults
    }

    private func utcCalendar() throws -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        return cal
    }

    private func makePeriodSnapshot(
        period: TimePeriod,
        offset: Int = 0,
        spentUSD: Double,
        tokens: Int = 1000,
        pricedTokens: Int = 1000,
        agentSpendUSD: [String: Double] = [:],
        calendar: Calendar
    ) -> PeriodSnapshot {
        let start = calendar.date(from: DateComponents(year: 2026, month: 10, day: 1)) ?? Date()
        let end = calendar.date(from: DateComponents(year: 2026, month: 10, day: 31)) ?? Date()
        let bucket = Bucket(
            tokens: tokens,
            estimatedCostUSD: spentUSD,
            pricedTokens: pricedTokens
        )
        var subscriptionUsage: [String: SubscriptionSourceUsage] = [:]
        for (agentKey, cost) in agentSpendUSD {
            let canonical = SubscriptionAttribution.canonicalKey(for: agentKey)
            let agentBucket = Bucket(tokens: tokens, estimatedCostUSD: cost, pricedTokens: pricedTokens)
            subscriptionUsage[canonical] = SubscriptionSourceUsage(
                providerKey: canonical,
                bucket: agentBucket,
                agents: []
            )
        }
        return PeriodSnapshot(
            period: period,
            offset: offset,
            granularity: .daily,
            startKey: "2026-10-01",
            endKey: "2026-10-31",
            calendarStartDate: start,
            calendarEndDate: end,
            spanDays: 31,
            activeDays: 10,
            bucket: bucket,
            previousTokens: 0,
            previousStartKey: "2026-09-01",
            previousEndKey: "2026-09-30",
            modelBars: [],
            agentBars: [],
            agentModelBars: [:],
            modelTotals: [],
            modelClients: [:],
            agentTotals: [],
            modelsByAgent: [:],
            subscriptionUsage: subscriptionUsage
        )
    }

    func testCapSanitizationAndParsing() {
        XCTAssertNil(SpendBudgetSanitizer.sanitizeCapUSD(nil))
        XCTAssertNil(SpendBudgetSanitizer.sanitizeCapUSD(0))
        XCTAssertNil(SpendBudgetSanitizer.sanitizeCapUSD(-10))
        XCTAssertNil(SpendBudgetSanitizer.sanitizeCapUSD(.nan))
        XCTAssertNil(SpendBudgetSanitizer.sanitizeCapUSD(.infinity))
        XCTAssertNil(SpendBudgetSanitizer.sanitizeCapUSD(0.001))

        XCTAssertEqual(SpendBudgetSanitizer.sanitizeCapUSD(0.01), 0.01)
        XCTAssertEqual(SpendBudgetSanitizer.sanitizeCapUSD(99.999), 100.0)
        XCTAssertEqual(SpendBudgetSanitizer.sanitizeCapUSD(50.256), 50.26)

        XCTAssertEqual(SpendBudgetSanitizer.parseCapUSD("100"), 100)
        XCTAssertEqual(SpendBudgetSanitizer.parseCapUSD(" $50.50 "), 50.5)
        XCTAssertEqual(SpendBudgetSanitizer.parseCapUSD("1,200"), 1200)
        XCTAssertNil(SpendBudgetSanitizer.parseCapUSD(""))
        XCTAssertNil(SpendBudgetSanitizer.parseCapUSD("-50"))
        XCTAssertNil(SpendBudgetSanitizer.parseCapUSD("0"))
        XCTAssertNil(SpendBudgetSanitizer.parseCapUSD("abc"))

        let sanitized = SpendBudgetSanitizer.sanitizeAgentCapsUSD([
            "CLAUDE": 80,
            "claude": 50,
            "  ": 20,
            "codex": 0,
            "cursor": 40.5
        ])
        XCTAssertEqual(sanitized, ["claude": 50, "cursor": 40.5])
    }

    func testThresholdClassificationAndOverageFormatting() throws {
        let normal = try XCTUnwrap(
            SpendBudgetEvaluator.evaluate(spentUSD: 64.20, capUSD: 100, period: .month, pace: .onPace)
        )
        XCTAssertEqual(normal.severity, .normal)
        XCTAssertEqual(normal.percentUsed, 64)
        XCTAssertEqual(normal.clampedProgress, 0.642, accuracy: 0.0001)
        XCTAssertEqual(normal.overageUSD, 0)
        XCTAssertEqual(SpendBudgetFormatter.statusSummary(for: normal, chinese: false), "64% used · On pace")

        let warningAt75 = try XCTUnwrap(
            SpendBudgetEvaluator.evaluate(spentUSD: 75, capUSD: 100, period: .month)
        )
        XCTAssertEqual(warningAt75.severity, .warning)
        XCTAssertEqual(warningAt75.percentUsed, 75)
        XCTAssertEqual(warningAt75.overageUSD, 0)

        let warningAt100 = try XCTUnwrap(
            SpendBudgetEvaluator.evaluate(spentUSD: 50, capUSD: 50, period: .month)
        )
        XCTAssertEqual(warningAt100.severity, .warning)
        XCTAssertEqual(warningAt100.overageUSD, 0)

        let overage = try XCTUnwrap(
            SpendBudgetEvaluator.evaluate(spentUSD: 54, capUSD: 50, period: .month)
        )
        XCTAssertEqual(overage.severity, .overage)
        XCTAssertEqual(overage.percentUsed, 108)
        XCTAssertEqual(overage.clampedProgress, 1.0)
        XCTAssertEqual(overage.overageUSD, 4.0, accuracy: 0.0001)
        XCTAssertEqual(overage.pace, .overBudget)
        XCTAssertEqual(SpendBudgetFormatter.overageLabel(overage.overageUSD, chinese: false), "+$4 over")
        XCTAssertEqual(SpendBudgetFormatter.overageLabel(4.25, chinese: false), "+$4.25 over")
        XCTAssertEqual(SpendBudgetFormatter.agentCapBadgeText(for: overage, chinese: false), "Cap $50 · +$4 over")
        XCTAssertEqual(SpendBudgetFormatter.overageLabel(4.0, chinese: true), "超出 +$4")
    }

    func testPeriodAndAgentEvaluationRespectsPeriodKindAndPartialCoverage() throws {
        let cal = try utcCalendar()
        let refDate = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 10, day: 20, hour: 12)))
        let settings = QuotaDisplaySettings(
            dailySpendCapUSD: 15,
            monthlySpendCapUSD: 100,
            agentMonthlySpendCapsUSD: ["claude": 50, "codex": 40]
        )

        let monthPeriod = makePeriodSnapshot(
            period: .month,
            spentUSD: 64.20,
            tokens: 2000,
            pricedTokens: 1500,
            agentSpendUSD: ["claude": 54.0, "codex": 10.20],
            calendar: cal
        )
        let monthEval = try XCTUnwrap(
            SpendBudgetEvaluator.evaluatePeriod(monthPeriod, settings: settings, referenceDate: refDate, calendar: cal)
        )
        XCTAssertEqual(monthEval.severity, .normal)
        XCTAssertTrue(monthEval.hasPartialCostCoverage)
        XCTAssertEqual(monthEval.pace, .onPace)

        let claudeEval = try XCTUnwrap(SpendBudgetEvaluator.evaluateAgent(
            "claude",
            in: monthPeriod,
            settings: settings
        ))
        XCTAssertEqual(claudeEval.severity, .overage)
        XCTAssertEqual(claudeEval.overageUSD, 4.0, accuracy: 0.0001)

        let codexEval = try XCTUnwrap(SpendBudgetEvaluator.evaluateAgent("codex", in: monthPeriod, settings: settings))
        XCTAssertEqual(codexEval.severity, .normal)
        XCTAssertEqual(codexEval.percentUsed, 26)
        XCTAssertEqual(SpendBudgetFormatter.agentCapBadgeText(for: codexEval, chinese: false), "Cap $40 · 26%")

        let dayPeriod = makePeriodSnapshot(period: .day, spentUSD: 12, calendar: cal)
        let dayEval = try XCTUnwrap(
            SpendBudgetEvaluator.evaluatePeriod(dayPeriod, settings: settings, referenceDate: refDate, calendar: cal)
        )
        XCTAssertEqual(dayEval.period, .day)
        XCTAssertEqual(dayEval.severity, .warning)
        XCTAssertNil(SpendBudgetEvaluator.evaluateAgent("claude", in: dayPeriod, settings: settings))

        let weekPeriod = makePeriodSnapshot(period: .week, spentUSD: 40, calendar: cal)
        XCTAssertNil(SpendBudgetEvaluator.evaluatePeriod(weekPeriod, settings: settings))
    }

    func testMenuBarSpendReadoutAndAccessibility() {
        let monthlySettings = QuotaDisplaySettings(readoutMode: .spend, monthlySpendCapUSD: 100)
        let monthlyReadout = SpendBudgetFormatter.menuBarReadout(
            todaySpendUSD: 4.20,
            monthSpendUSD: 64.20,
            settings: monthlySettings
        )
        XCTAssertEqual(monthlyReadout, "$64/$100")

        let dailySettings = QuotaDisplaySettings(readoutMode: .spend, dailySpendCapUSD: 20)
        XCTAssertEqual(
            SpendBudgetFormatter.menuBarReadout(todaySpendUSD: 8.50, monthSpendUSD: 64.20, settings: dailySettings),
            "$8.50/$20"
        )

        let uncappedSettings = QuotaDisplaySettings(readoutMode: .spend)
        XCTAssertEqual(
            SpendBudgetFormatter.menuBarReadout(todaySpendUSD: 4.20, monthSpendUSD: 64.20, settings: uncappedSettings),
            "$4.20"
        )
        XCTAssertEqual(
            SpendBudgetFormatter.menuBarReadout(todaySpendUSD: nil, monthSpendUSD: nil, settings: uncappedSettings),
            "—"
        )

        let mode = StatusBarQuotaMode(items: [])
        XCTAssertEqual(
            StatusBarView.readoutText(mode: mode, tokens: "12.3K", spend: "$64/$100", readoutMode: .spend),
            "$64/$100"
        )

        let summary = SpendBudgetFormatter.menuBarAccessibilitySummary(
            todaySpendUSD: 4.20,
            monthSpendUSD: 64.20,
            settings: monthlySettings,
            chinese: false
        )
        XCTAssertEqual(summary, "monthly spend $64.20 of $100 (64% used)")

        let accessibility = StatusBarView.accessibilityText(
            tokens: "12.3K",
            mode: mode,
            spendSummary: summary,
            chinese: false
        )
        XCTAssertTrue(accessibility.contains("monthly spend $64.20 of $100 (64% used)"))
        XCTAssertEqual(StatusBarReadoutMode.spend.shortTitle(chinese: false), "Spend")
    }

    func testLegacyDecodingAndPortablePreferencesRoundTrip() throws {
        let legacyJSON = """
        {
          "statusBarStyle": "rings",
          "ringStyle": "rainbowSegments",
          "readoutMode": "tokens",
          "quotaOrientation": "remaining"
        }
        """
        let legacyDecoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacyDecoded.dailySpendCapUSD)
        XCTAssertNil(legacyDecoded.monthlySpendCapUSD)
        XCTAssertTrue(legacyDecoded.agentMonthlySpendCapsUSD.isEmpty)

        let defaults = try makeIsolatedDefaults()
        let configured = QuotaDisplaySettings(
            readoutMode: .spend,
            dailySpendCapUSD: 15,
            monthlySpendCapUSD: 100,
            agentMonthlySpendCapsUSD: ["claude": 50, "codex": 40]
        )
        QuotaDisplayPersistence.save(configured, to: defaults)
        let reloaded = QuotaDisplayPersistence.load(from: defaults)
        XCTAssertEqual(reloaded, configured)

        let exported = PortablePreferencesStore.exportBundle(from: defaults)
        XCTAssertEqual(exported.schemaVersion, 1)
        let encoded = try PortablePreferencesStore.encode(exported)
        let decoded = try PortablePreferencesStore.decode(from: encoded)
        XCTAssertEqual(decoded.quotaSettings.dailySpendCapUSD, 15)
        XCTAssertEqual(decoded.quotaSettings.monthlySpendCapUSD, 100)
        XCTAssertEqual(decoded.quotaSettings.agentMonthlySpendCapsUSD, ["claude": 50, "codex": 40])
        XCTAssertEqual(decoded.quotaSettings.readoutMode, .spend)

        let preview = PortablePreferencesImportPreview(
            fileURL: URL(filePath: "/tmp/zmeter-preferences.json"),
            bundle: decoded,
            currentSettings: .default,
            currentSubscriptions: [:]
        )
        XCTAssertEqual(preview.displayChangeCount, 4)
    }
}

@MainActor
extension SpendBudgetTests {
    func testDailyAndMonthlyCapApplyBlankClearAndInvalidValidation() throws {
        let defaults = try makeIsolatedDefaults()
        let store = Store(defaults: defaults)

        var dailyInput = " $25.50 "
        var validationError: String? = "stale error"
        SpendBudgetSettingsSection.applyCap(input: &dailyInput, validationError: &validationError) {
            store.setDailySpendCapUSD($0)
        }
        XCTAssertNil(validationError)
        XCTAssertEqual(store.quotaSettings.dailySpendCapUSD, 25.5)
        XCTAssertEqual(dailyInput, "25.50")

        // Invalid input retains field text, leaves stored cap intact, and reports a warning.
        dailyInput = "not-a-number"
        SpendBudgetSettingsSection.applyCap(input: &dailyInput, validationError: &validationError) {
            store.setDailySpendCapUSD($0)
        }
        XCTAssertNotNil(validationError)
        XCTAssertEqual(dailyInput, "not-a-number")
        XCTAssertEqual(store.quotaSettings.dailySpendCapUSD, 25.5)

        // Blank or whitespace-only input clears the stored cap, field text, and validation error.
        dailyInput = "   \n "
        SpendBudgetSettingsSection.applyCap(input: &dailyInput, validationError: &validationError) {
            store.setDailySpendCapUSD($0)
        }
        XCTAssertNil(validationError)
        XCTAssertEqual(dailyInput, "")
        XCTAssertNil(store.quotaSettings.dailySpendCapUSD)

        // Monthly cap apply formats whole-dollar values and handles invalid + explicit clear paths.
        var monthlyInput = "120.00"
        SpendBudgetSettingsSection.applyCap(input: &monthlyInput, validationError: &validationError) {
            store.setMonthlySpendCapUSD($0)
        }
        XCTAssertNil(validationError)
        XCTAssertEqual(store.quotaSettings.monthlySpendCapUSD, 120)
        XCTAssertEqual(monthlyInput, "120")

        monthlyInput = "-10"
        SpendBudgetSettingsSection.applyCap(input: &monthlyInput, validationError: &validationError) {
            store.setMonthlySpendCapUSD($0)
        }
        XCTAssertNotNil(validationError)
        XCTAssertEqual(monthlyInput, "-10")
        XCTAssertEqual(store.quotaSettings.monthlySpendCapUSD, 120)

        SpendBudgetSettingsSection.clearCap(input: &monthlyInput, validationError: &validationError) {
            store.setMonthlySpendCapUSD($0)
        }
        XCTAssertNil(validationError)
        XCTAssertEqual(monthlyInput, "")
        XCTAssertNil(store.quotaSettings.monthlySpendCapUSD)
    }
}
