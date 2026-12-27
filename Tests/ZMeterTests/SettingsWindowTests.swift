import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class SettingsWindowTests: XCTestCase {
    private var suiteName: String?

    override func tearDown() {
        if let suiteName {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            self.suiteName = nil
        }
        super.tearDown()
    }

    @MainActor
    private func makeIsolatedStore() -> Store {
        let name = "com.zmeter.tests.settings.\(UUID().uuidString)"
        suiteName = name
        let defaults = UserDefaults(suiteName: name) ?? UserDefaults()
        return Store(defaults: defaults)
    }

    @MainActor
    func testSettingsWindowControllerCreatesReusableNonTransientWindow() {
        _ = NSApplication.shared
        let store = makeIsolatedStore()
        let controller = SettingsWindowController(store: store)

        controller.show(tab: .providers)
        guard let firstWindow = controller.window else {
            XCTFail("Expected settings window to be created")
            return
        }

        XCTAssertFalse(firstWindow.isReleasedWhenClosed)
        XCTAssertTrue(firstWindow.styleMask.contains(.titled))
        XCTAssertTrue(firstWindow.styleMask.contains(.closable))
        XCTAssertGreaterThanOrEqual(firstWindow.minSize.width, ZMetrics.settingsWindowMinWidth)
        XCTAssertGreaterThanOrEqual(firstWindow.minSize.height, ZMetrics.settingsWindowMinHeight)
        XCTAssertGreaterThanOrEqual(firstWindow.contentLayoutRect.width, ZMetrics.settingsWindowMinWidth)
        XCTAssertGreaterThanOrEqual(firstWindow.contentLayoutRect.height, ZMetrics.settingsWindowMinHeight)
        XCTAssertEqual(firstWindow.toolbarStyle, .preference)
        XCTAssertEqual(firstWindow.title, SettingsTab.providers.title())
        XCTAssertEqual(firstWindow.toolbar?.selectedItemIdentifier, .init(SettingsTab.providers.rawValue))
        XCTAssertEqual(firstWindow.standardWindowButton(.miniaturizeButton)?.isEnabled, false)
        XCTAssertEqual(firstWindow.standardWindowButton(.zoomButton)?.isEnabled, false)
        XCTAssertEqual(controller.state.selectedTab, .providers)

        controller.state.apiKeyInput = "sk-in-progress-key"
        controller.close()

        // Mutating Store while window is closed must not crash or discard in-progress input.
        store.setRefreshInterval(.fiveMinutes)
        XCTAssertEqual(controller.state.apiKeyInput, "sk-in-progress-key")

        controller.show(tab: .menuBar)
        XCTAssertTrue(controller.window === firstWindow, "Settings window should be reused across close/reopen")
        XCTAssertEqual(controller.state.selectedTab, .menuBar)
        XCTAssertEqual(firstWindow.title, SettingsTab.menuBar.title())
        XCTAssertEqual(firstWindow.toolbar?.selectedItemIdentifier, .init(SettingsTab.menuBar.rawValue))
        XCTAssertEqual(controller.state.apiKeyInput, "sk-in-progress-key")

        controller.show()
        XCTAssertEqual(controller.state.selectedTab, .menuBar, "Reopening without explicit tab preserves active tab")
        controller.close()
    }

    @MainActor
    func testStoreOpenSettingsDeepLinksToRequestedTab() {
        let store = makeIsolatedStore()
        var receivedTabs: [SettingsTab?] = []
        store.onOpenSettings = { tab in
            receivedTabs.append(tab)
        }

        store.openSettings()
        store.openSettings(tab: .general)
        store.openSettings(tab: .menuBar)
        store.openSettings(tab: .providers)

        XCTAssertEqual(receivedTabs, [nil, .general, .menuBar, .providers])
    }

    @MainActor
    func testAppDelegateOpenSettingsWindowClosesPopoverAndSelectsTab() {
        _ = NSApplication.shared
        let store = makeIsolatedStore()
        let delegate = AppDelegate(store: store, activateApp: {})
        defer {
            delegate.settingsWindowController.close()
        }

        delegate.openSettingsWindow(tab: .providers)
        XCTAssertEqual(delegate.settingsWindowController.state.selectedTab, .providers)
        XCTAssertNotNil(delegate.settingsWindowController.window)

        delegate.openSettingsWindow(tab: .general)
        XCTAssertEqual(delegate.settingsWindowController.state.selectedTab, .general)
    }

    @MainActor
    func testApplicationShouldHandleReopenOpensSettingsClosesPopoverAndPreservesTab() throws {
        let app = NSApplication.shared
        let store = makeIsolatedStore()
        let delegate = AppDelegate(store: store, activateApp: {})
        delegate.setupStatusItem()
        delegate.setupPopover()
        delegate.popover.animates = false
        delegate.popover.behavior = .applicationDefined
        defer {
            delegate.popover.performClose(nil)
            delegate.settingsWindowController.close()
            if let item = delegate.statusItem {
                NSStatusBar.system.removeStatusItem(item)
                delegate.statusItem = nil
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }

        delegate.settingsWindowController.state.selectedTab = .providers

        let button = try XCTUnwrap(delegate.statusItem?.button)
        delegate.presentPopover(relativeTo: button)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
        XCTAssertTrue(delegate.popover.isShown)

        let handledWithoutVisibleWindows = delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertFalse(handledWithoutVisibleWindows)
        XCTAssertFalse(delegate.popover.isShown)
        let firstWindow = try XCTUnwrap(delegate.settingsWindowController.window)
        XCTAssertEqual(delegate.settingsWindowController.state.selectedTab, .providers)

        delegate.presentPopover(relativeTo: button)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
        XCTAssertTrue(delegate.popover.isShown)

        let handledWithVisibleWindows = delegate.applicationShouldHandleReopen(app, hasVisibleWindows: true)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertFalse(handledWithVisibleWindows)
        XCTAssertFalse(delegate.popover.isShown)
        XCTAssertTrue(delegate.settingsWindowController.window === firstWindow)
        XCTAssertEqual(delegate.settingsWindowController.state.selectedTab, .providers)
    }

    private func makeSampleQuotas() -> [ProviderQuota] {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        return [
            ProviderQuota(
                provider: "Z.ai",
                plan: "Pro",
                sessionRemainingPercent: 72,
                sessionResetsAt: now.addingTimeInterval(3600),
                weeklyRemainingPercent: 48,
                weeklyResetsAt: now.addingTimeInterval(86400),
                metrics: [
                    QuotaMetricItem(
                        label: "5h",
                        remainingPercent: 72,
                        remainingLabel: nil,
                        resetsAt: now.addingTimeInterval(3600)
                    )
                ]
            ),
            ProviderQuota(
                provider: "Copilot",
                plan: "Pro",
                sessionRemainingPercent: nil,
                sessionResetsAt: nil,
                weeklyRemainingPercent: nil,
                weeklyResetsAt: nil,
                metrics: [
                    QuotaMetricItem(
                        label: "Monthly",
                        remainingPercent: 60,
                        remainingLabel: nil,
                        resetsAt: nil
                    )
                ]
            )
        ]
    }

    @MainActor
    func testAllSettingsTabsRenderCleanlyInDarkAndLightModes() {
        _ = NSApplication.shared
        let store = makeIsolatedStore()
        store.quotas = makeSampleQuotas()

        for appearanceName in [NSAppearance.Name.darkAqua, NSAppearance.Name.aqua] {
            for tab in SettingsTab.allCases {
                let state = SettingsWindowState(selectedTab: tab)
                let hosting = NSHostingView(
                    rootView: SettingsWindowView(state: state)
                        .environmentObject(store)
                        .frame(width: ZMetrics.settingsWindowMinWidth)
                )
                hosting.appearance = NSAppearance(named: appearanceName)
                hosting.layoutSubtreeIfNeeded()
                let fit = hosting.fittingSize
                XCTAssertLessThanOrEqual(
                    fit.width,
                    ZMetrics.settingsWindowMinWidth + 1,
                    "Tab \(tab.rawValue) should fit within settingsWindowMinWidth without horizontal clipping"
                )
                XCTAssertGreaterThan(fit.height, 120)
            }
        }
    }

    func testSettingsWindowAndHelperCaptionLocalizations() {
        let keys = [
            "ZMeter · Settings",
            "General",
            "Menu Bar & Top Bar",
            "Providers & Keys",
            "Alerts & CLI",
            "Auto: 1 min on power, 3 min on battery (3× slower when idle)",
            "Triggers when remaining quota drops to or below this level",
            "Keys are stored securely in macOS Keychain."
        ]

        for key in keys {
            let enValue = L(key, chinese: false)
            let zhValue = L(key, chinese: true)
            XCTAssertFalse(enValue.isEmpty, "English string for '\(key)' should not be empty")
            XCTAssertFalse(zhValue.isEmpty, "Chinese string for '\(key)' should not be empty")
            XCTAssertNotEqual(enValue, zhValue, "Chinese translation missing for '\(key)'")
        }

        for tab in SettingsTab.allCases {
            XCTAssertNotEqual(tab.title(chinese: false), tab.title(chinese: true))
        }
    }
}

final class SettingsWindowUXAndTeardownTests: XCTestCase {
    private var suiteName: String?

    override func tearDown() {
        if let suiteName {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            self.suiteName = nil
        }
        super.tearDown()
    }

    @MainActor
    private func makeIsolatedStore() -> Store {
        let name = "com.zmeter.tests.settings.ux.\(UUID().uuidString)"
        suiteName = name
        let defaults = UserDefaults(suiteName: name) ?? UserDefaults()
        return Store(defaults: defaults)
    }

    @MainActor
    func testSettingsWindowControllerDetachesRootViewOnCloseAndWindowWillClose() {
        _ = NSApplication.shared
        let store = makeIsolatedStore()
        var renderCount = 0
        let controller = SettingsWindowController(store: store, onRender: { renderCount += 1 })

        XCTAssertFalse(controller.isRootViewAttached)
        controller.close()
        XCTAssertFalse(controller.isRootViewAttached)

        controller.show(tab: .providers)
        guard let firstWindow = controller.window else {
            XCTFail("Expected settings window to be created")
            return
        }
        XCTAssertTrue(controller.isRootViewAttached)
        firstWindow.contentViewController?.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertGreaterThanOrEqual(renderCount, 1)

        controller.state.apiKeyInput = "sk-keep-me"
        controller.close()
        XCTAssertFalse(controller.isRootViewAttached)
        let rendersAfterClose = renderCount

        store.setRefreshInterval(.fiveMinutes)
        store.loading = true
        firstWindow.contentViewController?.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(renderCount, rendersAfterClose)
        XCTAssertEqual(controller.state.selectedTab, .providers)
        XCTAssertEqual(controller.state.apiKeyInput, "sk-keep-me")

        controller.show(tab: .general)
        XCTAssertTrue(controller.window === firstWindow)
        XCTAssertTrue(controller.isRootViewAttached)
        XCTAssertEqual(controller.state.selectedTab, .general)
        firstWindow.contentViewController?.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertGreaterThan(renderCount, rendersAfterClose)

        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: firstWindow))
        XCTAssertFalse(controller.isRootViewAttached)
        let rendersAfterWillClose = renderCount

        store.setRefreshInterval(.fifteenMinutes)
        firstWindow.contentViewController?.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(renderCount, rendersAfterWillClose)
        controller.close()
    }

    func testSettingsTabsAndShortcuts() {
        XCTAssertEqual(SettingsTab.allCases, [.general, .menuBar, .providers])
        let keys = SettingsTab.allCases.map(\.shortcutKey)
        XCTAssertEqual(keys, ["1", "2", "3"])

        let newKeys = [
            "Menu Bar",
            "Providers",
            "Add Provider",
            "DETECTED LOCALLY",
            "ADDED & CUSTOM",
            "Custom provider…",
            "Default style",
            "Used for new providers and empty widgets",
            "Use Default (%@)",
            "Default · %@",
            "Subscriptions are detected automatically."
        ]
        for key in newKeys {
            XCTAssertNotEqual(L(key, chinese: false), L(key, chinese: true))
        }
    }

    @MainActor
    func testMainMenuProvidesEditWindowAndSettingsShortcuts() {
        _ = NSApplication.shared
        let store = makeIsolatedStore()
        let delegate = AppDelegate(store: store, activateApp: {})
        let menu = delegate.makeMainMenu()
        let items = menu.items.compactMap(\.submenu).flatMap(\.items)

        let keys = Set(items.map(\.keyEquivalent))
        for required in [",", "q", "z", "x", "c", "v", "a", "w", "m"] {
            XCTAssertTrue(keys.contains(required), "Missing mainMenu shortcut '\(required)'")
        }
        let redoItem = items.first { $0.action == Selector(("redo:")) }
        XCTAssertEqual(redoItem?.keyEquivalent, "z")
        XCTAssertEqual(redoItem?.keyEquivalentModifierMask, [.command, .shift])

        let closeItem = items.first { $0.keyEquivalent == "w" }
        XCTAssertEqual(closeItem?.action, #selector(NSWindow.performClose(_:)))
        XCTAssertNil(closeItem?.target)
    }

    @MainActor
    func testEscapeDismissalRespectsTextInputFocus() {
        _ = NSApplication.shared
        XCTAssertTrue(SettingsWindow.shouldDismissOnEscape(firstResponder: nil))
        XCTAssertTrue(SettingsWindow.shouldDismissOnEscape(firstResponder: NSView()))
        XCTAssertFalse(SettingsWindow.shouldDismissOnEscape(firstResponder: NSTextField()))
        XCTAssertFalse(SettingsWindow.shouldDismissOnEscape(firstResponder: NSSecureTextField()))
        XCTAssertFalse(SettingsWindow.shouldDismissOnEscape(firstResponder: NSTextView()))

        let store = makeIsolatedStore()
        let controller = SettingsWindowController(store: store)
        controller.show(tab: .general)
        XCTAssertTrue(controller.isRootViewAttached)

        controller.window?.cancelOperation(nil)
        XCTAssertFalse(controller.isRootViewAttached)
    }

    @MainActor
    func testDefaultProviderStyleMutatorAndOverrideReset() {
        var settings = QuotaDisplaySettings.default
        for style in StatusBarProviderStyle.allCases {
            settings.setDefaultProviderStyle(style)
            XCTAssertEqual(settings.defaultProviderStyle, style)
            XCTAssertEqual(settings.resolvedStyle(forProvider: "claude"), style)
        }

        let store = makeIsolatedStore()
        store.setStatusBarProviderStyle(.bars, forProvider: "codex")
        store.setDefaultProviderStyle(.monochromeBars)
        XCTAssertEqual(store.quotaSettings.defaultProviderStyle, .monochromeBars)
        XCTAssertEqual(store.quotaSettings.resolvedStyle(forProvider: "claude"), .monochromeBars)
        XCTAssertEqual(store.quotaSettings.resolvedStyle(forProvider: "codex"), .bars)

        store.setStatusBarProviderStyle(nil, forProvider: "codex")
        XCTAssertNil(store.quotaSettings.customStyle(forProvider: "codex"))
        XCTAssertEqual(store.quotaSettings.resolvedStyle(forProvider: "codex"), .monochromeBars)
    }
}
