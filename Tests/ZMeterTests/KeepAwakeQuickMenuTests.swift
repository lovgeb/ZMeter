import Foundation
import IOKit.pwr_mgt
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private final class QuickMenuMockPowerAssertionManager: PowerAssertionManaging {
    private var nextID: IOPMAssertionID = 200
    var shouldFailCreate = false
    private(set) var activeIDs: [IOPMAssertionID] = []

    func createAssertion(kind _: KeepAwakeAssertionKind, reason _: String) -> IOPMAssertionID? {
        if shouldFailCreate {
            return nil
        }
        let id = nextID
        nextID += 1
        activeIDs.append(id)
        return id
    }

    func releaseAssertion(_ assertionID: IOPMAssertionID) {
        activeIDs.removeAll { $0 == assertionID }
    }
}

private final class QuickMenuCooldownScheduler {
    private var nextToken = 1
    private(set) var scheduledDelays: [TimeInterval] = []
    private var pending: [(token: Int, handler: @MainActor () -> Void)] = []

    var pendingCount: Int { pending.count }

    func schedule(delay: TimeInterval, handler: @escaping @MainActor () -> Void) -> () -> Void {
        let token = nextToken
        nextToken += 1
        scheduledDelays.append(delay)
        pending.append((token: token, handler: handler))
        return { [weak self] in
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

@MainActor
final class KeepAwakeQuickMenuTests: XCTestCase {
    private func makeIsolatedDefaults() throws -> UserDefaults {
        let suiteName = "com.zmeter.tests.keepawake.quickmenu.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return defaults
    }

    private func makeInputs(
        mode: KeepAwakeMode = .automatic,
        cooldownMinutes: Int = 5,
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

    func testCooldownPerMinuteBoundaryTicksDecrementLive() {
        let manager = QuickMenuMockPowerAssertionManager()
        let scheduler = QuickMenuCooldownScheduler()
        var currentTime = Date(timeIntervalSince1970: 1_760_000_000)

        let controller = KeepAwakeController(
            manager: manager,
            now: { currentTime },
            scheduleCooldownTimer: scheduler.schedule
        )

        let lastSeen = currentTime
        controller.update(makeInputs(hasLiveAgents: true, lastActiveSeen: lastSeen))
        XCTAssertEqual(controller.status, .activeAutomatic(.systemSleep))

        // Enter cooldown 25s after lastSeen -> 275s left (5m), next boundary in 35s.
        currentTime.addTimeInterval(25)
        controller.update(makeInputs(hasLiveAgents: false, lastActiveSeen: lastSeen))
        XCTAssertEqual(controller.status, .cooldownAutomatic(.systemSleep, remainingSeconds: 275))
        XCTAssertEqual(scheduler.scheduledDelays.last, 35)
        XCTAssertEqual(
            KeepAwakePresentation.statusBadgeTitle(mode: .automatic, status: controller.status, chinese: false),
            "Cooldown · 5m"
        )

        // Boundary tick -> 240s left (4m), schedules next 60s tick.
        currentTime.addTimeInterval(35)
        scheduler.fireNext()
        XCTAssertEqual(controller.status, .cooldownAutomatic(.systemSleep, remainingSeconds: 240))
        XCTAssertEqual(scheduler.scheduledDelays.last, 60)
        XCTAssertEqual(
            KeepAwakePresentation.statusBadgeTitle(mode: .automatic, status: controller.status, chinese: false),
            "Cooldown · 4m"
        )

        // Subsequent minute tick -> 180s left (3m).
        currentTime.addTimeInterval(60)
        scheduler.fireNext()
        XCTAssertEqual(controller.status, .cooldownAutomatic(.systemSleep, remainingSeconds: 180))
        XCTAssertEqual(scheduler.scheduledDelays.last, 60)
    }

    func testCooldownTicksCancelOnModeSwitchAndDeinit() {
        let manager = QuickMenuMockPowerAssertionManager()
        let scheduler = QuickMenuCooldownScheduler()
        let currentTime = Date(timeIntervalSince1970: 1_760_000_000)

        var controller: KeepAwakeController? = KeepAwakeController(
            manager: manager,
            now: { currentTime },
            scheduleCooldownTimer: scheduler.schedule
        )

        controller?.update(makeInputs(hasLiveAgents: false, lastActiveSeen: currentTime))
        XCTAssertEqual(scheduler.pendingCount, 1)

        controller?.update(makeInputs(mode: .manual, hasLiveAgents: false, lastActiveSeen: currentTime))
        XCTAssertEqual(controller?.status, .activeManual(.systemSleep))
        XCTAssertEqual(scheduler.pendingCount, 0)

        controller?.update(makeInputs(mode: .automatic, hasLiveAgents: false, lastActiveSeen: currentTime))
        XCTAssertEqual(scheduler.pendingCount, 1)

        controller = nil
        XCTAssertEqual(scheduler.pendingCount, 0)
        XCTAssertTrue(manager.activeIDs.isEmpty)
    }

    func testAssertionFailureAndRetryRecoveryAcrossControllerAndStore() throws {
        let defaults = try makeIsolatedDefaults()
        let manager = QuickMenuMockPowerAssertionManager()
        manager.shouldFailCreate = true

        let store = Store(defaults: defaults, powerAssertionManager: manager)

        store.setKeepAwakeMode(.manual)
        XCTAssertEqual(store.keepAwakeStatus, .assertionFailed(.systemSleep))
        XCTAssertFalse(store.keepAwakeStatus.isHoldingAssertion)
        XCTAssertTrue(store.keepAwakeStatus.isAssertionFailed)
        XCTAssertNil(store.keepAwakeStatus.assertionKind)

        store.retryKeepAwake()
        XCTAssertEqual(store.keepAwakeStatus, .assertionFailed(.systemSleep))

        manager.shouldFailCreate = false
        store.retryKeepAwake()
        XCTAssertEqual(store.keepAwakeStatus, .activeManual(.systemSleep))
        XCTAssertTrue(store.keepAwakeStatus.isHoldingAssertion)
        XCTAssertEqual(manager.activeIDs.count, 1)

        let controller = KeepAwakeController(manager: manager)
        manager.shouldFailCreate = true
        let now = Date()
        controller.update(makeInputs(preventDisplaySleep: true, hasLiveAgents: true, lastActiveSeen: now))
        XCTAssertEqual(controller.status, .assertionFailed(.displaySleep))

        controller.update(makeInputs(preventDisplaySleep: false, hasLiveAgents: false, lastActiveSeen: now))
        XCTAssertEqual(controller.status, .assertionFailed(.systemSleep))
    }

    func testKeepAwakeSubmenuShowsLiveStatusCheckmarksAndRetry() throws {
        let activeItem = AppDelegate.makeKeepAwakeMenuItem(
            mode: .automatic,
            status: .activeAutomatic(.systemSleep),
            preventDisplaySleep: false,
            chinese: false
        )
        XCTAssertEqual(activeItem.title, "Keep Awake")
        let activeSubmenu = try XCTUnwrap(activeItem.submenu)
        XCTAssertEqual(activeSubmenu.items.first?.title, "Active · Auto · Preventing system sleep")
        XCTAssertEqual(activeSubmenu.items.first?.isEnabled, false)

        let modeItems = activeSubmenu.items.filter { $0.representedObject is String }
        XCTAssertEqual(modeItems.map(\.title), ["Off", "Automatic", "Manual"])
        XCTAssertEqual(modeItems.map(\.state), [.off, .on, .off])
        XCTAssertFalse(activeSubmenu.items.contains { $0.title == "Retry" })

        let failedItem = AppDelegate.makeKeepAwakeMenuItem(
            mode: .manual,
            status: .assertionFailed(.displaySleep),
            preventDisplaySleep: true,
            chinese: false
        )
        let failedSubmenu = try XCTUnwrap(failedItem.submenu)
        XCTAssertEqual(
            failedSubmenu.items.first?.title,
            "Assertion Failed — macOS declined sleep prevention"
        )
        XCTAssertTrue(failedSubmenu.items.contains { $0.title == "Retry" && $0.isEnabled })
        let failedModeItems = failedSubmenu.items.filter { $0.representedObject is String }
        XCTAssertEqual(failedModeItems.map(\.state), [.off, .off, .on])
    }

    func testUnifiedVisualStatesAndAssertionFailureBadges() {
        XCTAssertEqual(KeepAwakePresentation.visualState(mode: .off, status: .inactive), .off)
        XCTAssertEqual(KeepAwakePresentation.visualState(mode: .automatic, status: .inactive), .standbyAutomatic)
        XCTAssertEqual(
            KeepAwakePresentation.visualState(mode: .automatic, status: .activeAutomatic(.systemSleep)),
            .activeAutomatic
        )
        XCTAssertEqual(
            KeepAwakePresentation.visualState(
                mode: .automatic,
                status: .cooldownAutomatic(.systemSleep, remainingSeconds: 120)
            ),
            .cooldownAutomatic
        )
        XCTAssertEqual(
            KeepAwakePresentation.visualState(mode: .manual, status: .activeManual(.systemSleep)),
            .activeManual
        )
        XCTAssertEqual(
            KeepAwakePresentation.visualState(mode: .manual, status: .assertionFailed(.systemSleep)),
            .assertionFailed
        )
        XCTAssertEqual(
            KeepAwakePresentation.statusBadgeTitle(
                mode: .manual,
                status: .assertionFailed(.systemSleep),
                chinese: false
            ),
            "Assertion Failed"
        )
        XCTAssertEqual(
            KeepAwakePresentation.statusBadgeTitle(
                mode: .manual,
                status: .assertionFailed(.systemSleep),
                chinese: true
            ),
            "防休眠失败"
        )
    }

    func testTooltipsAndLocalizationCoverNewKeepAwakeStrings() {
        let manualTooltip = KeepAwakePresentation.dockTooltip(
            mode: .manual,
            status: .activeManual(.displaySleep),
            chinese: false
        )
        XCTAssertTrue(manualTooltip.contains("Keep Awake: Active (Manual)"))
        XCTAssertTrue(manualTooltip.contains("Preventing display sleep"))
        XCTAssertTrue(manualTooltip.contains("Click to choose Keep Awake mode"))

        let failedTooltip = KeepAwakePresentation.dockTooltip(
            mode: .manual,
            status: .assertionFailed(.systemSleep),
            chinese: false
        )
        XCTAssertTrue(failedTooltip.contains("Keep Awake: Assertion Failed"))
        XCTAssertTrue(failedTooltip.contains("macOS declined sleep prevention. Open menu to retry."))

        let localizedKeys = [
            "Inactive · Off",
            "Assertion Failed",
            "Keep Awake: Assertion Failed",
            "Click to choose Keep Awake mode",
            "Waiting for active agents",
            "System sleep allowed",
            "macOS declined sleep prevention",
            "Assertion Failed — macOS declined sleep prevention",
            "macOS declined sleep prevention. Open menu to retry.",
            "Keep Awake Settings…"
        ]
        for key in localizedKeys {
            XCTAssertNotEqual(L(key, chinese: false), L(key, chinese: true))
        }
    }

    func testDockIconMetricsAndInteractionTokensAreUnified() {
        XCTAssertEqual(ZMetrics.iconButtonSize, 20)
        XCTAssertEqual(ZMetrics.dockIconFontSize, 11.5)
        XCTAssertEqual(
            ZChromeInteraction.effectiveOpacity(isEnabled: true, isPressed: true),
            ZChromeInteraction.pressedOpacity,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            ZChromeInteraction.effectiveOpacity(isEnabled: false, isPressed: false),
            ZChromeInteraction.disabledOpacity,
            accuracy: 0.0001
        )
        XCTAssertTrue(ZChromeInteraction.showsFocusRing(isFocused: true, isEnabled: true))
        XCTAssertFalse(ZChromeInteraction.showsFocusRing(isFocused: true, isEnabled: false))
    }
}
