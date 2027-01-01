import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private actor MockSpendBudgetNotificationCenter: SpendBudgetNotificationCentering {
    var status: SpendBudgetNotificationAuthStatus
    var grantAuthorizationOnRequest: Bool
    private(set) var authorizationRequestCount = 0
    private(set) var deliveredPayloads: [SpendBudgetNotificationPayload] = []

    init(
        status: SpendBudgetNotificationAuthStatus = .authorized,
        grantAuthorizationOnRequest: Bool = true
    ) {
        self.status = status
        self.grantAuthorizationOnRequest = grantAuthorizationOnRequest
    }

    func authorizationStatus() async -> SpendBudgetNotificationAuthStatus {
        status
    }

    func requestAuthorization() async -> Bool {
        authorizationRequestCount += 1
        if grantAuthorizationOnRequest {
            status = .authorized
            return true
        }
        status = .denied
        return false
    }

    func deliver(_ payload: SpendBudgetNotificationPayload) async throws {
        deliveredPayloads.append(payload)
    }

    func snapshotDelivered() -> [SpendBudgetNotificationPayload] {
        deliveredPayloads
    }

    func snapshotRequestCount() -> Int {
        authorizationRequestCount
    }
}

final class SpendBudgetAlertsTests: XCTestCase {
    private func makeIsolatedDefaults() throws -> UserDefaults {
        let suiteName = "com.zmeter.tests.spendbudgetalerts.\(UUID().uuidString)"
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

    private func makeClientRow(client: String, modelId: String, cost: Double) -> GraphJSON.ClientRow {
        let tokens = GraphJSON.TokenBreakdown(input: 800, output: 200, cacheRead: 0, cacheWrite: 0, reasoning: 0)
        return GraphJSON.ClientRow(client: client, modelId: modelId, tokens: tokens, cost: cost)
    }

    private func makeSnapshot(
        year: Int = 2026,
        month: Int = 10,
        day: Int = 15,
        todayClaudeCostUSD: Double,
        earlierMonthClaudeCostUSD: Double = 0,
        earlierMonthCodexCostUSD: Double = 0
    ) throws -> UsageSnapshot {
        let cal = try utcCalendar()
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: year, month: month, day: day, hour: 12)))
        let todayKey = String(format: "%04d-%02d-%02d", year, month, day)
        let earlierKey = String(format: "%04d-%02d-%02d", year, month, max(1, day - 5))
        let totals = GraphJSON.Totals(tokens: 1000, messages: 1)

        var contributions = [
            GraphJSON.Contribution(
                date: todayKey,
                totals: totals,
                clients: [makeClientRow(client: "claude", modelId: "claude-sonnet-4", cost: todayClaudeCostUSD)]
            )
        ]

        var earlierClients: [GraphJSON.ClientRow] = []
        if earlierMonthClaudeCostUSD > 0 {
            earlierClients.append(makeClientRow(
                client: "claude",
                modelId: "claude-sonnet-4",
                cost: earlierMonthClaudeCostUSD
            ))
        }
        if earlierMonthCodexCostUSD > 0 {
            earlierClients.append(makeClientRow(client: "codex", modelId: "gpt-5", cost: earlierMonthCodexCostUSD))
        }
        if !earlierClients.isEmpty, earlierKey != todayKey {
            contributions.append(GraphJSON.Contribution(date: earlierKey, totals: totals, clients: earlierClients))
        }

        let totalCost = todayClaudeCostUSD + earlierMonthClaudeCostUSD + earlierMonthCodexCostUSD
        let graph = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 2000, totalCost: totalCost),
            contributions: contributions
        )
        return SnapshotBuilder.build(from: graph, now: now, calendar: cal)
    }

    func testCurrentBreachesEvaluateAcrossDailyMonthlyAndAgentCapsSortedBySeverity() throws {
        let snapshot = try makeSnapshot(
            todayClaudeCostUSD: 12,
            earlierMonthClaudeCostUSD: 98,
            earlierMonthCodexCostUSD: 32
        )
        let settings = QuotaDisplaySettings(
            dailySpendCapUSD: 15,
            monthlySpendCapUSD: 100,
            agentMonthlySpendCapsUSD: ["claude": 100, "codex": 40]
        )

        let breaches = SpendBudgetEvaluator.evaluateCurrentBreaches(in: snapshot, settings: settings)
        XCTAssertEqual(breaches.count, 4)
        XCTAssertEqual(breaches[0].scope, .monthly)
        XCTAssertEqual(breaches[0].severity, .overage)
        XCTAssertEqual(breaches[1].scope, .agent("claude"))
        XCTAssertEqual(breaches[1].severity, .overage)
        XCTAssertEqual(breaches[2].severity, .warning)
        XCTAssertEqual(breaches[3].severity, .warning)
    }

    @MainActor
    func testBannerDismissalReappearsOnEscalationAndPeriodRollover() throws {
        let defaults = try makeIsolatedDefaults()
        let mock = MockSpendBudgetNotificationCenter(status: .denied)
        let coordinator = SpendBudgetAlertCoordinator(center: mock, defaults: defaults)
        let store = Store(defaults: defaults, spendBudgetAlertCoordinator: coordinator)
        store.setMonthlySpendCapUSD(100)

        // 80% warning appears
        store.snapshot = try makeSnapshot(month: 10, day: 15, todayClaudeCostUSD: 80)
        let warningBreach = try XCTUnwrap(store.topVisibleSpendBudgetBreach)
        XCTAssertEqual(warningBreach.scope, .monthly)
        XCTAssertEqual(warningBreach.severity, .warning)
        XCTAssertEqual(warningBreach.periodKey, "2026-10-01")

        // Dismissing warning hides it while still in warning
        store.dismissSpendBudgetBreach(warningBreach)
        XCTAssertNil(store.topVisibleSpendBudgetBreach)

        // Escalating to overage in the same month re-surfaces automatically
        store.snapshot = try makeSnapshot(month: 10, day: 15, todayClaudeCostUSD: 112)
        let overageBreach = try XCTUnwrap(store.topVisibleSpendBudgetBreach)
        XCTAssertEqual(overageBreach.severity, .overage)

        // Rolling over to a new month re-surfaces warning automatically
        store.snapshot = try makeSnapshot(month: 11, day: 15, todayClaudeCostUSD: 82)
        let nextMonthBreach = try XCTUnwrap(store.topVisibleSpendBudgetBreach)
        XCTAssertEqual(nextMonthBreach.severity, .warning)
        XCTAssertEqual(nextMonthBreach.periodKey, "2026-11-01")
    }

    @MainActor
    func testNotificationCoordinatorDeduplicatesAcrossRefreshesAndRelaunches() async throws {
        let defaults = try makeIsolatedDefaults()
        let mock = MockSpendBudgetNotificationCenter(status: .notDetermined, grantAuthorizationOnRequest: true)
        let coordinator = SpendBudgetAlertCoordinator(center: mock, defaults: defaults)
        _ = Store(defaults: defaults, spendBudgetAlertCoordinator: coordinator)

        let initialRequests = await mock.snapshotRequestCount()
        XCTAssertEqual(initialRequests, 0)

        let authorized = await coordinator.requestAuthorizationIfNeeded()
        XCTAssertTrue(authorized)
        let afterRequest = await mock.snapshotRequestCount()
        XCTAssertEqual(afterRequest, 1)

        let fxRates = ExchangeRateTable(
            rates: [.eur: 0.92, .jpy: 155.0],
            updatedAt: Date(timeIntervalSince1970: 1_750_000_000),
            source: .live
        )
        let eurContext = CurrencyDisplayContext(currency: .eur, exchangeRates: fxRates)
        let settings = QuotaDisplaySettings(monthlySpendCapUSD: 100)
        let warningSnapshot = try makeSnapshot(month: 10, day: 15, todayClaudeCostUSD: 80)

        let first = await coordinator.evaluateAndNotifyNow(
            snapshot: warningSnapshot, settings: settings, currencyContext: eurContext,
            notificationsEnabled: true, chinese: false
        )
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first[0].title, "Monthly budget near cap")
        XCTAssertTrue(first[0].body.contains("€73.60"))
        XCTAssertTrue(first[0].body.contains("€92"))

        let duplicate = await coordinator.evaluateAndNotifyNow(
            snapshot: warningSnapshot, settings: settings, currencyContext: eurContext,
            notificationsEnabled: true, chinese: false
        )
        XCTAssertTrue(duplicate.isEmpty)

        let relaunchedCoordinator = SpendBudgetAlertCoordinator(center: mock, defaults: defaults)
        let afterRelaunch = await relaunchedCoordinator.evaluateAndNotifyNow(
            snapshot: warningSnapshot, settings: settings, currencyContext: eurContext,
            notificationsEnabled: true, chinese: false
        )
        XCTAssertTrue(afterRelaunch.isEmpty)

        let overageSnapshot = try makeSnapshot(month: 10, day: 15, todayClaudeCostUSD: 112.40)
        let escalated = await relaunchedCoordinator.evaluateAndNotifyNow(
            snapshot: overageSnapshot, settings: settings, currencyContext: eurContext,
            notificationsEnabled: true, chinese: false
        )
        XCTAssertEqual(escalated.count, 1)
        XCTAssertEqual(escalated[0].title, "Monthly budget exceeded")
        let allDelivered = await mock.snapshotDelivered()
        XCTAssertEqual(allDelivered.count, 2)
    }

    @MainActor
    func testPreferredCurrencyCapInputConvertsToUSDForEURJPYAndCNY() throws {
        let fxRates = ExchangeRateTable(
            rates: [.eur: 0.92, .jpy: 155.0, .cny: 7.25],
            updatedAt: Date(timeIntervalSince1970: 1_750_000_000),
            source: .live
        )
        struct CurrencyCapCase {
            let currency: SubscriptionCurrency
            let rawInput: String
            let expectedFormatted: String
        }
        let cases = [
            CurrencyCapCase(currency: .eur, rawInput: "€92", expectedFormatted: "92"),
            CurrencyCapCase(currency: .jpy, rawInput: "¥15,500", expectedFormatted: "15500"),
            CurrencyCapCase(currency: .cny, rawInput: "CNY 725", expectedFormatted: "725")
        ]

        let defaults = try makeIsolatedDefaults()
        let store = Store(defaults: defaults)
        var validationError: String?

        for testCase in cases {
            let context = CurrencyDisplayContext(currency: testCase.currency, exchangeRates: fxRates)
            var input = testCase.rawInput
            SpendBudgetSettingsSection.applyCap(
                input: &input,
                validationError: &validationError,
                currencyContext: context
            ) { store.setMonthlySpendCapUSD($0) }
            XCTAssertNil(validationError)
            XCTAssertEqual(store.quotaSettings.monthlySpendCapUSD, 100.0)
            XCTAssertEqual(input, testCase.expectedFormatted)
        }

        var invalidInput = "abc"
        let eurContext = CurrencyDisplayContext(currency: .eur, exchangeRates: fxRates)
        SpendBudgetSettingsSection.applyCap(
            input: &invalidInput,
            validationError: &validationError,
            currencyContext: eurContext
        ) { store.setDailySpendCapUSD($0) }
        let errorMessage = try XCTUnwrap(validationError)
        XCTAssertTrue(errorMessage.contains("EUR"))
        XCTAssertNil(store.quotaSettings.dailySpendCapUSD)
    }

    @MainActor
    func testReviewCapsAnchorOpensGeneralSpendBudgetSettings() throws {
        let defaults = try makeIsolatedDefaults()
        let store = Store(defaults: defaults)
        store.openSettings(tab: .general, section: .spendBudget)

        XCTAssertTrue(store.isShowingSettings)
        XCTAssertEqual(store.selectedSettingsTab, .general)
        XCTAssertEqual(store.pendingSettingsSectionAnchor, .spendBudget)
    }
}
