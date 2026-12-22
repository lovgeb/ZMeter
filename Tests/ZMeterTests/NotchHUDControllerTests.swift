import AppKit
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class NotchHUDControllerTests: XCTestCase {
    @MainActor
    func testHoverDebounceCancelsCollapseOnRapidReentryAndCollapsesOnExit() async throws {
        _ = NSApplication.shared
        let store = Store()
        store.quotaSettings = QuotaDisplaySettings(notchHUDEnabled: true)
        let notched = makeNotchedScreenDescriptor()
        let geometry = NotchGeometry.resolve(for: notched)
        let controller = makeController(
            store: store,
            screens: ([notched], notched),
            debounce: 0.06,
            shrinkDelay: 0.06
        )
        defer { controller.tearDown() }

        XCTAssertTrue(controller.isPanelVisible)
        XCTAssertEqual(try XCTUnwrap(controller.currentPanelFrame).width, geometry.compactWidth, accuracy: 1.0)

        controller.handleHoverChanged(true)
        XCTAssertTrue(controller.isExpanded)
        XCTAssertEqual(try XCTUnwrap(controller.currentPanelFrame).width, geometry.expandedPanelWidth, accuracy: 1.0)

        // Rapid pointer exit + re-entry within the debounce window must cancel collapse.
        controller.handleHoverChanged(false)
        try await Task.sleep(nanoseconds: 20_000_000)
        controller.handleHoverChanged(true)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(controller.isHovered)
        XCTAssertTrue(controller.isExpanded)
        XCTAssertFalse(controller.isCollapsing)

        // Exiting without re-entry collapses after debounce + shrink delay.
        controller.handleHoverChanged(false)
        try await Task.sleep(nanoseconds: 180_000_000)
        XCTAssertFalse(controller.isExpanded)
        XCTAssertFalse(controller.isCollapsing)
        XCTAssertEqual(try XCTUnwrap(controller.currentPanelFrame).width, geometry.compactWidth, accuracy: 1.0)
    }

    @MainActor
    func testSyncAllDoesNotCutOffCollapseAnimationMidFlight() async throws {
        _ = NSApplication.shared
        let store = Store()
        store.quotaSettings = QuotaDisplaySettings(
            notchHUDEnabled: true,
            notchHUDAutoHideWhenIdle: true
        )
        store.liveAgents = [makeLiveAgent(id: "claude", model: "claude-sonnet-4", todayTokens: 5000)]
        let notched = makeNotchedScreenDescriptor()
        let geometry = NotchGeometry.resolve(for: notched)
        let controller = makeController(
            store: store,
            screens: ([notched], notched),
            debounce: 0.02,
            shrinkDelay: 0.12
        )
        defer { controller.tearDown() }

        controller.handleHoverChanged(true)
        XCTAssertTrue(controller.isExpanded)

        // Become idle so auto-hide wants to orderOut once collapse finishes.
        store.liveAgents = []
        controller.handleHoverChanged(false)

        // Wait past debounce (20ms) into the 120ms shrink animation window.
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(controller.isExpanded)
        XCTAssertTrue(controller.isCollapsing)
        XCTAssertTrue(controller.isPanelVisible)
        XCTAssertEqual(try XCTUnwrap(controller.currentPanelFrame).width, geometry.expandedPanelWidth, accuracy: 1.0)

        // A Store update / syncAll() mid-collapse must not abruptly shrink or orderOut the panel.
        controller.syncAll()
        XCTAssertTrue(controller.isCollapsing)
        XCTAssertTrue(controller.isPanelVisible)
        XCTAssertEqual(try XCTUnwrap(controller.currentPanelFrame).width, geometry.expandedPanelWidth, accuracy: 1.0)

        // Once the shrink delay completes, the auto-hidden panel orders out cleanly.
        try await Task.sleep(nanoseconds: 140_000_000)
        XCTAssertFalse(controller.isCollapsing)
        XCTAssertFalse(controller.isPanelVisible)
    }

    @MainActor
    func testDisablingNotchHUDTearsDownObserversAndPanel() {
        _ = NSApplication.shared
        let store = Store()
        store.quotaSettings = QuotaDisplaySettings(notchHUDEnabled: true)
        let notched = makeNotchedScreenDescriptor()
        let controller = makeController(store: store, screens: ([notched], notched))
        defer { controller.tearDown() }

        XCTAssertTrue(controller.hasActiveScreenObservers)
        XCTAssertTrue(controller.isPanelVisible)

        store.quotaSettings = QuotaDisplaySettings(notchHUDEnabled: false)
        XCTAssertFalse(controller.hasActiveScreenObservers)
        XCTAssertFalse(controller.isPanelVisible)
        XCTAssertFalse(controller.isExpanded)

        store.quotaSettings = QuotaDisplaySettings(notchHUDEnabled: true)
        XCTAssertTrue(controller.hasActiveScreenObservers)
        XCTAssertTrue(controller.isPanelVisible)
    }

    @MainActor
    func testDeinitRemovesObserversWithoutTearDown() {
        _ = NSApplication.shared
        let store = Store()
        store.quotaSettings = QuotaDisplaySettings(notchHUDEnabled: true)
        let center = NotificationCenter()
        let workspaceCenter = NotificationCenter()

        weak var weakScreenObserver: AnyObject?
        weak var weakSpaceObserver: AnyObject?

        autoreleasepool {
            let dependencies = NotchHUDController.Dependencies(
                notificationCenter: center,
                workspaceNotificationCenter: workspaceCenter,
                screenProvider: { ([], nil) }
            )
            var controller: NotchHUDController? = NotchHUDController(
                store: store,
                onOpenPopover: {},
                onOpenSettings: {},
                dependencies: dependencies
            )
            XCTAssertTrue(controller?.hasActiveScreenObservers == true)
            weakScreenObserver = controller?.screenObserverForTesting
            weakSpaceObserver = controller?.spaceObserverForTesting
            XCTAssertNotNil(weakScreenObserver)
            XCTAssertNotNil(weakSpaceObserver)
            // Intentionally drop without calling tearDown().
            controller = nil
        }

        XCTAssertNil(weakScreenObserver)
        XCTAssertNil(weakSpaceObserver)
    }

    @MainActor
    private func makeController(
        store: Store,
        screens: ([NotchScreenDescriptor], NotchScreenDescriptor?),
        debounce: TimeInterval = 0.05,
        shrinkDelay: TimeInterval = 0.05
    ) -> NotchHUDController {
        let dependencies = NotchHUDController.Dependencies(
            notificationCenter: NotificationCenter(),
            workspaceNotificationCenter: NotificationCenter(),
            screenProvider: { screens },
            reduceMotionProvider: { false },
            collapseDebounceInterval: debounce,
            shrinkFrameDelay: shrinkDelay
        )
        return NotchHUDController(
            store: store,
            onOpenPopover: {},
            onOpenSettings: {},
            dependencies: dependencies
        )
    }

    private func makeNotchedScreenDescriptor() -> NotchScreenDescriptor {
        NotchScreenDescriptor(
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            safeAreaInsetsTop: 32,
            auxiliaryTopLeftArea: CGRect(x: 0, y: 950, width: 666, height: 32),
            auxiliaryTopRightArea: CGRect(x: 846, y: 950, width: 666, height: 32)
        )
    }

    private func makeLiveAgent(id: String, model: String, todayTokens: Int) -> LiveAgent {
        let bucket = Bucket(
            tokens: todayTokens,
            messages: 5,
            input: todayTokens / 2,
            output: todayTokens / 2
        )
        return LiveAgent(
            id: id,
            hour: nil,
            lastActivity: Date(),
            today: bucket,
            models: [model]
        )
    }
}
