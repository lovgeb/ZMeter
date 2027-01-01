import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

@MainActor
final class ProviderStatusStoreTests: XCTestCase {
    let anchorDate = Date(timeIntervalSince1970: 1_767_268_800) // 2026-01-01T12:00:00Z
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

    func makeStore(
        providerStatusService: ProviderStatusService = ProviderStatusService(),
        now: (@Sendable () -> Date)? = nil
    ) throws -> Store {
        let fixedNow = anchorDate
        return try Store(
            providerStatusService: providerStatusService, defaults: XCTUnwrap(testDefaults), now: now ?? { fixedNow }
        )
    }

    func makeQuota(provider: String, session: Double = 80, weekly: Double = 60) -> ProviderQuota {
        ProviderQuota(
            provider: provider, plan: "Pro", sessionRemainingPercent: session,
            sessionResetsAt: nil, weeklyRemainingPercent: weekly, weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(label: "5h", remainingPercent: session, remainingLabel: nil, resetsAt: nil)]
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

        // Simulating an offline/empty status poll preserves local quotas and cached outage without marking quota stale.
        store.applyProviderStatuses([:])
        XCTAssertFalse(store.quotaHealth.isStale)
        XCTAssertEqual(store.quotas, [claudeQuota])
        XCTAssertEqual(store.activeProviderIncidents, [outage])

        let operational = try makeStatus(providerKey: "claude", severity: .operational, summary: "Operational")
        store.applyProviderStatuses(["claude": operational])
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
        let outage = try makeStatus(providerKey: "claude", severity: .partialOutage, summary: "Partial outage")
        store.applyProviderStatuses(["claude": outage])
        store.dismissProviderIncident(for: "claude")
        XCTAssertEqual(store.activeProviderIncidents.count, 1)
        XCTAssertEqual(store.statusBarState.content.providerStatuses.count, 1)
        XCTAssertFalse(store.dismissedProviderIncidents.isEmpty)

        store.setProviderStatusChecksEnabled(false)
        XCTAssertFalse(store.quotaSettings.providerStatusChecksEnabled)
        XCTAssertTrue(store.providerStatuses.isEmpty)
        XCTAssertTrue(store.activeProviderIncidents.isEmpty)
        XCTAssertTrue(store.dismissedProviderIncidents.isEmpty)
        XCTAssertTrue(store.statusBarState.content.providerStatuses.isEmpty)
        XCTAssertNil(testDefaults?.object(forKey: DismissedProviderIncidentPersistence.defaultsKey))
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

@MainActor
extension ProviderStatusStoreTests {
    private func makeStatus(
        providerKey: String, severity: ProviderServiceSeverity, summary: String
    ) throws -> ProviderServiceStatus {
        let url = try XCTUnwrap(URL(string: "https://status.example.com/\(providerKey)"))
        return ProviderServiceStatus(
            providerKey: providerKey,
            severity: severity,
            incidentID: severity.isIncident ? "inc-\(providerKey)" : nil,
            summary: summary,
            checkedAt: anchorDate,
            statusPageURL: url
        )
    }

    private func makeTooltip(
        quotas: [ProviderQuota], statuses: [String: ProviderServiceStatus], chinese: Bool
    ) -> String {
        AppDelegate.statusTooltip(
            snapshot: nil,
            installedInventory: nil,
            statusBarQuotas: quotas,
            activeQuotas: quotas,
            statusBarStyle: .rings,
            providerStatuses: statuses,
            chinese: chinese,
            now: anchorDate
        )
    }

    private func makeAccessibilityText(
        quotas: [ProviderQuota], statuses: [String: ProviderServiceStatus], chinese: Bool
    ) -> String {
        StatusBarView.accessibilityText(
            tokens: "10K",
            quotas: quotas,
            providerStatuses: statuses,
            now: anchorDate,
            chinese: chinese
        )
    }

    func testMultiIncidentSortingAndAllowedProviderFiltering() throws {
        let statuses: [String: ProviderServiceStatus] = try [
            "cursor": makeStatus(providerKey: "cursor", severity: .majorOutage, summary: "Down"),
            "claude": makeStatus(providerKey: "claude", severity: .majorOutage, summary: "Outage"),
            "codex": makeStatus(providerKey: "codex", severity: .degraded, summary: "Slow"),
            "copilot": makeStatus(providerKey: "copilot", severity: .operational, summary: "OK"),
            "google-one": makeStatus(providerKey: "google-one", severity: .partialOutage, summary: "Partial")
        ]

        let allSorted = ProviderServiceStatus.sortedIncidents(from: statuses)
        XCTAssertEqual(allSorted.map(\.providerKey), ["claude", "cursor", "google-one", "codex"])

        let filtered = ProviderServiceStatus.sortedIncidents(
            from: statuses,
            allowedProviderKeys: ["cursor", "codex", "copilot"]
        )
        XCTAssertEqual(filtered.map(\.providerKey), ["cursor", "codex"])

        let store = try makeStore()
        store.quotas = [
            makeQuota(provider: "Cursor"),
            makeQuota(provider: "Claude"),
            makeQuota(provider: "Codex"),
            makeQuota(provider: "Copilot")
        ]
        store.applyProviderStatuses(statuses)
        XCTAssertEqual(store.activeProviderIncidents.map(\.providerKey), ["claude", "cursor", "codex"])
    }

    func testWhitespaceOnlyAndPaddedSummariesAcrossSurfaces() throws {
        let blankSummary = try makeStatus(providerKey: "claude", severity: .degraded, summary: "  \n\t ")
        let paddedSummary = try makeStatus(providerKey: "cursor", severity: .majorOutage, summary: "  API down \n")
        XCTAssertEqual(blankSummary.trimmedSummary, "")
        XCTAssertEqual(paddedSummary.trimmedSummary, "API down")

        let statuses = ["claude": blankSummary, "cursor": paddedSummary]
        let quotas = [makeQuota(provider: "Claude"), makeQuota(provider: "Cursor")]

        let tooltipEN = makeTooltip(quotas: quotas, statuses: statuses, chinese: false)
        XCTAssertTrue(tooltipEN.contains("◆ Cursor · Major outage — API down"))
        XCTAssertTrue(tooltipEN.contains("◆ Claude · Degraded"))
        XCTAssertFalse(tooltipEN.contains("◆ Claude · Degraded —"))

        let tooltipZH = makeTooltip(quotas: quotas, statuses: statuses, chinese: true)
        XCTAssertTrue(tooltipZH.contains("◆ Cursor · 严重中断 — API down"))
        XCTAssertTrue(tooltipZH.contains("◆ Claude · 性能下降"))
        XCTAssertFalse(tooltipZH.contains("◆ Claude · 性能下降 —"))

        let a11yEN = makeAccessibilityText(quotas: quotas, statuses: statuses, chinese: false)
        XCTAssertTrue(a11yEN.contains("Cursor Major outage: API down"))
        XCTAssertTrue(a11yEN.contains("Claude Degraded"))
        XCTAssertFalse(a11yEN.contains("Claude Degraded:"))

        let a11yZH = makeAccessibilityText(quotas: quotas, statuses: statuses, chinese: true)
        XCTAssertTrue(a11yZH.contains("Cursor 严重中断：API down"))
        XCTAssertTrue(a11yZH.contains("Claude 性能下降"))
        XCTAssertFalse(a11yZH.contains("Claude 性能下降："))
    }

    func testMultiIncidentOrderingAcrossTooltipAndAccessibility() throws {
        let statuses: [String: ProviderServiceStatus] = try [
            "cursor": makeStatus(providerKey: "cursor", severity: .majorOutage, summary: "Cursor down"),
            "claude": makeStatus(providerKey: "claude", severity: .majorOutage, summary: "Claude down"),
            "codex": makeStatus(providerKey: "codex", severity: .maintenance, summary: "Scheduled")
        ]
        let quotas = [makeQuota(provider: "Claude")]

        let tooltipEN = makeTooltip(quotas: quotas, statuses: statuses, chinese: false)
        let firstTip = try XCTUnwrap(tooltipEN.range(of: "◆ Claude · Major outage — Claude down"))
        let secondTip = try XCTUnwrap(tooltipEN.range(of: "◆ Cursor · Major outage — Cursor down"))
        let thirdTip = try XCTUnwrap(tooltipEN.range(of: "◆ Codex · Maintenance — Scheduled"))
        XCTAssertTrue(firstTip.lowerBound < secondTip.lowerBound)
        XCTAssertTrue(secondTip.lowerBound < thirdTip.lowerBound)

        let a11yZH = makeAccessibilityText(quotas: quotas, statuses: statuses, chinese: true)
        let firstA11y = try XCTUnwrap(a11yZH.range(of: "Claude 严重中断：Claude down"))
        let secondA11y = try XCTUnwrap(a11yZH.range(of: "Cursor 严重中断：Cursor down"))
        let thirdA11y = try XCTUnwrap(a11yZH.range(of: "Codex 计划维护：Scheduled"))
        XCTAssertTrue(firstA11y.lowerBound < secondA11y.lowerBound)
        XCTAssertTrue(secondA11y.lowerBound < thirdA11y.lowerBound)
    }
}
