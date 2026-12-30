import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class SpendBudgetCurrencyTests: XCTestCase {
    private let fxRates = ExchangeRateTable(
        rates: [.eur: 0.92, .cny: 7.25, .jpy: 155.0],
        updatedAt: Date(timeIntervalSince1970: 1_750_000_000),
        source: .live
    )

    private func context(for currency: SubscriptionCurrency) -> CurrencyDisplayContext {
        CurrencyDisplayContext(currency: currency, exchangeRates: fxRates)
    }

    func testCapFormattingAcrossCurrenciesAndZeroDecimalJPY() {
        let usd = context(for: .usd)
        let eur = context(for: .eur)
        let cny = context(for: .cny)
        let jpy = context(for: .jpy)

        XCTAssertEqual(SpendBudgetFormatter.cap(100, currencyContext: usd), "$100")
        XCTAssertEqual(SpendBudgetFormatter.cap(10.5, currencyContext: usd), "$10.50")
        XCTAssertEqual(SpendBudgetFormatter.cap(0, currencyContext: usd), "$0")
        XCTAssertEqual(SpendBudgetFormatter.cap(.nan, currencyContext: usd), "$0")

        XCTAssertEqual(SpendBudgetFormatter.cap(100, currencyContext: eur), "€92")
        XCTAssertEqual(SpendBudgetFormatter.cap(10, currencyContext: eur), "€9.20")
        XCTAssertEqual(SpendBudgetFormatter.cap(50, currencyContext: eur), "€46")
        XCTAssertEqual(SpendBudgetFormatter.cap(0, currencyContext: eur), "€0")

        XCTAssertEqual(SpendBudgetFormatter.cap(100, currencyContext: cny), "¥725")
        XCTAssertEqual(SpendBudgetFormatter.cap(10, currencyContext: cny), "¥72.50")
        XCTAssertEqual(SpendBudgetFormatter.cap(200, currencyContext: cny), "¥1450")

        XCTAssertEqual(SpendBudgetFormatter.cap(100, currencyContext: jpy), "¥15500")
        XCTAssertEqual(SpendBudgetFormatter.cap(4.25, currencyContext: jpy), "¥659")
        XCTAssertEqual(SpendBudgetFormatter.cap(0, currencyContext: jpy), "¥0")
    }

    func testCompactMenuBarReadoutForUSDAndEUR() {
        let monthlySettings = QuotaDisplaySettings(readoutMode: .spend, monthlySpendCapUSD: 100)
        let dailySettings = QuotaDisplaySettings(readoutMode: .spend, dailySpendCapUSD: 10)

        XCTAssertEqual(
            SpendBudgetFormatter.menuBarReadout(
                todaySpendUSD: 4.20,
                monthSpendUSD: 64.20,
                settings: monthlySettings,
                currencyContext: context(for: .usd)
            ),
            "$64/$100"
        )
        XCTAssertEqual(
            SpendBudgetFormatter.menuBarReadout(
                todaySpendUSD: 4.20,
                monthSpendUSD: 64.20,
                settings: monthlySettings,
                currencyContext: context(for: .eur)
            ),
            "€59/€92"
        )
        XCTAssertEqual(
            SpendBudgetFormatter.menuBarReadout(
                todaySpendUSD: 5.0,
                monthSpendUSD: 64.20,
                settings: dailySettings,
                currencyContext: context(for: .eur)
            ),
            "€4.60/€9.20"
        )
    }

    func testCompactMenuBarReadoutForCNYAndZeroDecimalJPY() {
        let monthlySettings = QuotaDisplaySettings(readoutMode: .spend, monthlySpendCapUSD: 100)
        let uncappedSettings = QuotaDisplaySettings(readoutMode: .spend)

        XCTAssertEqual(
            SpendBudgetFormatter.menuBarReadout(
                todaySpendUSD: 4.20,
                monthSpendUSD: 64.20,
                settings: monthlySettings,
                currencyContext: context(for: .cny)
            ),
            "¥465/¥725"
        )
        XCTAssertEqual(
            SpendBudgetFormatter.menuBarReadout(
                todaySpendUSD: 4.20,
                monthSpendUSD: 64.20,
                settings: monthlySettings,
                currencyContext: context(for: .jpy)
            ),
            "¥10.0K/¥15.5K"
        )
        XCTAssertEqual(
            SpendBudgetFormatter.menuBarReadout(
                todaySpendUSD: 5.0,
                monthSpendUSD: nil,
                settings: uncappedSettings,
                currencyContext: context(for: .jpy)
            ),
            "¥775"
        )
    }

    func testNormalWarningAndOverageFormattingAcrossCurrencies() throws {
        let normal = try XCTUnwrap(
            SpendBudgetEvaluator.evaluate(spentUSD: 64.20, capUSD: 100, period: .month, pace: .onPace)
        )
        let warning = try XCTUnwrap(
            SpendBudgetEvaluator.evaluate(spentUSD: 80, capUSD: 100, period: .month)
        )
        let overage = try XCTUnwrap(
            SpendBudgetEvaluator.evaluate(spentUSD: 54, capUSD: 50, period: .month)
        )

        let eur = context(for: .eur)
        let cny = context(for: .cny)
        let jpy = context(for: .jpy)

        XCTAssertEqual(
            SpendBudgetFormatter.statusSummary(for: normal, currencyContext: eur, chinese: false),
            "64% used · On pace"
        )
        XCTAssertEqual(
            SpendBudgetFormatter.statusSummary(for: warning, currencyContext: eur, chinese: false),
            "80% used · Near cap"
        )
        XCTAssertEqual(
            SpendBudgetFormatter.statusSummary(for: overage, currencyContext: eur, chinese: false),
            "108% used · +€3.68 over"
        )
        XCTAssertEqual(
            SpendBudgetFormatter.agentCapBadgeText(for: normal, currencyContext: eur, chinese: false),
            "Cap €92 · 64%"
        )
        XCTAssertEqual(
            SpendBudgetFormatter.agentCapBadgeText(for: overage, currencyContext: eur, chinese: false),
            "Cap €46 · +€3.68 over"
        )
        XCTAssertEqual(
            SpendBudgetFormatter.agentCapBadgeText(for: overage, currencyContext: cny, chinese: true),
            "上限 ¥362.50 · 超出 +¥29"
        )
        XCTAssertEqual(
            SpendBudgetFormatter.agentCapBadgeText(for: overage, currencyContext: jpy, chinese: false),
            "Cap ¥7750 · +¥620 over"
        )
    }

    func testMenuBarAccessibilitySummaryAcrossCurrencies() {
        let monthlySettings = QuotaDisplaySettings(readoutMode: .spend, monthlySpendCapUSD: 100)
        let dailySettings = QuotaDisplaySettings(readoutMode: .spend, dailySpendCapUSD: 10)
        let uncappedSettings = QuotaDisplaySettings(readoutMode: .spend)

        let eurMonthly = SpendBudgetFormatter.menuBarAccessibilitySummary(
            todaySpendUSD: 4.20,
            monthSpendUSD: 64.20,
            settings: monthlySettings,
            currencyContext: context(for: .eur),
            chinese: false
        )
        XCTAssertEqual(eurMonthly, "monthly spend €59.06 of €92 (64% used)")

        let jpyOverage = SpendBudgetFormatter.menuBarAccessibilitySummary(
            todaySpendUSD: 12.0,
            monthSpendUSD: 64.20,
            settings: dailySettings,
            currencyContext: context(for: .jpy),
            chinese: false
        )
        XCTAssertEqual(jpyOverage, "daily spend ¥1860 of ¥1550 (+¥310 over)")

        let cnyUncapped = SpendBudgetFormatter.menuBarAccessibilitySummary(
            todaySpendUSD: 4.0,
            monthSpendUSD: nil,
            settings: uncappedSettings,
            currencyContext: context(for: .cny),
            chinese: true
        )
        XCTAssertEqual(cnyUncapped, "今日花费 ¥29.00")
    }
}

extension SpendBudgetCurrencyTests {
    func testSubscriptionFmtTotalsRespectPreferredCurrency() {
        let subs: [String: [AgentSubscription]] = [
            "claude": [AgentSubscription(amount: 20, currency: .usd, cycle: .monthly)],
            "cursor": [AgentSubscription(amount: 18, currency: .eur, cycle: .monthly)]
        ]
        XCTAssertEqual(
            SubscriptionFmt.monthlyTotal(subs, preferredCurrency: .eur),
            "€18 + $20 \(BillingCycle.monthly.shortUnit)"
        )
        XCTAssertEqual(
            SubscriptionFmt.yearlyTotal(subs, preferredCurrency: .eur),
            "€216 + $240 \(BillingCycle.yearly.shortUnit)"
        )
        XCTAssertEqual(
            SubscriptionFmt.monthlyTotal(for: subs.values.flatMap { $0 }, preferredCurrency: .eur),
            "€18 + $20 \(BillingCycle.monthly.shortUnit)"
        )
    }

    func testSubscriptionLedgerBuilderAgentSummariesRespectCurrencyContext() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let subs: [String: [AgentSubscription]] = [
            "claude": [
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-05-01"),
                AgentSubscription(amount: 18, currency: .eur, cycle: .monthly, startDate: "2026-05-02")
            ]
        ]
        let model = SubscriptionLedgerBuilder.buildYear(
            2026,
            from: subs,
            calendar: cal,
            currencyContext: context(for: .eur)
        )
        let summary = try XCTUnwrap(model.agentSummaries.first)
        XCTAssertEqual(summary.expenseTotal, "€18 + $20")
        XCTAssertEqual(summary.netTotal, "€18 + $20")
    }

    @MainActor
    func testStatusBarStateUpdatesImmediatelyWhenFXRatesChange() throws {
        let state = StatusBarState()
        let settings = QuotaDisplaySettings(readoutMode: .spend, monthlySpendCapUSD: 100)
        let snapshot = try makeSnapshot(todayCostUSD: 5, earlierMonthCostUSD: 45)

        let eurV1 = CurrencyDisplayContext(
            currency: .eur,
            exchangeRates: ExchangeRateTable(rates: [.eur: 0.90], updatedAt: nil, source: .cached)
        )
        XCTAssertTrue(
            state.update(snapshot: snapshot, quotas: [], quotaSettings: settings, currencyContext: eurV1)
        )
        XCTAssertEqual(state.content.formattedSpendReadout, "€45/€90")

        let eurV2 = CurrencyDisplayContext(
            currency: .eur,
            exchangeRates: ExchangeRateTable(rates: [.eur: 0.80], updatedAt: nil, source: .live)
        )
        XCTAssertTrue(
            state.update(snapshot: snapshot, quotas: [], quotaSettings: settings, currencyContext: eurV2)
        )
        XCTAssertEqual(state.content.formattedSpendReadout, "€40/€80")
    }

    private func makeSnapshot(todayCostUSD: Double, earlierMonthCostUSD: Double) throws -> UsageSnapshot {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 10, day: 15, hour: 12)))
        let tokens = GraphJSON.TokenBreakdown(input: 800, output: 200, cacheRead: 0, cacheWrite: 0, reasoning: 0)
        let contributions = [
            GraphJSON.Contribution(
                date: "2026-10-15",
                totals: GraphJSON.Totals(tokens: 1000, messages: 1),
                clients: [GraphJSON.ClientRow(
                    client: "claude",
                    modelId: "claude-sonnet-4",
                    tokens: tokens,
                    cost: todayCostUSD
                )]
            ),
            GraphJSON.Contribution(
                date: "2026-10-05",
                totals: GraphJSON.Totals(tokens: 1000, messages: 1),
                clients: [
                    GraphJSON.ClientRow(
                        client: "claude",
                        modelId: "claude-sonnet-4",
                        tokens: tokens,
                        cost: earlierMonthCostUSD
                    )
                ]
            )
        ]
        let graph = GraphJSON(
            summary: GraphJSON.Summary(
                totalTokens: 2000,
                totalCost: todayCostUSD + earlierMonthCostUSD
            ),
            contributions: contributions
        )
        return SnapshotBuilder.build(from: graph, now: now, calendar: cal)
    }
}
