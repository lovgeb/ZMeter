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
    func testEmbeddedSettingsPreservesTabAndDraftAcrossPopoverCloseAndReopen() {
        _ = NSApplication.shared
        let store = makeIsolatedStore()
        let delegate = AppDelegate(store: store, activateApp: {})
        delegate.setupStatusItem()
        delegate.setupPopover()
        delegate.popover.animates = false
        delegate.popover.behavior = .applicationDefined
        defer {
            delegate.popover.performClose(nil)
            if let item = delegate.statusItem {
                NSStatusBar.system.removeStatusItem(item)
                delegate.statusItem = nil
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }

        delegate.openSettings(tab: .providers)
        XCTAssertTrue(store.isShowingSettings)
        XCTAssertEqual(store.selectedSettingsTab, .providers)
        store.settingsAPIKeyInput = "sk-in-progress-key"

        // Mutating Store or closing popover must preserve the embedded settings state and draft.
        delegate.dismissPopover()
        store.setRefreshInterval(.fiveMinutes)
        XCTAssertTrue(store.isShowingSettings)
        XCTAssertEqual(store.selectedSettingsTab, .providers)
        XCTAssertEqual(store.settingsAPIKeyInput, "sk-in-progress-key")

        delegate.openSettings(tab: .menuBar)
        XCTAssertEqual(store.selectedSettingsTab, .menuBar)
        XCTAssertEqual(store.settingsAPIKeyInput, "sk-in-progress-key")

        delegate.openSettings()
        XCTAssertEqual(store.selectedSettingsTab, .menuBar, "Reopening without explicit tab preserves active tab")

        store.closeSettings()
        XCTAssertFalse(store.isShowingSettings)
        XCTAssertEqual(store.selectedSettingsTab, .menuBar)
    }

    @MainActor
    func testStoreOpenSettingsDeepLinksToRequestedTab() {
        let store = makeIsolatedStore()
        var receivedTabs: [SettingsTab?] = []
        store.onOpenSettings = { tab in
            receivedTabs.append(tab)
        }

        store.openSettings()
        XCTAssertTrue(store.isShowingSettings)
        store.openSettings(tab: .general)
        XCTAssertEqual(store.selectedSettingsTab, .general)
        store.openSettings(tab: .menuBar)
        XCTAssertEqual(store.selectedSettingsTab, .menuBar)
        store.openSettings(tab: .providers)
        XCTAssertEqual(store.selectedSettingsTab, .providers)
        store.openSettings(tab: .advanced)
        XCTAssertEqual(store.selectedSettingsTab, .advanced)

        XCTAssertEqual(receivedTabs, [nil, .general, .menuBar, .providers, .advanced])
    }

    @MainActor
    func testAppDelegateOpenSettingsShowsPopoverAndSelectsTab() {
        _ = NSApplication.shared
        let store = makeIsolatedStore()
        let delegate = AppDelegate(store: store, activateApp: {})

        delegate.openSettings(tab: .providers)
        XCTAssertTrue(delegate.store.isShowingSettings)
        XCTAssertEqual(delegate.store.selectedSettingsTab, .providers)

        delegate.openSettings(tab: .general)
        XCTAssertTrue(delegate.store.isShowingSettings)
        XCTAssertEqual(delegate.store.selectedSettingsTab, .general)
    }

    @MainActor
    func testApplicationShouldHandleReopenShowsDashboardWhenCleanAndPreservesDraft() {
        let app = NSApplication.shared
        let store = makeIsolatedStore()
        let delegate = AppDelegate(store: store, activateApp: {})
        delegate.setupStatusItem()
        delegate.setupPopover()
        delegate.popover.animates = false
        delegate.popover.behavior = .applicationDefined
        defer {
            delegate.popover.performClose(nil)
            if let item = delegate.statusItem {
                NSStatusBar.system.removeStatusItem(item)
                delegate.statusItem = nil
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }

        delegate.openSettings(tab: .providers)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertTrue(delegate.popover.isShown)
        XCTAssertTrue(delegate.store.isShowingSettings)

        let handledWithoutVisibleWindows = delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertFalse(handledWithoutVisibleWindows)
        XCTAssertTrue(delegate.popover.isShown)
        XCTAssertFalse(delegate.store.isShowingSettings)

        let handledWithVisibleWindows = delegate.applicationShouldHandleReopen(app, hasVisibleWindows: true)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertFalse(handledWithVisibleWindows)
        XCTAssertTrue(delegate.popover.isShown)
        XCTAssertFalse(delegate.store.isShowingSettings)

        // When an unsaved draft exists, reopen preserves embedded Settings and its active tab.
        delegate.openSettings(tab: .providers)
        delegate.store.settingsAPIKeyInput = "sk-unsaved-draft"
        delegate.dismissPopover()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertFalse(delegate.popover.isShown)
        XCTAssertTrue(delegate.store.isShowingSettings)

        let handledWithDraft = delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertFalse(handledWithDraft)
        XCTAssertTrue(delegate.popover.isShown)
        XCTAssertTrue(delegate.store.isShowingSettings)
        XCTAssertEqual(delegate.store.selectedSettingsTab, .providers)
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
    func testAllSettingsTabsRenderCleanlyAtPopoverWidthInDarkAndLightModes() {
        _ = NSApplication.shared
        let store = makeIsolatedStore()
        store.quotas = makeSampleQuotas()
        store.quotaSettings.paceSchedule.isEnabled = true

        for appearanceName in [NSAppearance.Name.darkAqua, NSAppearance.Name.aqua] {
            for tab in SettingsTab.allCases {
                let state = SettingsWindowState(selectedTab: tab)
                let hosting = NSHostingView(
                    rootView: SettingsWindowView(state: state, onBack: {})
                        .environmentObjects(from: store)
                        .frame(width: ZMetrics.popoverWidth)
                )
                hosting.appearance = NSAppearance(named: appearanceName)
                hosting.layoutSubtreeIfNeeded()
                let fit = hosting.fittingSize
                XCTAssertLessThanOrEqual(
                    fit.width,
                    ZMetrics.popoverWidth + 1,
                    "Tab \(tab.rawValue) should fit within popoverWidth without horizontal clipping"
                )
                XCTAssertGreaterThan(fit.height, 120)
            }
        }
    }

    func testSettingsWindowAndHelperCaptionLocalizations() {
        let keys = [
            "Back",
            "Settings",
            "General",
            "Providers & Keys",
            "Auto: 1 min on power, 3 min on battery (3× slower when idle)",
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

    func testSettingsTabsAndShortcuts() {
        XCTAssertEqual(SettingsTab.allCases, [.general, .menuBar, .providers, .advanced])
        let keys = SettingsTab.allCases.map(\.shortcutKey)
        XCTAssertEqual(keys, ["1", "2", "3", "4"])

        let newKeys = [
            "Menu Bar",
            "Providers",
            "Advanced",
            "Default pricing",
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

    @MainActor
    func testZaiSettingsAPIKeyInputSyncsBidirectionallyWithProviderDraftMap() {
        let store = makeIsolatedStore()
        XCTAssertFalse(store.hasUnsavedProviderKeyDraft(forProvider: "z.ai"))
        XCTAssertFalse(store.hasUnsavedProviderOrExtensionDrafts)

        store.settingsAPIKeyInput = "sk-z-ai-first"
        XCTAssertEqual(store.settingsProviderKeyDrafts["z.ai"], "sk-z-ai-first")
        XCTAssertEqual(store.providerKeyDraft(forProvider: "z.ai"), "sk-z-ai-first")
        XCTAssertTrue(store.hasUnsavedProviderKeyDraft(forProvider: "z.ai"))
        XCTAssertTrue(store.hasUnsavedProviderOrExtensionDrafts)

        store.setProviderKeyDraft("sk-z-ai-second", forProvider: "Z.ai")
        XCTAssertEqual(store.settingsAPIKeyInput, "sk-z-ai-second")
        XCTAssertEqual(store.settingsProviderKeyDrafts["z.ai"], "sk-z-ai-second")

        store.clearProviderKeyDraft(forProvider: "z.ai")
        XCTAssertEqual(store.settingsAPIKeyInput, "")
        XCTAssertNil(store.settingsProviderKeyDrafts["z.ai"])
        XCTAssertFalse(store.hasUnsavedProviderOrExtensionDrafts)

        store.settingsAPIKeyInput = "sk-z-ai-third"
        store.settingsAPIKeyInput = ""
        XCTAssertNil(store.settingsProviderKeyDrafts["z.ai"])
        XCTAssertFalse(store.hasUnsavedProviderKeyDraft(forProvider: "z.ai"))
    }

    @MainActor
    func testWhitespaceOnlyDraftsDoNotTriggerUnsavedIndicators() {
        let store = makeIsolatedStore()
        store.setProviderKeyDraft("   \n\t ", forProvider: "kimi")
        store.setExtensionSecretDraft("   ", extensionID: "acme", secretID: "token")

        XCTAssertEqual(store.providerKeyDraft(forProvider: "kimi"), "   \n\t ")
        XCTAssertEqual(store.extensionSecretDraft(extensionID: "acme", secretID: "token"), "   ")
        XCTAssertFalse(store.hasUnsavedProviderKeyDraft(forProvider: "kimi"))
        XCTAssertFalse(store.hasUnsavedExtensionSecretDraft(extensionID: "acme", secretID: "token"))
        XCTAssertFalse(store.hasUnsavedProviderOrExtensionDrafts)
    }

    func testShortcutTooltipsIncludeBindingsInEnglishAndChinese() {
        XCTAssertEqual(BottomDockBarView.settingsTooltip(chinese: false), "Settings (⌘,)")
        XCTAssertEqual(BottomDockBarView.settingsTooltip(chinese: true), "设置 (⌘,)")
        XCTAssertEqual(SettingsNavigationHeader.backTooltip(chinese: false), "Back (Esc)")
        XCTAssertEqual(SettingsNavigationHeader.backTooltip(chinese: true), "返回 (Esc)")
        XCTAssertEqual(SettingsTab.allCases.map(\.shortcutDigit), ["1", "2", "3", "4"])
        XCTAssertEqual(
            SettingsTab.allCases.map { $0.tooltip(chinese: false) },
            ["General (⌘1)", "Menu Bar (⌘2)", "Providers (⌘3)", "Advanced (⌘4)"]
        )
        XCTAssertEqual(
            SettingsTab.allCases.map { $0.tooltip(chinese: true) },
            ["通用 (⌘1)", "状态栏 (⌘2)", "服务商 (⌘3)", "高级 (⌘4)"]
        )
    }

    func testChromeInteractionStateTokensMatchDesignContract() {
        XCTAssertEqual(ZChromeInteraction.focusBorderWidth, 1)
        XCTAssertEqual(ZChromeInteraction.focusBorderOpacity, 0.65, accuracy: 0.0001)
        XCTAssertEqual(ZChromeInteraction.pressedOpacity, 0.65, accuracy: 0.0001)
        XCTAssertEqual(ZChromeInteraction.disabledOpacity, 0.28, accuracy: 0.0001)
        XCTAssertEqual(ZChromeInteraction.unselectedTabHoverFillOpacity, 0.05, accuracy: 0.0001)
        XCTAssertEqual(ZChromeInteraction.unselectedTabHoverLabelOpacity, 0.84, accuracy: 0.0001)
        XCTAssertEqual(ZChromeInteraction.effectiveOpacity(isEnabled: false, isPressed: false), 0.28, accuracy: 0.0001)
        XCTAssertEqual(ZChromeInteraction.effectiveOpacity(isEnabled: false, isPressed: true), 0.28, accuracy: 0.0001)
        XCTAssertEqual(ZChromeInteraction.effectiveOpacity(isEnabled: true, isPressed: true), 0.65, accuracy: 0.0001)
        XCTAssertEqual(ZChromeInteraction.effectiveOpacity(isEnabled: true, isPressed: false), 1.0, accuracy: 0.0001)
        XCTAssertFalse(ZChromeInteraction.effectiveHovering(true, isEnabled: false))
        XCTAssertFalse(ZChromeInteraction.effectiveHovering(true, isEnabled: true, isSelected: true))
        XCTAssertTrue(ZChromeInteraction.effectiveHovering(true, isEnabled: true, isSelected: false))
        XCTAssertTrue(ZChromeInteraction.showsFocusRing(isFocused: true, isEnabled: true))
        XCTAssertFalse(ZChromeInteraction.showsFocusRing(isFocused: true, isEnabled: false))
        XCTAssertFalse(ZChromeInteraction.showsFocusRing(isFocused: false, isEnabled: true))
    }
}
