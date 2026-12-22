import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

@MainActor
final class ProviderStatusStoreTests: XCTestCase {
    private let anchorDate = Date(timeIntervalSince1970: 1_767_268_800) // 2026-01-01T12:00:00Z
    private var suiteName = ""
    private var testDefaults: UserDefaults?

    override func setUp() {
        super.setUp()
        suiteName = "com.zmeter.tests.provider-status.\(UUID().uuidString)"
        testDefaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        if let defaults = testDefaults {
            defaults.removePersistentDomain(forName: suiteName)
        }
        testDefaults = nil
        suiteName = ""
        super.tearDown()
    }

    private func makeStore() throws -> Store {
        let defaults = try XCTUnwrap(testDefaults)
        return Store(defaults: defaults, now: { self.anchorDate })
    }

    private func makeQuota(provider: String, session: Double = 80, weekly: Double = 60) -> ProviderQuota {
        ProviderQuota(
            provider: provider,
            plan: "Pro",
            sessionRemainingPercent: session,
            sessionResetsAt: nil,
            weeklyRemainingPercent: weekly,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: session, remainingLabel: nil, resetsAt: nil)
            ]
        )
    }

    func testTrackedProviderKeysFromActiveQuotasAndSubscriptions() throws {
        let store = try makeStore()
        store.quotas = [
            makeQuota(provider: "Claude"),
            makeQuota(provider: "Z.ai")
        ]
        store.subscriptions = [
            "cursor": [
                AgentSubscription(
                    amount: 20,
                    currency: .usd,
                    cycle: .monthly,
                    startDate: "2026-01-01"
                )
            ]
        ]

        XCTAssertEqual(store.trackedProviderStatusKeys, ["claude", "cursor"])
    }

    func testProviderStatusUpdatesAreIndependentOfLocalQuotaHealth() throws {
        let store = try makeStore()
        let claudeQuota = makeQuota(provider: "Claude", session: 75, weekly: 50)
        store.applyQuotaFetchResult(
            .success(QuotaFetchResult(
                quotas: [claudeQuota],
                unavailableProviders: [],
                sourceHealth: [SourceHealth.healthy(source: .tokscale, at: anchorDate)]
            )),
            at: anchorDate
        )
        XCTAssertFalse(store.quotaHealth.isDegraded)
        XCTAssertEqual(store.quotas.count, 1)

        let url = try XCTUnwrap(URL(string: "https://status.claude.com"))
        let outage = ProviderServiceStatus(
            providerKey: "claude",
            severity: .majorOutage,
            incidentID: "inc-1",
            summary: "API requests failing",
            checkedAt: anchorDate,
            statusPageURL: url
        )
        store.applyProviderStatuses(["claude": outage])

        XCTAssertFalse(store.quotaHealth.isDegraded)
        XCTAssertFalse(store.quotaHealth.isStale)
        XCTAssertEqual(store.quotas, [claudeQuota])
        XCTAssertEqual(store.activeProviderIncidents, [outage])
        XCTAssertEqual(store.statusBarState.content.providerStatuses["claude"]?.severity, .majorOutage)

        // Simulating an offline/empty status poll preserves local quotas and never marks local quota stale.
        store.applyProviderStatuses([:])
        XCTAssertFalse(store.quotaHealth.isStale)
        XCTAssertEqual(store.quotas, [claudeQuota])
        XCTAssertTrue(store.activeProviderIncidents.isEmpty)
    }

    func testDismissalClearsOnEscalationOrNewIncidentID() throws {
        let store = try makeStore()
        store.quotas = [makeQuota(provider: "Claude")]
        let url = try XCTUnwrap(URL(string: "https://status.claude.com"))

        let degraded = ProviderServiceStatus(
            providerKey: "claude",
            severity: .degraded,
            incidentID: "inc-1",
            summary: "Elevated latency",
            checkedAt: anchorDate,
            statusPageURL: url
        )
        store.applyProviderStatuses(["claude": degraded])
        XCTAssertEqual(store.visibleProviderIncidents.count, 1)

        store.dismissProviderIncident(for: "claude")
        XCTAssertTrue(store.visibleProviderIncidents.isEmpty)

        // Same severity and incident ID remains dismissed.
        store.applyProviderStatuses(["claude": degraded])
        XCTAssertTrue(store.visibleProviderIncidents.isEmpty)

        // Escalated severity clears dismissal automatically.
        let escalated = ProviderServiceStatus(
            providerKey: "claude",
            severity: .majorOutage,
            incidentID: "inc-1",
            summary: "Major API outage",
            checkedAt: anchorDate,
            statusPageURL: url
        )
        store.applyProviderStatuses(["claude": escalated])
        XCTAssertEqual(store.visibleProviderIncidents, [escalated])

        store.dismissProviderIncident(for: "claude")
        XCTAssertTrue(store.visibleProviderIncidents.isEmpty)

        // New incident ID at same severity also clears dismissal.
        let newIncident = ProviderServiceStatus(
            providerKey: "claude",
            severity: .majorOutage,
            incidentID: "inc-2",
            summary: "New incident",
            checkedAt: anchorDate,
            statusPageURL: url
        )
        store.applyProviderStatuses(["claude": newIncident])
        XCTAssertEqual(store.visibleProviderIncidents, [newIncident])
    }

    func testDisablingProviderStatusChecksClearsOutagesAndBadges() throws {
        let store = try makeStore()
        store.quotas = [makeQuota(provider: "Claude")]
        let url = try XCTUnwrap(URL(string: "https://status.claude.com"))
        let outage = ProviderServiceStatus(
            providerKey: "claude",
            severity: .partialOutage,
            incidentID: "inc-1",
            summary: "Partial outage",
            checkedAt: anchorDate,
            statusPageURL: url
        )
        store.applyProviderStatuses(["claude": outage])
        XCTAssertEqual(store.activeProviderIncidents.count, 1)
        XCTAssertEqual(store.statusBarState.content.providerStatuses.count, 1)

        store.setProviderStatusChecksEnabled(false)
        XCTAssertFalse(store.quotaSettings.providerStatusChecksEnabled)
        XCTAssertTrue(store.providerStatuses.isEmpty)
        XCTAssertTrue(store.activeProviderIncidents.isEmpty)
        XCTAssertTrue(store.statusBarState.content.providerStatuses.isEmpty)
    }

    func testAccessibilityTextIncludesActiveIncidentsAndOmitsOperational() throws {
        let claudeQuota = makeQuota(provider: "Claude", session: 80, weekly: 70)
        let url = try XCTUnwrap(URL(string: "https://status.claude.com"))
        let operational = ProviderServiceStatus(
            providerKey: "claude",
            severity: .operational,
            incidentID: nil,
            summary: "All Systems Operational",
            checkedAt: anchorDate,
            statusPageURL: url
        )
        let outage = ProviderServiceStatus(
            providerKey: "claude",
            severity: .partialOutage,
            incidentID: "inc-9",
            summary: "API degraded",
            checkedAt: anchorDate,
            statusPageURL: url
        )

        let operationalA11y = StatusBarView.accessibilityText(
            tokens: "12.3K",
            quotas: [claudeQuota],
            providerStatuses: ["claude": operational],
            now: anchorDate,
            chinese: false
        )
        XCTAssertFalse(operationalA11y.contains("All Systems Operational"))

        let outageA11yEN = StatusBarView.accessibilityText(
            tokens: "12.3K",
            quotas: [claudeQuota],
            providerStatuses: ["claude": outage],
            now: anchorDate,
            chinese: false
        )
        XCTAssertTrue(outageA11yEN.contains("Claude Partial outage: API degraded"))

        let outageA11yZH = StatusBarView.accessibilityText(
            tokens: "12.3K",
            quotas: [claudeQuota],
            providerStatuses: ["claude": outage],
            now: anchorDate,
            chinese: true
        )
        XCTAssertTrue(outageA11yZH.contains("Claude 部分中断：API degraded"))
    }

    func testTooltipIncludesActiveIncidentsAndOmitsOperational() throws {
        let claudeQuota = makeQuota(provider: "Claude", session: 80, weekly: 70)
        let url = try XCTUnwrap(URL(string: "https://status.claude.com"))
        let operational = ProviderServiceStatus(
            providerKey: "claude",
            severity: .operational,
            incidentID: nil,
            summary: "All Systems Operational",
            checkedAt: anchorDate,
            statusPageURL: url
        )
        let outage = ProviderServiceStatus(
            providerKey: "claude",
            severity: .partialOutage,
            incidentID: "inc-9",
            summary: "API degraded",
            checkedAt: anchorDate,
            statusPageURL: url
        )

        let operationalTooltip = AppDelegate.statusTooltip(
            snapshot: nil,
            installedInventory: nil,
            statusBarQuotas: [claudeQuota],
            activeQuotas: [claudeQuota],
            statusBarStyle: .rings,
            providerStatuses: ["claude": operational],
            chinese: false,
            now: anchorDate
        )
        XCTAssertFalse(operationalTooltip.contains("All Systems Operational"))

        let outageTooltip = AppDelegate.statusTooltip(
            snapshot: nil,
            installedInventory: nil,
            statusBarQuotas: [claudeQuota],
            activeQuotas: [claudeQuota],
            statusBarStyle: .rings,
            providerStatuses: ["claude": outage],
            chinese: false,
            now: anchorDate
        )
        XCTAssertTrue(outageTooltip.contains("Claude · Partial outage — API degraded"))
    }
}
