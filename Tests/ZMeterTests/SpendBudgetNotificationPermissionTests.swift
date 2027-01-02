import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private actor MockPermissionNotificationCenter: SpendBudgetNotificationCentering {
    private var status: SpendBudgetNotificationAuthStatus
    private var grantAuthorizationOnRequest: Bool
    private var authorizationRequestCount = 0
    private var deliveredPayloads: [SpendBudgetNotificationPayload] = []

    init(
        status: SpendBudgetNotificationAuthStatus = .authorized,
        grantAuthorizationOnRequest: Bool = true
    ) {
        self.status = status
        self.grantAuthorizationOnRequest = grantAuthorizationOnRequest
    }

    func setStatus(_ newStatus: SpendBudgetNotificationAuthStatus) {
        status = newStatus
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

final class SpendBudgetNotificationPermissionTests: XCTestCase {
    private func makeIsolatedDefaults() throws -> UserDefaults {
        let suiteName = "com.zmeter.tests.spendbudgetpermission.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return defaults
    }

    private func makeOverBudgetSnapshot(costUSD: Double = 112) throws -> UsageSnapshot {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 10, day: 15, hour: 12)))
        let tokens = GraphJSON.TokenBreakdown(input: 800, output: 200, cacheRead: 0, cacheWrite: 0, reasoning: 0)
        let client = GraphJSON.ClientRow(client: "claude", modelId: "claude-sonnet-4", tokens: tokens, cost: costUSD)
        let contribution = GraphJSON.Contribution(
            date: "2026-10-15",
            totals: GraphJSON.Totals(tokens: 1000, messages: 1),
            clients: [client]
        )
        let graph = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 1000, totalCost: costUSD),
            contributions: [contribution]
        )
        return SnapshotBuilder.build(from: graph, now: now, calendar: cal)
    }

    @MainActor
    private func waitUntil(
        timeout: TimeInterval = 2.0,
        condition: @escaping () async -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() {
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Condition was not satisfied within \(timeout)s")
    }

    @MainActor
    func testEnableAndRequestAuthorizationRecordDeniedStatusWhilePreservingPreference() async throws {
        let defaults = try makeIsolatedDefaults()
        let deniedMock = MockPermissionNotificationCenter(status: .denied, grantAuthorizationOnRequest: false)
        let coordinator = SpendBudgetAlertCoordinator(center: deniedMock, defaults: defaults)
        let store = Store(defaults: defaults, spendBudgetAlertCoordinator: coordinator)

        store.requestSpendBudgetNotificationAuthorizationIfNeeded()
        try await waitUntil { store.quotaStore.spendBudgetNotificationAuthStatus == .denied }
        XCTAssertEqual(store.spendBudgetNotificationAuthStatus, .denied)
        XCTAssertTrue(store.spendBudgetNotificationsEnabled)

        store.setSpendBudgetNotificationsEnabled(false)
        XCTAssertFalse(store.spendBudgetNotificationsEnabled)
        store.spendBudgetNotificationAuthStatus = .notDetermined

        store.setSpendBudgetNotificationsEnabled(true)
        try await waitUntil { store.quotaStore.spendBudgetNotificationAuthStatus == .denied }
        XCTAssertTrue(store.spendBudgetNotificationsEnabled)
        XCTAssertTrue(SpendBudgetAlertCoordinator.loadNotificationsEnabled(from: defaults))
    }

    @MainActor
    func testDecliningNotDeterminedAuthorizationPromptRecordsDeniedStatus() async throws {
        let defaults = try makeIsolatedDefaults()
        let promptMock = MockPermissionNotificationCenter(status: .notDetermined, grantAuthorizationOnRequest: false)
        let coordinator = SpendBudgetAlertCoordinator(center: promptMock, defaults: defaults)
        let store = Store(defaults: defaults, spendBudgetAlertCoordinator: coordinator)

        store.setSpendBudgetNotificationsEnabled(true)
        try await waitUntil { store.quotaStore.spendBudgetNotificationAuthStatus == .denied }

        let requestCount = await promptMock.snapshotRequestCount()
        XCTAssertEqual(requestCount, 1)
        XCTAssertTrue(store.spendBudgetNotificationsEnabled)
    }

    @MainActor
    func testRefreshTransitionsDeniedToAuthorizedAndEvaluatesPendingAlerts() async throws {
        let defaults = try makeIsolatedDefaults()
        let mock = MockPermissionNotificationCenter(status: .denied, grantAuthorizationOnRequest: false)
        let coordinator = SpendBudgetAlertCoordinator(center: mock, defaults: defaults)
        let store = Store(defaults: defaults, spendBudgetAlertCoordinator: coordinator)

        store.setMonthlySpendCapUSD(100)
        store.snapshot = try makeOverBudgetSnapshot(costUSD: 112)
        store.refreshSpendBudgetNotificationAuthorizationStatus()
        try await waitUntil { store.quotaStore.spendBudgetNotificationAuthStatus == .denied }

        let deliveredWhileDenied = await mock.snapshotDelivered()
        XCTAssertTrue(deliveredWhileDenied.isEmpty)

        await mock.setStatus(.authorized)
        store.refreshSpendBudgetNotificationAuthorizationStatus()
        try await waitUntil {
            guard store.quotaStore.spendBudgetNotificationAuthStatus == .authorized else { return false }
            return await mock.snapshotDelivered().count == 1
        }

        let deliveredAfterGrant = await mock.snapshotDelivered()
        XCTAssertEqual(deliveredAfterGrant.count, 1)
        XCTAssertTrue(deliveredAfterGrant[0].identifier.hasPrefix("zmeter.budget."))
    }

    @MainActor
    func testRefreshDoesNotDeliverAlertsWhenNotificationsAreDisabled() async throws {
        let defaults = try makeIsolatedDefaults()
        let mock = MockPermissionNotificationCenter(status: .denied, grantAuthorizationOnRequest: false)
        let coordinator = SpendBudgetAlertCoordinator(center: mock, defaults: defaults)
        let store = Store(defaults: defaults, spendBudgetAlertCoordinator: coordinator)

        store.setSpendBudgetNotificationsEnabled(false)
        store.setMonthlySpendCapUSD(100)
        store.snapshot = try makeOverBudgetSnapshot(costUSD: 112)

        store.refreshSpendBudgetNotificationAuthorizationStatus()
        try await waitUntil { store.quotaStore.spendBudgetNotificationAuthStatus == .denied }

        await mock.setStatus(.authorized)
        store.refreshSpendBudgetNotificationAuthorizationStatus()
        try await waitUntil { store.quotaStore.spendBudgetNotificationAuthStatus == .authorized }

        try await Task.sleep(nanoseconds: 50_000_000)
        let delivered = await mock.snapshotDelivered()
        XCTAssertTrue(delivered.isEmpty)
    }

    @MainActor
    func testOpenNotificationSettingsUsesSystemPreferencesURL() throws {
        let defaults = try makeIsolatedDefaults()
        let store = Store(defaults: defaults)
        var openedURLs: [URL] = []

        store.spendBudgetNotificationSettingsOpener = { url in
            openedURLs.append(url)
            return true
        }

        let expectedURL = try XCTUnwrap(
            URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")
        )
        XCTAssertTrue(store.openNotificationSettings())
        XCTAssertEqual(openedURLs, [expectedURL])
    }

    func testNotificationPermissionWarningVisibilityMatrix() {
        XCTAssertTrue(
            SpendBudgetSettingsSection.shouldShowNotificationPermissionWarning(
                notificationsEnabled: true,
                authStatus: .denied
            )
        )
        XCTAssertFalse(
            SpendBudgetSettingsSection.shouldShowNotificationPermissionWarning(
                notificationsEnabled: true,
                authStatus: .authorized
            )
        )
        XCTAssertFalse(
            SpendBudgetSettingsSection.shouldShowNotificationPermissionWarning(
                notificationsEnabled: true,
                authStatus: .notDetermined
            )
        )
        XCTAssertFalse(
            SpendBudgetSettingsSection.shouldShowNotificationPermissionWarning(
                notificationsEnabled: false,
                authStatus: .denied
            )
        )
        XCTAssertFalse(
            SpendBudgetSettingsSection.shouldShowNotificationPermissionWarning(
                notificationsEnabled: false,
                authStatus: .authorized
            )
        )
        XCTAssertFalse(
            SpendBudgetSettingsSection.shouldShowNotificationPermissionWarning(
                notificationsEnabled: false,
                authStatus: .notDetermined
            )
        )
    }
}
