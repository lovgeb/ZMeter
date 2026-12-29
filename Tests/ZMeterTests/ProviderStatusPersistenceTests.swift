import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

@MainActor
final class ProviderStatusPersistenceTests: XCTestCase {
    private let anchorDate = Date(timeIntervalSince1970: 1_767_268_800) // 2026-01-01T12:00:00Z
    private var suiteName = ""
    private var testDefaults: UserDefaults?

    override func setUp() {
        super.setUp()
        suiteName = "com.zmeter.tests.provider-status-persistence.\(UUID().uuidString)"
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

    private func makeQuota(provider: String) -> ProviderQuota {
        ProviderQuota(
            provider: provider,
            plan: "Pro",
            sessionRemainingPercent: 80,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 60,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 80, remainingLabel: nil, resetsAt: nil)
            ]
        )
    }

    private func makeStatus(
        providerKey: String,
        severity: ProviderServiceSeverity,
        incidentID: String? = "inc-1",
        summary: String = "Incident"
    ) throws -> ProviderServiceStatus {
        let url = try XCTUnwrap(URL(string: "https://status.example.com/\(providerKey)"))
        return ProviderServiceStatus(
            providerKey: providerKey,
            severity: severity,
            incidentID: incidentID,
            summary: summary,
            checkedAt: anchorDate,
            statusPageURL: url
        )
    }

    func testDismissedProviderIncidentCodableAndPersistenceSanitization() throws {
        let defaults = try XCTUnwrap(testDefaults)
        let original = DismissedProviderIncident(severity: .partialOutage, incidentID: "inc-42")
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(DismissedProviderIncident.self, from: encoded)
        XCTAssertEqual(decoded, original)

        let noID = DismissedProviderIncident(severity: .degraded, incidentID: nil)
        let decodedNoID = try JSONDecoder().decode(
            DismissedProviderIncident.self,
            from: JSONEncoder().encode(noID)
        )
        XCTAssertEqual(decodedNoID, noID)

        DismissedProviderIncidentPersistence.save(
            [
                "Claude": original,
                "codex": DismissedProviderIncident(severity: .operational, incidentID: nil),
                "   ": noID
            ],
            to: defaults
        )
        XCTAssertEqual(DismissedProviderIncidentPersistence.load(from: defaults), ["claude": original])

        DismissedProviderIncidentPersistence.save([:], to: defaults)
        XCTAssertNil(defaults.object(forKey: DismissedProviderIncidentPersistence.defaultsKey))
        XCTAssertTrue(DismissedProviderIncidentPersistence.load(from: defaults).isEmpty)
    }

    func testPartialPollPreservesCachedOutageAndDismissalWhileUpdatingHealthyProviders() throws {
        let defaults = try XCTUnwrap(testDefaults)
        let store = try makeStore()
        store.quotas = [makeQuota(provider: "Claude"), makeQuota(provider: "Codex")]

        let claudeOutage = try makeStatus(providerKey: "claude", severity: .majorOutage, incidentID: "c-1")
        let codexOutage = try makeStatus(providerKey: "codex", severity: .degraded, incidentID: "x-1")
        store.applyProviderStatuses(["claude": claudeOutage, "codex": codexOutage])
        store.dismissProviderIncident(for: "claude")
        XCTAssertEqual(store.visibleProviderIncidents, [codexOutage])

        // Claude omitted from partial poll; Codex recovers to operational.
        let codexOK = try makeStatus(providerKey: "codex", severity: .operational, incidentID: nil, summary: "OK")
        XCTAssertTrue(store.applyProviderStatuses(["codex": codexOK]))
        XCTAssertEqual(store.activeProviderIncidents, [claudeOutage])
        XCTAssertTrue(store.visibleProviderIncidents.isEmpty)
        XCTAssertEqual(
            DismissedProviderIncidentPersistence.load(from: defaults)["claude"],
            DismissedProviderIncident(severity: .majorOutage, incidentID: "c-1")
        )

        // Subsequent operational poll for Claude clears active incident and persisted dismissal.
        let claudeOK = try makeStatus(providerKey: "claude", severity: .operational, incidentID: nil, summary: "OK")
        XCTAssertTrue(store.applyProviderStatuses(["claude": claudeOK]))
        XCTAssertTrue(store.activeProviderIncidents.isEmpty)
        XCTAssertTrue(store.dismissedProviderIncidents.isEmpty)
        XCTAssertNil(defaults.object(forKey: DismissedProviderIncidentPersistence.defaultsKey))
    }

    func testDismissalPersistsAcrossRestartsAndClearsOnEscalationOrNewIncidentID() throws {
        let defaults = try XCTUnwrap(testDefaults)
        let degraded = try makeStatus(providerKey: "claude", severity: .degraded, incidentID: "inc-1")

        let firstStore = try makeStore()
        firstStore.quotas = [makeQuota(provider: "Claude")]
        firstStore.applyProviderStatuses(["claude": degraded])
        firstStore.dismissProviderIncident(for: "claude")
        XCTAssertTrue(firstStore.visibleProviderIncidents.isEmpty)

        // Restart with same UserDefaults suite: empty poll before data keeps dismissal intact.
        let restartedStore = try makeStore()
        restartedStore.quotas = [makeQuota(provider: "Claude")]
        XCTAssertFalse(restartedStore.applyProviderStatuses([:]))
        restartedStore.applyProviderStatuses(["claude": degraded])
        XCTAssertTrue(restartedStore.visibleProviderIncidents.isEmpty)

        // Severity escalation clears persisted dismissal and shows incident again.
        let escalated = try makeStatus(providerKey: "claude", severity: .majorOutage, incidentID: "inc-1")
        restartedStore.applyProviderStatuses(["claude": escalated])
        XCTAssertEqual(restartedStore.visibleProviderIncidents, [escalated])
        XCTAssertNil(defaults.object(forKey: DismissedProviderIncidentPersistence.defaultsKey))

        // Dismiss escalated incident, restart again, and verify new incident ID resurfaces.
        restartedStore.dismissProviderIncident(for: "claude")
        let thirdStore = try makeStore()
        thirdStore.quotas = [makeQuota(provider: "Claude")]
        let newIncident = try makeStatus(providerKey: "claude", severity: .majorOutage, incidentID: "inc-2")
        thirdStore.applyProviderStatuses(["claude": newIncident])
        XCTAssertEqual(thirdStore.visibleProviderIncidents, [newIncident])
        XCTAssertNil(defaults.object(forKey: DismissedProviderIncidentPersistence.defaultsKey))
    }

    func testRemovingTrackedProviderPrunesCachedStatusAndPersistedDismissal() throws {
        let defaults = try XCTUnwrap(testDefaults)
        let store = try makeStore()
        store.quotas = [makeQuota(provider: "Claude")]
        let outage = try makeStatus(providerKey: "claude", severity: .partialOutage, incidentID: "inc-1")
        store.applyProviderStatuses(["claude": outage])
        store.dismissProviderIncident(for: "claude")
        XCTAssertFalse(DismissedProviderIncidentPersistence.load(from: defaults).isEmpty)

        store.quotas = []
        XCTAssertTrue(store.applyProviderStatuses([:]))
        XCTAssertTrue(store.providerStatuses.isEmpty)
        XCTAssertTrue(store.dismissedProviderIncidents.isEmpty)
        XCTAssertNil(defaults.object(forKey: DismissedProviderIncidentPersistence.defaultsKey))
    }
}
