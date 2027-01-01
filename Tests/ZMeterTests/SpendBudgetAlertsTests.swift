import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private actor MockSpendBudgetNotificationCenter: SpendBudgetNotificationCentering {
    var status: SpendBudgetNotificationAuthorizationStatus
    var grantAuthorizationOnRequest: Bool
    private(set) var authorizationRequestCount = 0
    private(set) var deliveredPayloads: [SpendBudgetNotificationPayload] = []

    init(
        status: SpendBudgetNotificationAuthorizationStatus = .authorized,
        grantAuthorizationOnRequest: Bool = true
    ) {
        self.status = status
        self.grantAuthorizationOnRequest = grantAuthorizationOnRequest
    }

    func authorizationStatus() async -> SpendBudgetNotificationAuthorizationStatus {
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
        let tokens = GraphJSON.TokenBreakdown(input: 800, output: 200, cacheRead: 0, cacheWrite: 0, reasoning: 0)
        let todayKey = String(format: "%04d-%02d-%02d", year, month, day)
        let earlierDay = max(1, day - 5)
        let earlierKey = String(format: "%04d-%02d-%02d", year, month, earlierDay)

        var contributions: [GraphJSON.Contribution] = [
            GraphJSON.Contribution(
                date: todayKey,
                totals: GraphJSON.Totals(tokens: 1000, messages: 1),
                clients: [
                    GraphJSON.ClientRow(
                        client: "claude",
                        modelId: "claude-sonnet-4",
                        tokens: tokens,
                        cost: todayClaudeCostUSD
                    )
                ]
            )
        ]

        var earlierClients: [GraphJSON.ClientRow] = []
        if earlierMonthClaudeCostUSD > 0 {
            earlierClients.append(
                GraphJSON.ClientRow(
                    client: "claude",
                    modelId: "claude-sonnet-4",
                    tokens: tokens,
                    cost: earlierMonthClaudeCostUSD
                )
            )
        }
        if earlierMonthCodexCostUSD > 0 {
            earlierClients.append(
                GraphJSON.ClientRow(
                    client: "codex",
                    modelId: "gpt-5",
                    tokens: tokens,
                    cost: earlierMonthCodexCostUSD
                )
            )
        }
        if !earlierClients.isEmpty, earlierKey != todayKey {
            contributions.append(
                GraphJSON.Contribution(
                    date: earlierKey,
                    totals: GraphJSON.Totals(tokens: 1000, messages: 1),
                    clients: earlierClients
                )
            )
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
        let store = Store(defaults: defaults, spendBudgetAlertCoordinator: coordinator)

        // Never prompts on initial launch
        let initialRequests = await mock.snapshotRequestCount()
        XCTAssertEqual(initialRequests, 0)

        // Requesting authorization when user configures a cap / enables alerts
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

        // First evaluation delivers one notification in preferred currency
        let first = await coordinator.evaluateAndNotifyNow(
            snapshot: warningSnapshot,
            settings: settings,
            currencyContext: eurContext,
            notificationsEnabled: true,
            chinese: false
        )
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first[0].title, "Monthly budget near cap")
        XCTAssertTrue(first[0].body.contains("€73.60"))
        XCTAssertTrue(first[0].body.contains("€92"))

        // Repeated background refreshes do not duplicate
        let duplicate = await coordinator.evaluateAndNotifyNow(
            snapshot: warningSnapshot,
            settings: settings,
            currencyContext: eurContext,
            notificationsEnabled: true,
            chinese: false
        )
        XCTAssertTrue(duplicate.isEmpty)

        // Recreating coordinator with same UserDefaults preserves deduplication across relaunches
        let relaunchedCoordinator = SpendBudgetAlertCoordinator(center: mock, defaults: defaults)
        let afterRelaunch = await relaunchedCoordinator.evaluateAndNotifyNow(
            snapshot: warningSnapshot,
            settings: settings,
            currencyContext: eurContext,
            notificationsEnabled: true,
            chinese: false
        )
        XCTAssertTrue(afterRelaunch.isEmpty)

        // Escalating from warning to overage triggers a new notification
        let overageSnapshot = try makeSnapshot(month: 10, day: 15, todayClaudeCostUSD: 112.40)
        let escalated = await relaunchedCoordinator.evaluateAndNotifyNow(
            snapshot: overageSnapshot,
            settings: settings,
            currencyContext: eurContext,
            notificationsEnabled: true,
            chinese: false
        )
        XCTAssertEqual(escalated.count, 1)
        XCTAssertEqual(escalated[0].title, "Monthly budget exceeded")

        let allDelivered = await mock.snapshotDelivered()
        XCTAssertEqual(allDelivered.count, 2)
        _ = store
    }

    @MainActor
    func testPreferredCurrencyCapInputConvertsToUSDForEURJPYAndCNY() throws {
        let defaults = try makeIsolatedDefaults()
        let store = Store(defaults: defaults)
        let fxRates = ExchangeRateTable(
            rates: [.eur: 0.92, .jpy: 155.0, .cny: 7.25],
            updatedAt: Date(timeIntervalSince1970: 1_750_000_000),
            source: .live
        )

        // EUR: €92 -> $100 USD
        let eurContext = CurrencyDisplayContext(currency: .eur, exchangeRates: fxRates)
        var eurInput = "€92"
        var validationError: String?
        SpendBudgetSettingsSection.applyCap(
            input: &eurInput,
            validationError: &validationError,
            currencyContext: eurContext
        ) {
            store.setMonthlySpendCapUSD($0)
        }
        XCTAssertNil(validationError)
        XCTAssertEqual(store.quotaSettings.monthlySpendCapUSD, 100.0)
        XCTAssertEqual(eurInput, "92")

        // JPY: ¥15500 -> $100 USD
        let jpyContext = CurrencyDisplayContext(currency: .jpy, exchangeRates: fxRates)
        var jpyInput = "¥15,500"
        SpendBudgetSettingsSection.applyCap(
            input: &jpyInput,
            validationError: &validationError,
            currencyContext: jpyContext
        ) {
            store.setMonthlySpendCapUSD($0)
        }
        XCTAssertNil(validationError)
        XCTAssertEqual(store.quotaSettings.monthlySpendCapUSD, 100.0)
        XCTAssertEqual(jpyInput, "15500")

        // CNY: ¥725 -> $100 USD
        let cnyContext = CurrencyDisplayContext(currency: .cny, exchangeRates: fxRates)
        var cnyInput = "CNY 725"
        SpendBudgetSettingsSection.applyCap(
            input: &cnyInput,
            validationError: &validationError,
            currencyContext: cnyContext
        ) {
            store.setDailySpendCapUSD($0)
        }
        XCTAssertNil(validationError)
        XCTAssertEqual(store.quotaSettings.dailySpendCapUSD, 100.0)
        XCTAssertEqual(cnyInput, "725")

        // Invalid input reports currency-specific validation error
        var invalidInput = "abc"
        SpendBudgetSettingsSection.applyCap(
            input: &invalidInput,
            validationError: &validationError,
            currencyContext: eurContext
        ) {
            store.setDailySpendCapUSD($0)
        }
        let errorMessage = try XCTUnwrap(validationError)
        XCTAssertTrue(errorMessage.contains("EUR"))
        XCTAssertEqual(store.quotaSettings.dailySpendCapUSD, 100.0)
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
