import Foundation
import IOKit.pwr_mgt
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private final class MockPowerAssertionManager: PowerAssertionManaging {
    struct CreatedRecord: Equatable {
        let id: IOPMAssertionID
        let kind: KeepAwakeAssertionKind
        let reason: String
    }

    private var nextID: IOPMAssertionID = 100
    var shouldFailCreate = false
    private(set) var created: [CreatedRecord] = []
    private(set) var released: [IOPMAssertionID] = []
    private(set) var activeIDs: [IOPMAssertionID] = []

    func createAssertion(kind: KeepAwakeAssertionKind, reason: String) -> IOPMAssertionID? {
        if shouldFailCreate {
            return nil
        }
        let id = nextID
        nextID += 1
        created.append(CreatedRecord(id: id, kind: kind, reason: reason))
        activeIDs.append(id)
        return id
    }

    func releaseAssertion(_ assertionID: IOPMAssertionID) {
        released.append(assertionID)
        activeIDs.removeAll { $0 == assertionID }
    }
}

private final class ManualCooldownScheduler {
    private var nextToken = 1
    private(set) var scheduledDelays: [TimeInterval] = []
    private(set) var cancelledTokens: [Int] = []
    private var pending: [(token: Int, handler: @MainActor () -> Void)] = []

    var pendingCount: Int { pending.count }

    func schedule(delay: TimeInterval, handler: @escaping @MainActor () -> Void) -> () -> Void {
        let token = nextToken
        nextToken += 1
        scheduledDelays.append(delay)
        pending.append((token: token, handler: handler))
        return { [weak self] in
            self?.cancelledTokens.append(token)
            self?.pending.removeAll { $0.token == token }
        }
    }

    @MainActor
    func fireNext() {
        guard !pending.isEmpty else { return }
        let entry = pending.removeFirst()
        entry.handler()
    }
}

final class KeepAwakeTests: XCTestCase {
    private func makeIsolatedDefaults() throws -> UserDefaults {
        let suiteName = "com.zmeter.tests.keepawake.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return defaults
    }

    func testQuotaDisplaySettingsDefaultsAndSanitization() {
        let defaults = QuotaDisplaySettings.default
        XCTAssertEqual(defaults.keepAwakeMode, .off)
        XCTAssertEqual(defaults.keepAwakeCooldownMinutes, 15)
        XCTAssertFalse(defaults.keepAwakePreventDisplaySleep)

        let invalid = QuotaDisplaySettings(
            keepAwakeMode: .automatic,
            keepAwakeCooldownMinutes: 42,
            keepAwakePreventDisplaySleep: true
        )
        XCTAssertEqual(invalid.keepAwakeMode, .automatic)
        XCTAssertEqual(invalid.keepAwakeCooldownMinutes, 15)
        XCTAssertTrue(invalid.keepAwakePreventDisplaySleep)

        XCTAssertEqual(QuotaDisplaySettings.sanitizeKeepAwakeCooldown(5), 5)
        XCTAssertEqual(QuotaDisplaySettings.sanitizeKeepAwakeCooldown(15), 15)
        XCTAssertEqual(QuotaDisplaySettings.sanitizeKeepAwakeCooldown(30), 30)
        XCTAssertEqual(QuotaDisplaySettings.sanitizeKeepAwakeCooldown(0), 15)
    }

    func testPortablePreferencesRoundTripsKeepAwakeAndDecodesLegacyV1() throws {
        let legacyJSON = """
        {
          "schemaVersion": 1,
          "quotaSettings": {
            "statusBarStyle": "rings",
            "ringStyle": "rainbowSegments",
            "readoutMode": "tokens",
            "quotaOrientation": "remaining",
            "providerStyles": {},
            "statusBarProviderKeys": [],
            "todayCardProviderKeys": [],
            "hiddenProviderKeys": [],
            "hasCustomized": false,
            "alertsEnabled": false,
            "lowThresholdPercent": 15,
            "notifyOnReset": true,
            "refreshInterval": "auto"
          },
          "subscriptions": {}
        }
        """
        let legacyBundle = try PortablePreferencesStore.decode(from: Data(legacyJSON.utf8))
        XCTAssertEqual(legacyBundle.quotaSettings.keepAwakeMode, .off)
        XCTAssertEqual(legacyBundle.quotaSettings.keepAwakeCooldownMinutes, 15)
        XCTAssertFalse(legacyBundle.quotaSettings.keepAwakePreventDisplaySleep)

        let configured = QuotaDisplaySettings(
            keepAwakeMode: .automatic,
            keepAwakeCooldownMinutes: 30,
            keepAwakePreventDisplaySleep: true
        )
        let bundle = PortablePreferencesBundle(quotaSettings: configured, subscriptions: [:])
        let encoded = try PortablePreferencesStore.encode(bundle)
        let decoded = try PortablePreferencesStore.decode(from: encoded)
        XCTAssertEqual(decoded.quotaSettings.keepAwakeMode, .automatic)
        XCTAssertEqual(decoded.quotaSettings.keepAwakeCooldownMinutes, 30)
        XCTAssertTrue(decoded.quotaSettings.keepAwakePreventDisplaySleep)
    }

    private func makeInputs(
        mode: KeepAwakeMode = .automatic,
        cooldownMinutes: Int = 15,
        preventDisplaySleep: Bool = false,
        hasLiveAgents: Bool = false,
        lastActiveSeen: Date? = nil
    ) -> KeepAwakeInputs {
        KeepAwakeInputs(
            mode: mode,
            cooldownMinutes: cooldownMinutes,
            preventDisplaySleep: preventDisplaySleep,
            hasLiveAgents: hasLiveAgents,
            lastActiveSeen: lastActiveSeen
        )
    }

    @MainActor
    func testAutomaticActivationAndCooldownRenewal() {
        let manager = MockPowerAssertionManager()
        let scheduler = ManualCooldownScheduler()
        var currentTime = Date(timeIntervalSince1970: 1_760_000_000)

        let controller = KeepAwakeController(
            manager: manager,
            now: { currentTime },
            scheduleCooldownTimer: scheduler.schedule
        )

        // Standby when automatic is enabled before any agent activity.
        controller.update(makeInputs())
        XCTAssertEqual(controller.status, .inactive)
        XCTAssertTrue(manager.activeIDs.isEmpty)

        // Agent becomes active -> acquires system sleep assertion.
        controller.update(makeInputs(hasLiveAgents: true, lastActiveSeen: currentTime))
        XCTAssertEqual(controller.status, .activeAutomatic(.systemSleep))
        XCTAssertEqual(manager.activeIDs, [100])
        XCTAssertEqual(manager.created.last?.kind, .systemSleep)

        // Polling gap -> enters 15-minute cooldown without dropping assertion.
        let lastSeen = currentTime
        currentTime.addTimeInterval(60)
        controller.update(makeInputs(hasLiveAgents: false, lastActiveSeen: lastSeen))
        XCTAssertEqual(controller.status, .cooldownAutomatic(.systemSleep, remainingSeconds: 840))
        XCTAssertEqual(manager.activeIDs, [100])
        XCTAssertEqual(scheduler.pendingCount, 1)

        // Agent resumes during cooldown -> cancels cooldown timer and keeps same assertion.
        currentTime.addTimeInterval(120)
        controller.update(makeInputs(hasLiveAgents: true, lastActiveSeen: currentTime))
        XCTAssertEqual(controller.status, .activeAutomatic(.systemSleep))
        XCTAssertEqual(manager.activeIDs, [100])
        XCTAssertEqual(manager.created.count, 1)
        XCTAssertEqual(scheduler.pendingCount, 0)
    }

    @MainActor
    func testAutomaticCooldownExpiryReleasesAssertion() {
        let manager = MockPowerAssertionManager()
        let scheduler = ManualCooldownScheduler()
        var currentTime = Date(timeIntervalSince1970: 1_760_000_000)

        let controller = KeepAwakeController(
            manager: manager,
            now: { currentTime },
            scheduleCooldownTimer: scheduler.schedule
        )

        controller.update(KeepAwakeInputs(
            mode: .automatic,
            cooldownMinutes: 5,
            preventDisplaySleep: false,
            hasLiveAgents: true,
            lastActiveSeen: currentTime
        ))
        XCTAssertEqual(manager.activeIDs, [100])

        let lastSeen = currentTime
        controller.update(KeepAwakeInputs(
            mode: .automatic,
            cooldownMinutes: 5,
            preventDisplaySleep: false,
            hasLiveAgents: false,
            lastActiveSeen: lastSeen
        ))
        XCTAssertEqual(controller.status, .cooldownAutomatic(.systemSleep, remainingSeconds: 300))

        currentTime.addTimeInterval(300)
        scheduler.fireNext()

        XCTAssertEqual(controller.status, .inactive)
        XCTAssertTrue(manager.activeIDs.isEmpty)
        XCTAssertEqual(manager.released, [100])
    }

    @MainActor
    func testPreventDisplaySleepUpgradesWithoutOrphanedAssertions() {
        let manager = MockPowerAssertionManager()
        let controller = KeepAwakeController(manager: manager)

        controller.update(KeepAwakeInputs(
            mode: .manual,
            cooldownMinutes: 15,
            preventDisplaySleep: false,
            hasLiveAgents: false,
            lastActiveSeen: nil
        ))
        XCTAssertEqual(controller.status, .activeManual(.systemSleep))
        XCTAssertEqual(manager.activeIDs, [100])

        controller.update(KeepAwakeInputs(
            mode: .manual,
            cooldownMinutes: 15,
            preventDisplaySleep: true,
            hasLiveAgents: false,
            lastActiveSeen: nil
        ))
        XCTAssertEqual(controller.status, .activeManual(.displaySleep))
        XCTAssertEqual(manager.activeIDs, [101])
        XCTAssertEqual(manager.released, [100])

        controller.releaseAll()
        XCTAssertEqual(controller.status, .inactive)
        XCTAssertTrue(manager.activeIDs.isEmpty)
        XCTAssertEqual(manager.released, [100, 101])
    }

    @MainActor
    func testStoreRecomputeQuickActionAndQuitTeardown() throws {
        let defaults = try makeIsolatedDefaults()
        let manager = MockPowerAssertionManager()
        var currentTime = Date(timeIntervalSince1970: 1_760_000_000)

        let store = Store(
            defaults: defaults,
            now: { currentTime },
            powerAssertionManager: manager
        )
        XCTAssertEqual(store.keepAwakeStatus, .inactive)
        XCTAssertTrue(manager.activeIDs.isEmpty)

        // Enable Automatic mode and simulate live agent activity via currentHourByClient.
        store.setKeepAwakeMode(.automatic)
        XCTAssertEqual(store.keepAwakeStatus, .inactive)

        let entryJSON = """
        {
          "hour": "2026-10-10T12:00:00Z",
          "clients": ["claude"],
          "models": ["claude-sonnet-4"],
          "input": 300,
          "output": 200,
          "cacheRead": 0,
          "cacheWrite": 0,
          "messageCount": 2
        }
        """
        let entry = try JSONDecoder().decode(HourlyJSON.Entry.self, from: Data(entryJSON.utf8))
        store.currentHourByClient = ["claude": entry]
        store.recomputeWorking()
        XCTAssertEqual(store.keepAwakeStatus, .activeAutomatic(.systemSleep))
        XCTAssertEqual(manager.activeIDs.count, 1)

        // Quick action cancels active automatic Keep Awake immediately.
        store.toggleKeepAwakeQuickAction()
        XCTAssertEqual(store.quotaSettings.keepAwakeMode, .off)
        XCTAssertEqual(store.keepAwakeStatus, .inactive)
        XCTAssertTrue(manager.activeIDs.isEmpty)

        // Quick action from Off enables Manual Keep Awake.
        store.toggleKeepAwakeQuickAction()
        XCTAssertEqual(store.quotaSettings.keepAwakeMode, .manual)
        XCTAssertEqual(store.keepAwakeStatus, .activeManual(.systemSleep))
        XCTAssertEqual(manager.activeIDs.count, 1)

        // Synchronous quit teardown releases all held assertions.
        currentTime.addTimeInterval(10)
        store.releaseKeepAwake()
        XCTAssertEqual(store.keepAwakeStatus, .inactive)
        XCTAssertTrue(manager.activeIDs.isEmpty)
    }
}

@MainActor
extension KeepAwakeTests {
    func testStoreDeinitReleasesHeldAssertion() throws {
        let defaults = try makeIsolatedDefaults()
        let manager = MockPowerAssertionManager()
        var store: Store? = Store(defaults: defaults, powerAssertionManager: manager)
        store?.setKeepAwakeMode(.manual)
        XCTAssertEqual(manager.activeIDs.count, 1)

        store = nil
        XCTAssertTrue(manager.activeIDs.isEmpty)
        XCTAssertEqual(manager.released.count, 1)
    }

    func testPresentationLabelsAndContextMenuTitle() {
        XCTAssertEqual(
            AppDelegate.keepAwakeMenuTitle(status: .inactive, chinese: false),
            "Enable Keep Awake"
        )
        XCTAssertEqual(
            AppDelegate.keepAwakeMenuTitle(status: .activeManual(.systemSleep), chinese: false),
            "Disable Keep Awake"
        )
        XCTAssertEqual(
            KeepAwakePresentation.statusBadgeTitle(
                mode: .automatic,
                status: .activeAutomatic(.systemSleep),
                chinese: false
            ),
            "Active · Auto"
        )
        let tooltip = KeepAwakePresentation.dockTooltip(
            mode: .manual,
            status: .activeManual(.displaySleep),
            chinese: false
        )
        XCTAssertTrue(tooltip.contains("Keep Awake: Active (Manual)"))
        XCTAssertTrue(tooltip.contains("Preventing display sleep"))
        XCTAssertTrue(tooltip.contains("Click to disable Keep Awake"))
    }
}
