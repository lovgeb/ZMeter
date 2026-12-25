import AppKit
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class NotchHUDDisplayAndAccessTests: XCTestCase {
    func testNotchMiniQuotaRingUsesDisplayedPercentInUsedModeWhilePreservingWarningThresholds() {
        let usedSettings = QuotaDisplaySettings(quotaOrientation: .used, lowThresholdPercent: 15)
        let healthy = NotchHUDSnapshot.build(
            liveAgents: [],
            statusBarQuotas: [makeQuota(provider: "Claude", key: "claude", session: 90, weekly: 80)],
            settings: usedSettings,
            chinese: false
        )
        XCTAssertEqual(healthy.primaryQuotaDisplayedPercent, 10)
        XCTAssertEqual(healthy.quotas.first?.displayedPercent, 10)
        XCTAssertFalse(healthy.primaryQuotaIsLow)
        XCTAssertFalse(healthy.primaryQuotaIsCritical)
        XCTAssertEqual(
            NotchMiniQuotaRing.trimFraction(for: Double(healthy.primaryQuotaDisplayedPercent ?? 0)),
            0.10,
            accuracy: 0.001
        )

        let low = NotchHUDSnapshot.build(
            liveAgents: [],
            statusBarQuotas: [makeQuota(provider: "Claude", key: "claude", session: 10, weekly: 60)],
            settings: usedSettings,
            chinese: false
        )
        XCTAssertEqual(low.primaryQuotaDisplayedPercent, 90)
        XCTAssertTrue(low.primaryQuotaIsLow)
        XCTAssertFalse(low.primaryQuotaIsCritical)
        XCTAssertEqual(
            NotchMiniQuotaRing.trimFraction(for: Double(low.primaryQuotaDisplayedPercent ?? 0)),
            0.90,
            accuracy: 0.001
        )

        let critical = NotchHUDSnapshot.build(
            liveAgents: [],
            statusBarQuotas: [makeQuota(provider: "Claude", key: "claude", session: 4, weekly: 60)],
            settings: usedSettings,
            chinese: false
        )
        XCTAssertEqual(critical.primaryQuotaDisplayedPercent, 96)
        XCTAssertTrue(critical.primaryQuotaIsLow)
        XCTAssertTrue(critical.primaryQuotaIsCritical)

        XCTAssertEqual(NotchMiniQuotaRing.trimFraction(for: .nan), 0, accuracy: 0.001)
        XCTAssertEqual(NotchMiniQuotaRing.trimFraction(for: .infinity), 0, accuracy: 0.001)
        XCTAssertEqual(NotchMiniQuotaRing.trimFraction(for: -10), 0, accuracy: 0.001)
        XCTAssertEqual(NotchMiniQuotaRing.trimFraction(for: 140), 1.0, accuracy: 0.001)
    }

    func testQuotaDisplaySettingsMigratesLegacyExternalDisplayFlagToPrimaryDisplayTarget() throws {
        let legacyExternalJSON = """
        {
          "notchHUDEnabled": true,
          "notchHUDShowOnExternalDisplays": true
        }
        """
        let legacyData = try XCTUnwrap(legacyExternalJSON.data(using: .utf8))
        let migrated = try JSONDecoder().decode(QuotaDisplaySettings.self, from: legacyData)
        XCTAssertTrue(migrated.notchHUDEnabled)
        XCTAssertTrue(migrated.notchHUDShowOnExternalDisplays)
        XCTAssertEqual(migrated.notchHUDDisplayTarget, .primaryDisplay)

        var activeTargetSettings = migrated
        activeTargetSettings.setNotchHUDDisplayTarget(.activeDisplay)
        XCTAssertTrue(activeTargetSettings.notchHUDShowOnExternalDisplays)
        let roundTripped = try JSONDecoder().decode(
            QuotaDisplaySettings.self,
            from: JSONEncoder().encode(activeTargetSettings)
        )
        XCTAssertEqual(roundTripped.notchHUDDisplayTarget, .activeDisplay)
        XCTAssertTrue(roundTripped.notchHUDShowOnExternalDisplays)

        activeTargetSettings.setNotchHUDDisplayTarget(.builtInNotch)
        XCTAssertFalse(activeTargetSettings.notchHUDShowOnExternalDisplays)
    }

    func testNotchGeometryExplicitDisplayTargetingAndPrimaryPinning() {
        let primary = NotchScreenDescriptor(frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), safeAreaInsetsTop: 0)
        let secondary = NotchScreenDescriptor(
            frame: CGRect(x: 2560, y: 0, width: 1920, height: 1080),
            safeAreaInsetsTop: 0
        )
        let notched = NotchScreenDescriptor(
            frame: CGRect(x: -1512, y: 0, width: 1512, height: 982),
            safeAreaInsetsTop: 32
        )
        let dual = [primary, secondary]
        let mixed = [primary, notched]

        XCTAssertFalse(NotchGeometry.hasPhysicalNotch(in: dual))
        XCTAssertTrue(NotchGeometry.hasPhysicalNotch(in: mixed))
        XCTAssertNil(NotchGeometry.targetDescriptor(from: dual, mainScreen: secondary, displayTarget: .builtInNotch))
        XCTAssertEqual(
            NotchGeometry.targetDescriptor(from: dual, mainScreen: secondary, displayTarget: .primaryDisplay),
            primary
        )
        XCTAssertEqual(
            NotchGeometry.targetDescriptor(from: dual, mainScreen: secondary, showOnExternalDisplays: true),
            primary
        )
        XCTAssertEqual(
            NotchGeometry.targetDescriptor(from: dual, mainScreen: secondary, displayTarget: .activeDisplay),
            secondary
        )
        XCTAssertEqual(
            NotchGeometry.targetDescriptor(from: mixed, mainScreen: primary, displayTarget: .builtInNotch),
            notched
        )
        XCTAssertEqual(
            NotchGeometry.targetDescriptor(from: mixed, mainScreen: notched, displayTarget: .primaryDisplay),
            primary
        )
    }
}

extension NotchHUDDisplayAndAccessTests {
    func testNotchHUDSettingsAvailabilityDimsPreviewAndShowsNoticeOnNonNotchedMac() {
        let disabledNonNotched = QuotaSettingsView.NotchHUDSettingsAvailability(
            hasPhysicalNotch: false,
            isHUDEnabled: false,
            displayTarget: .builtInNotch
        )
        XCTAssertFalse(disabledNonNotched.isHiddenOnNonNotchedMac)
        XCTAssertFalse(disabledNonNotched.isPreviewActive)

        let enabledHiddenNonNotched = QuotaSettingsView.NotchHUDSettingsAvailability(
            hasPhysicalNotch: false,
            isHUDEnabled: true,
            displayTarget: .builtInNotch
        )
        XCTAssertTrue(enabledHiddenNonNotched.isHiddenOnNonNotchedMac)
        XCTAssertFalse(enabledHiddenNonNotched.isPreviewActive)

        let enabledPrimaryNonNotched = QuotaSettingsView.NotchHUDSettingsAvailability(
            hasPhysicalNotch: false,
            isHUDEnabled: true,
            displayTarget: .primaryDisplay
        )
        XCTAssertFalse(enabledPrimaryNonNotched.isHiddenOnNonNotchedMac)
        XCTAssertTrue(enabledPrimaryNonNotched.isPreviewActive)

        let enabledNotched = QuotaSettingsView.NotchHUDSettingsAvailability(
            hasPhysicalNotch: true,
            isHUDEnabled: true,
            displayTarget: .builtInNotch
        )
        XCTAssertFalse(enabledNotched.isHiddenOnNonNotchedMac)
        XCTAssertTrue(enabledNotched.isPreviewActive)
    }

    func testNewNotchHUDCopyAndAccessibilityLabelsAreLocalizedInEnglishAndChinese() {
        let keys = [
            "Display target",
            "Built-in notch",
            "Primary display",
            "Active display",
            "No physical notch detected. Switch to Primary display to show the virtual HUD.",
            "Show on primary display",
            "Expand tray",
            "Collapse tray",
            "Hover or activate Expand tray to inspect agents and quotas",
            "Click to open ZMeter or collapse the tray",
            "Collapse",
            "Open ZMeter"
        ]
        for key in keys {
            let english = L(key, chinese: false)
            let chinese = L(key, chinese: true)
            XCTAssertFalse(english.isEmpty, "Missing English copy for \(key)")
            XCTAssertFalse(chinese.isEmpty, "Missing Chinese copy for \(key)")
            XCTAssertNotEqual(english, chinese, "Missing Chinese translation for \(key)")
        }
    }

    @MainActor
    func testPrimaryDisplayPinningDoesNotJumpMonitorsOnBackgroundStoreUpdates() throws {
        _ = NSApplication.shared
        let store = Store()
        store.quotaSettings = QuotaDisplaySettings(notchHUDEnabled: true, notchHUDDisplayTarget: .primaryDisplay)
        let primary = NotchScreenDescriptor(frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), safeAreaInsetsTop: 0)
        let secondary = NotchScreenDescriptor(
            frame: CGRect(x: 2560, y: 0, width: 1920, height: 1080),
            safeAreaInsetsTop: 0
        )
        var focusedScreen = primary
        let controller = NotchHUDController(
            store: store,
            onOpenPopover: {},
            onOpenSettings: {},
            dependencies: NotchHUDController.Dependencies(
                notificationCenter: NotificationCenter(),
                workspaceNotificationCenter: NotificationCenter(),
                screenProvider: { ([primary, secondary], focusedScreen) },
                reduceMotionProvider: { true }
            )
        )
        defer { controller.tearDown() }

        let primaryExpected = NotchGeometry.resolve(for: primary).panelFrame(isExpanded: false)
        let secondaryExpected = NotchGeometry.resolve(for: secondary).panelFrame(isExpanded: false)
        XCTAssertEqual(try XCTUnwrap(controller.currentPanelFrame).midX, primaryExpected.midX, accuracy: 1.0)

        focusedScreen = secondary
        store.quotas = [makeQuota(provider: "Claude", key: "claude", session: 90, weekly: 85)]
        controller.syncAll()
        XCTAssertEqual(try XCTUnwrap(controller.currentPanelFrame).midX, primaryExpected.midX, accuracy: 1.0)

        store.setNotchHUDDisplayTarget(.activeDisplay)
        XCTAssertEqual(try XCTUnwrap(controller.currentPanelFrame).midX, secondaryExpected.midX, accuracy: 1.0)
    }

    @MainActor
    func testNonHoverExpandAndCollapseRespectsManualPinAndReduceMotion() throws {
        _ = NSApplication.shared
        let store = Store()
        store.quotaSettings = QuotaDisplaySettings(notchHUDEnabled: true)
        let notched = NotchScreenDescriptor(
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            safeAreaInsetsTop: 32,
            auxiliaryTopLeftArea: CGRect(x: 0, y: 950, width: 666, height: 32),
            auxiliaryTopRightArea: CGRect(x: 846, y: 950, width: 666, height: 32)
        )
        let geometry = NotchGeometry.resolve(for: notched)
        let controller = NotchHUDController(
            store: store,
            onOpenPopover: {},
            onOpenSettings: {},
            dependencies: NotchHUDController.Dependencies(
                notificationCenter: NotificationCenter(),
                workspaceNotificationCenter: NotificationCenter(),
                screenProvider: { ([notched], notched) },
                reduceMotionProvider: { true },
                collapseDebounceInterval: 0.05,
                shrinkFrameDelay: 0.12
            )
        )
        defer { controller.tearDown() }

        controller.expandTray()
        XCTAssertTrue(controller.isExpanded)
        XCTAssertTrue(controller.isManuallyExpanded)
        XCTAssertEqual(try XCTUnwrap(controller.currentPanelFrame).width, geometry.expandedPanelWidth, accuracy: 1.0)

        controller.handleHoverChanged(false)
        XCTAssertTrue(controller.isExpanded)
        XCTAssertTrue(controller.isManuallyExpanded)

        controller.collapseTray()
        XCTAssertFalse(controller.isExpanded)
        XCTAssertFalse(controller.isManuallyExpanded)
        XCTAssertFalse(controller.isCollapsing)
        XCTAssertEqual(try XCTUnwrap(controller.currentPanelFrame).width, geometry.compactWidth, accuracy: 1.0)

        controller.toggleExpanded()
        XCTAssertTrue(controller.isExpanded)
        controller.toggleExpanded()
        XCTAssertFalse(controller.isExpanded)
    }

    @MainActor
    func testAppDelegateSetupNotchHUDActivatesAppWhenOpeningPopover() {
        _ = NSApplication.shared
        let store = Store()
        var activationCount = 0
        let delegate = AppDelegate(store: store, activateApp: { activationCount += 1 })
        delegate.setupNotchHUD()
        defer { delegate.notchHUDController?.tearDown() }

        delegate.notchHUDController?.triggerOpenPopoverForTesting()
        XCTAssertEqual(activationCount, 1)
    }

    private func makeQuota(provider: String, key: String, session: Double?, weekly: Double?) -> ProviderQuota {
        ProviderQuota(
            provider: provider,
            canonicalKey: key,
            plan: "Pro",
            sessionRemainingPercent: session,
            sessionResetsAt: nil,
            weeklyRemainingPercent: weekly,
            weeklyResetsAt: nil,
            metrics: []
        )
    }
}
