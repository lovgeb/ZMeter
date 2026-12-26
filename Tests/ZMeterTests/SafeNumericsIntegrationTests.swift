import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class SafeNumericsIntegrationTests: XCTestCase {
    private func localDayString(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = Calendar.current.timeZone
        return formatter.string(from: date)
    }

    func testOmpUsageParserRemainingLabelHandlesExtremeFloats() throws {
        let json = """
        {
          "reports": [
            {
              "provider": "anthropic",
              "plan": "Max",
              "limits": [
                {
                  "id": "extreme-pair",
                  "label": "Requests",
                  "amount": {
                    "remainingFraction": 0.5,
                    "remaining": 1e20,
                    "limit": 1e20,
                    "unit": "requests"
                  }
                },
                {
                  "id": "extreme-single",
                  "label": "Credits",
                  "amount": {
                    "remainingFraction": 0.25,
                    "remaining": 1e20,
                    "unit": "credits"
                  }
                },
                {
                  "id": "normal-pair",
                  "label": "Normal",
                  "amount": {
                    "remainingFraction": 0.426,
                    "remaining": 42.6,
                    "limit": 100.0,
                    "unit": "calls"
                  }
                }
              ]
            }
          ]
        }
        """
        let parsed = try OmpUsageParser.parse(data: Data(json.utf8))
        let quota = try XCTUnwrap(parsed.quotas.first)
        let byLabel = Dictionary(uniqueKeysWithValues: quota.metrics.map { ($0.label, $0) })
        XCTAssertNil(byLabel["Requests"]?.remainingLabel)
        XCTAssertNil(byLabel["Credits"]?.remainingLabel)
        XCTAssertEqual(byLabel["Normal"]?.remainingLabel, "43/100 calls")
    }

    func testQuotaParserBuildAllClampsRemainingPercent() {
        let entry = UsageEntry(
            provider: "claude",
            plan: "Pro",
            metrics: [
                UsageMetric(label: "5h", remaining_percent: 1e20, remaining_label: nil, resets_at: nil),
                UsageMetric(label: "Weekly", remaining_percent: -15, remaining_label: nil, resets_at: nil),
                UsageMetric(label: "NaNMetric", remaining_percent: .nan, remaining_label: "fallback", resets_at: nil),
                UsageMetric(label: "InfMetric", remaining_percent: .infinity, remaining_label: nil, resets_at: nil),
                UsageMetric(label: "Normal", remaining_percent: 73.5, remaining_label: nil, resets_at: nil)
            ]
        )

        let quotas = QuotaParser.buildAll(from: [entry])
        XCTAssertEqual(quotas.count, 1)
        guard let quota = quotas.first else {
            XCTFail("Expected one quota")
            return
        }
        XCTAssertEqual(quota.sessionRemainingPercent, 100)
        XCTAssertEqual(quota.weeklyRemainingPercent, 0)

        let byLabel = Dictionary(uniqueKeysWithValues: quota.metrics.map { ($0.label, $0) })
        XCTAssertEqual(byLabel["5h"]?.remainingPercent, 100)
        XCTAssertEqual(byLabel["Weekly"]?.remainingPercent, 0)
        XCTAssertNil(byLabel["NaNMetric"]?.remainingPercent)
        XCTAssertNil(byLabel["InfMetric"]?.remainingPercent)
        XCTAssertEqual(byLabel["Normal"]?.remainingPercent, 73.5)
    }

    func testGraphJSONAndBucketSaturate() {
        let hourly = HourlyJSON.Entry(
            hour: "10",
            clients: ["claude"],
            models: ["claude-opus-4"],
            input: Int.max,
            output: 1,
            cacheRead: 2,
            cacheWrite: 3,
            messageCount: 1
        )
        XCTAssertEqual(hourly.tokens, Int.max)

        let breakdown = GraphJSON.TokenBreakdown(
            input: Int.max,
            output: 1,
            cacheRead: 2,
            cacheWrite: 3,
            reasoning: 4
        )
        XCTAssertEqual(breakdown.total, Int.max)

        var bucket = Bucket()
        bucket.add(tokens: Int.max, input: Int.max, output: 1, cacheRead: 1, reasoning: 1, pricedTokens: Int.max)
        bucket.add(tokens: 1, input: 1, output: Int.max, cacheRead: Int.max, reasoning: Int.max, pricedTokens: 1)
        XCTAssertEqual(bucket.tokens, Int.max)
        XCTAssertEqual(bucket.input, Int.max)
        XCTAssertEqual(bucket.output, Int.max)
        XCTAssertEqual(bucket.cacheRead, Int.max)
        XCTAssertEqual(bucket.reasoning, Int.max)
        XCTAssertEqual(bucket.unpricedTokens, 0)
    }

    func testSnapshotBuilderSaturates() {
        let now = Date()
        let todayKey = localDayString(for: now)
        let row = GraphJSON.ClientRow(
            client: "claude",
            modelId: "claude-opus-4",
            tokens: GraphJSON.TokenBreakdown(
                input: Int.max,
                output: 1,
                cacheRead: 0,
                cacheWrite: Int.max,
                reasoning: 0
            )
        )
        let graph = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: Int.max),
            contributions: [
                GraphJSON.Contribution(
                    date: todayKey,
                    totals: GraphJSON.Totals(tokens: Int.max, messages: Int.max),
                    clients: [row, row]
                )
            ]
        )
        let snapshot = SnapshotBuilder.build(from: graph, now: now)
        XCTAssertEqual(snapshot.today.tokens, Int.max)
        XCTAssertEqual(SafeNumerics.sumSaturating(snapshot.period(.day).modelTotals.map(\.cacheWrite)), Int.max)
    }

    func testMonthlyAndYearlyBuildersSaturate() throws {
        var agentA = MonthlyAgentAcc()
        agentA.tokens = Int.max
        agentA.input = Int.max
        agentA.dayTokens["2026-04-01"] = Int.max
        agentA.models["claude-opus-4"] = MonthlyModelAcc(
            tokens: Int.max,
            input: Int.max,
            output: 0,
            cacheRead: 0,
            cacheWrite: 0,
            reasoning: 0,
            days: ["2026-04-01"]
        )

        var agentB = MonthlyAgentAcc()
        agentB.tokens = 1
        agentB.input = 1
        agentB.dayTokens["2026-04-01"] = 1
        agentB.models["claude-opus-4"] = MonthlyModelAcc(
            tokens: 1,
            input: 1,
            output: 0,
            cacheRead: 0,
            cacheWrite: 0,
            reasoning: 0,
            days: ["2026-04-01"]
        )

        let months = MonthlyBuilder.finalize(
            ["2026-04": ["claude": agentA, "codex": agentB]],
            monthMessages: ["2026-04": Int.max]
        )
        let month = try XCTUnwrap(months.first)
        XCTAssertEqual(month.tokens, Int.max)
        XCTAssertEqual(month.days.first?.totalTokens, Int.max)

        let years = YearlyBuilder.finalize(from: [month, month])
        let year = try XCTUnwrap(years.first)
        XCTAssertEqual(year.tokens, Int.max)
        XCTAssertEqual(year.messages, Int.max)
    }

    func testReportProjectionHandlesExtremeValues() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let generatedAt = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 4, day: 1)))

        let extremeProjection = ReportProjection.calculate(
            tokens: Int.max,
            key: "2026-04",
            at: generatedAt,
            calendar: calendar
        )
        XCTAssertEqual(extremeProjection?.paceTokens, Int.max)
        XCTAssertEqual(extremeProjection?.projectedTotal, Int.max)

        let normalDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 4, day: 10)))
        let normalProjection = ReportProjection.calculate(
            tokens: 300_000,
            key: "2026-04",
            at: normalDate,
            calendar: calendar
        )
        XCTAssertEqual(normalProjection?.paceTokens, 30000)
        XCTAssertEqual(normalProjection?.projectedTotal, 900_000)
    }
}

final class SafeNumericsFormatterTests: XCTestCase {
    @MainActor
    func testQuotaFormattersHandleExtremeAndNonFinitePercents() {
        let extremeQuota = ProviderQuota(
            provider: "Claude",
            plan: "Pro",
            sessionRemainingPercent: 1e20,
            sessionResetsAt: nil,
            weeklyRemainingPercent: .nan,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 1e20, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "Weekly", remainingPercent: .nan, remainingLabel: "fallback", resetsAt: nil),
                QuotaMetricItem(label: "Extra", remainingPercent: .infinity, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "Neg", remainingPercent: -10, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "Normal", remainingPercent: 73.6, remainingLabel: nil, resetsAt: nil)
            ]
        )

        let emptyGraph = GraphJSON(summary: GraphJSON.Summary(totalTokens: 0), contributions: [])
        let snapshot = SnapshotBuilder.build(from: emptyGraph)

        let tooltip = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: nil,
            statusBarQuotas: [extremeQuota],
            activeQuotas: [extremeQuota],
            statusBarStyle: .rings,
            chinese: false
        )
        XCTAssertTrue(tooltip.contains("5h 100% left"))
        XCTAssertTrue(tooltip.contains("Weekly fallback"))
        XCTAssertFalse(tooltip.contains("Extra"))
        XCTAssertTrue(tooltip.contains("Neg 0% left"))
        XCTAssertTrue(tooltip.contains("Normal 74% left"))

        let accessibility = StatusBarView.accessibilityText(
            tokens: "0",
            quotas: [extremeQuota],
            chinese: false
        )
        XCTAssertTrue(accessibility.contains("5h 100% remaining"))
        XCTAssertFalse(accessibility.contains("weekly"))

        let otherTooltip = DashboardView.otherQuotaTooltip(extremeQuota, chinese: false)
        XCTAssertTrue(otherTooltip.contains("5h 100%"))
        XCTAssertTrue(otherTooltip.contains("Neg 0%"))
        XCTAssertTrue(otherTooltip.contains("Normal 74%"))

        let lowEvent = QuotaAlertEvent(
            providerKey: "claude",
            providerName: "Claude",
            window: .session,
            kind: .low(remainingPercent: .nan, thresholdPercent: 20, resetsAt: nil)
        )
        let alertContent = QuotaNotificationContentBuilder.content(for: lowEvent, chinese: false)
        XCTAssertTrue(alertContent.title.contains("0% left"))
    }
}
