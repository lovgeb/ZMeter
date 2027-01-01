import AppKit
import SwiftUI
import UserNotifications
import ZMeterCore
import ZMeterShared

@MainActor
final class AppDelegate: NSObject,
    NSApplicationDelegate,
    NSPopoverDelegate,
    ModalPanelSuspending,
    UNUserNotificationCenterDelegate
{
    nonisolated static let defaultDeepLinkRefreshCooldown: TimeInterval = 15
    nonisolated static let statusItemAutosaveName = "com.zmeter.menubar.statusItem"

    let store: Store
    let hotkeyManager: GlobalHotkeyManager
    let cycleProviderHotkeyManager: GlobalHotkeyManager
    var statusItem: NSStatusItem?
    var providerStatusItemOrder: [String] = []
    var providerStatusItems: [String: ProviderStatusItemController] = [:]
    weak var lastPopoverAnchorButton: NSStatusBarButton?
    let popover = NSPopover()
    var logger: ZMeterLogger = .shared
    let now: () -> Date
    private let deepLinkRefreshCooldown: TimeInterval
    private let activateApp: @MainActor () -> Void
    private var lastDeepLinkRefreshAt: Date?
    private var statusMenu: NSMenu?
    private var debugWindow: NSWindow?
    private var debugHosting: NSHostingController<AnyView>?
    private var popoverHosting: NSHostingController<AnyView>?
    let dashboardState = DashboardViewState()
    private(set) var isPopoverRootViewAttached = false
    var onDashboardBodyEvaluation: (@MainActor () -> Void)?
    private lazy var ledgerWindowController = SubscriptionLedgerWindowController(store: store)
    private lazy var sessionExplorerWindowController = SessionExplorerWindowController(store: store)
    var statusHosting: NSHostingView<AnyView>?
    private var outsideClickMonitor: Any?
    private var popoverKeyMonitor: Any?
    private var popoverAnchorWindow: NSWindow?
    private var suppressedToggleEventNumber: Int?
    private var appearanceObservation: NSKeyValueObservation?
    private var widgetRefreshObserver: WidgetRefreshObserver?
    private var didAutoOpenSetupPopover = false
    private(set) var activeModalPanelCount = 0
    private var shouldRestorePopoverFocusAfterModal = false
    var fitStatusItemCount = 0
    var statusTooltipBuildCount = 0
    var tooltipUsageHeaderBuildCount = 0
    var lastFittedStatusBarContent: StatusBarContent?
    var lastPrimaryTooltipFingerprint: StatusTooltipFingerprint?
    var isFitStatusItemScheduled = false
    private var lastSyncedPopoverAnimates: Bool?
    var shouldReduceMotion: @MainActor () -> Bool = { ZMotion.shouldReduce(false) }
    var terminateApp: @MainActor () -> Void = { NSApp.terminate(nil) }
    var onOpenTUI: (@MainActor () -> Void)?
    var onOpenLogs: (@MainActor () -> Void)?

    var hasPopoverKeyMonitor: Bool {
        popoverKeyMonitor != nil
    }

    override convenience init() {
        self.init(store: Store())
    }

    init(
        store: Store,
        now: @escaping () -> Date = Date.init,
        deepLinkRefreshCooldown: TimeInterval = AppDelegate.defaultDeepLinkRefreshCooldown,
        activateApp: (@MainActor () -> Void)? = nil,
        hotkeyManager: GlobalHotkeyManager? = nil,
        cycleProviderHotkeyManager: GlobalHotkeyManager? = nil
    ) {
        self.store = store
        self.hotkeyManager = hotkeyManager ?? GlobalHotkeyManager()
        self.cycleProviderHotkeyManager = cycleProviderHotkeyManager
            ?? GlobalHotkeyManager(hotKeyID: GlobalHotkeyManager.cycleProviderHotKeyID)
        self.now = now
        self.deepLinkRefreshCooldown = deepLinkRefreshCooldown
        self.activateApp = activateApp ?? { NSApp.activate(ignoringOtherApps: true) }
        super.init()
    }

    func applicationDidFinishLaunching(_: Notification) {
        store.onUpdate = { [weak self] in self?.updateTitle() }
        store.onOpenSubscriptionLedger = { [weak self] year in
            self?.openSubscriptionLedgerWindow(year: year)
        }
        store.onOpenSessionExplorer = { [weak self] dayKey, projectKey, projectName in
            self?.openSessionExplorerWindow(
                dayKey: dayKey,
                projectKey: projectKey,
                projectName: projectName
            )
        }
        store.onOpenSessionExplorerCompare = { [weak self] in
            self?.openSessionExplorerWindow(mode: .compare)
        }
        store.onOpenSettings = { [weak self] _ in
            self?.presentInteractivePopover()
        }
        installMainMenu()
        if SystemSpendBudgetNotificationCenter.isSupportedBundle {
            UNUserNotificationCenter.current().delegate = self
        }
        setupGlobalHotkey()
        setupStatusItem()
        setupPopover()
        widgetRefreshObserver = WidgetRefreshObserver { [weak self] in
            self?.handleWidgetRefreshSignal()
        }

        store.startScheduler()
        store.startLocalAPIServerIfEnabled()
        checkFirstRunPrerequisites()

        if ProcessInfo.processInfo.environment["ZMETER_WINDOW"] == "1" {
            openDebugWindow()
        }

        if ProcessInfo.processInfo.environment["ZMETER_SETTINGS"] == "1" {
            openSettings()
        }

        if ProcessInfo.processInfo.environment["ZMETER_POPOVER"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, !self.popover.isShown else { return }
                showPopover()
            }
        }

        #if DEBUG
            if DebugSnapshot.isRequested {
                DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
                    print("[ZMeter] DebugSnapshot timeout — terminating")
                    fflush(stdout)
                    exit(0)
                }
            }
        #endif
    }

    func applicationWillTerminate(_: Notification) {
        store.stopLocalAPIServer()
        store.releaseKeepAwake()
        hotkeyManager.unregister()
        cycleProviderHotkeyManager.unregister()
        if ModalPanelCoordinator.suspender === self {
            ModalPanelCoordinator.suspender = nil
        }
        removeOutsideClickMonitor()
        removePopoverKeyMonitor()
        popoverAnchorWindow?.orderOut(nil)
        ledgerWindowController.close()
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        widgetRefreshObserver?.invalidate()
        widgetRefreshObserver = nil
        removeProviderStatusItems()
        logger.flush()
    }

    func installMainMenu() {
        NSApp.mainMenu = makeMainMenu()
    }

    func makeMainMenu() -> NSMenu {
        let mainMenu = NSMenu()
        mainMenu.addItem(makeAppSubmenuItem())
        mainMenu.addItem(makeEditSubmenuItem())
        mainMenu.addItem(makeWindowSubmenuItem())
        return mainMenu
    }

    private func makeAppSubmenuItem() -> NSMenuItem {
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "ZMeter")
        appMenu.autoenablesItems = false
        for command in AppShortcutCommand.allCases {
            if command == .quit {
                appMenu.addItem(.separator())
            }
            appMenu.addItem(makeMenuItem(for: command))
        }
        appItem.submenu = appMenu
        return appItem
    }

    private func makeEditSubmenuItem() -> NSMenuItem {
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: L("Edit"))
        editMenu.addItem(NSMenuItem(title: L("Undo"), action: Selector(("undo:")), keyEquivalent: "z"))
        let redoItem = NSMenuItem(title: L("Redo"), action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: L("Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: L("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: L("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(
            NSMenuItem(title: L("Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        )
        editItem.submenu = editMenu
        return editItem
    }

    private func makeWindowSubmenuItem() -> NSMenuItem {
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: L("Window"))
        windowMenu.addItem(
            NSMenuItem(title: L("Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        )
        windowMenu.addItem(
            NSMenuItem(title: L("Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        )
        windowItem.submenu = windowMenu
        return windowItem
    }

    func application(_: NSApplication, open urls: [URL]) {
        for url in urls where handleDeepLink(url) {
            break
        }
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        resetCleanSettingsIfNeeded()
        presentInteractivePopover()
        return false
    }

    @discardableResult
    func handleDeepLink(_ url: URL) -> Bool {
        let route: WidgetDeepLink
        switch WidgetDeepLink.parseResult(url) {
        case let .success(parsed):
            route = parsed
        case let .failure(error):
            let sanitizedURL = WidgetDeepLink.sanitizedURLForLogging(url)
            let redactedURL = ZMeterLogger.redact(sanitizedURL)
            let redactedReason = ZMeterLogger.redact(error.reason)
            logger.warning(
                "Rejected deep link (\(redactedReason)): \(redactedURL)",
                category: "deeplink",
                stage: error.stage,
                metadata: ["url": redactedURL, "reason": redactedReason]
            )
            return false
        }
        switch route {
        case .dashboard:
            store.closeSettings()
            presentInteractivePopover()
        case let .refresh(silent):
            handleRefreshDeepLink(silent: silent)
        case let .settings(tab):
            openSettings(tab: tab.map(SettingsTab.init))
        case let .subscriptions(year):
            activateApp()
            store.openSubscriptionLedger(year: year)
        }
        return true
    }

    func handleWidgetRefreshSignal() {
        handleRefreshDeepLink(silent: true)
    }

    private func presentInteractivePopover() {
        activateApp()
        if !popover.isShown, let button = activeStatusBarButton() {
            showPopover(relativeTo: button)
        }
    }

    private func handleRefreshDeepLink(silent: Bool) {
        let currentTime = now()
        let isThrottled = isDeepLinkRefreshThrottled(at: currentTime)
        if !isThrottled {
            lastDeepLinkRefreshAt = currentTime
            store.refreshFromDeepLink()
        }
        guard !silent else { return }
        activateApp()
        if !popover.isShown, let button = activeStatusBarButton() {
            presentPopover(relativeTo: button)
        }
    }

    private func isDeepLinkRefreshThrottled(at currentTime: Date) -> Bool {
        guard let lastDeepLinkRefreshAt else { return false }
        let elapsed = currentTime.timeIntervalSince(lastDeepLinkRefreshAt)
        return elapsed >= 0 && elapsed < deepLinkRefreshCooldown
    }

    /// Returns whether first-run onboarding should auto-open the menu-bar popover.
    func shouldAutoOpenOnboardingPopover(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        guard environment["ZMETER_WINDOW"] != "1" else { return false }
        #if DEBUG
            guard !DebugSnapshot.isRequested else { return false }
        #endif
        return store.shouldAutoOpenFirstRunOnboarding
    }

    /// Checks prerequisites on launch and opens the popover once to the
    /// inline onboarding checklist when no cached usage snapshot exists and
    /// onboarding has not been dismissed.
    private func checkFirstRunPrerequisites() {
        guard ProcessInfo.processInfo.environment["ZMETER_WINDOW"] != "1" else {
            return
        }
        #if DEBUG
            guard !DebugSnapshot.isRequested else {
                return
            }
        #endif
        store.checkPrerequisites { [weak self] _ in
            guard let self,
                  shouldAutoOpenOnboardingPopover(),
                  !didAutoOpenSetupPopover,
                  !popover.isShown else
            {
                return
            }
            didAutoOpenSetupPopover = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self,
                      shouldAutoOpenOnboardingPopover(),
                      !popover.isShown else
                {
                    return
                }
                showPopover()
            }
        }
    }

    // MARK: - Status item

    func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = Self.statusItemAutosaveName
        if let button = item.button {
            button.title = ""
            let hosting = NSHostingView(rootView: AnyView(StatusBarView(state: store.statusBarState)))
            button.addSubview(hosting)
            button.target = self
            button.action = #selector(statusClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            statusHosting = hosting
        }
        statusItem = item
        lastPrimaryTooltipFingerprint = nil
        syncStatusItemsForCurrentContent()
        fitStatusItem()
    }

    /// Hugs the status item to its content width so there is no dead
    /// margin on either side. Because the popover is anchored to a separate
    /// screen-pinned window rather than `NSStatusBarWindow`, resizing the
    /// status item never shifts an open popover.
    func fitStatusItem() {
        if let hosting = statusHosting, let item = statusItem, let button = item.button, item.isVisible {
            fitStatusItemCount += 1
            lastFittedStatusBarContent = store.statusBarState.content
            fitHostedStatusItem(item: item, button: button, hosting: hosting)
        }
        fitProviderStatusItems()
    }

    private func scheduleFitStatusItem() {
        guard !isFitStatusItemScheduled else { return }
        isFitStatusItemScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isFitStatusItemScheduled = false
            if needsStatusItemFit() {
                fitStatusItem()
            }
        }
    }

    @objc func statusClicked(_ sender: Any? = nil) {
        let button = (sender as? NSStatusBarButton) ?? activeStatusBarButton()
        guard let event = NSApp.currentEvent else {
            togglePopover(relativeTo: button)
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showContextMenu(relativeTo: button)
        } else if event.type == .leftMouseUp {
            if let suppressed = suppressedToggleEventNumber {
                suppressedToggleEventNumber = nil
                if event.eventNumber == suppressed {
                    return
                }
            }
            togglePopover(relativeTo: button)
        } else {
            togglePopover(relativeTo: button)
        }
    }

    func setupGlobalHotkey() {
        hotkeyManager.onTrigger = { [weak self] in
            self?.togglePopover(activateOnOpen: true)
        }
        hotkeyManager.onStateChange = { [weak self] state in
            self?.store.globalHotkeyState = state
        }
        cycleProviderHotkeyManager.onTrigger = { [weak self] in
            self?.store.cyclePrimaryTrackedProvider(step: 1)
        }
        cycleProviderHotkeyManager.onStateChange = { [weak self] state in
            self?.store.cycleProviderHotkeyState = state
        }
        store.onGlobalHotkeyCommit = { [weak self] hotkey in
            guard let self else { return false }
            let accepted = hotkeyManager.update(hotkey: hotkey, resumeIfPaused: true)
            cycleProviderHotkeyManager.resume()
            store.globalHotkeyState = hotkeyManager.state
            return accepted
        }
        store.onCycleProviderHotkeyCommit = { [weak self] hotkey in
            guard let self else { return false }
            let accepted = cycleProviderHotkeyManager.update(hotkey: hotkey, resumeIfPaused: true)
            hotkeyManager.resume()
            store.cycleProviderHotkeyState = cycleProviderHotkeyManager.state
            return accepted
        }
        store.onGlobalHotkeyCaptureChange = { [weak self] capturing in
            if capturing {
                self?.hotkeyManager.pause()
                self?.cycleProviderHotkeyManager.pause()
            } else {
                self?.hotkeyManager.resume()
                self?.cycleProviderHotkeyManager.resume()
            }
        }
        store.onDismissPopover = { [weak self] in
            self?.dismissPopover()
        }
        hotkeyManager.update(hotkey: store.quotaSettings.globalHotkey)
        store.globalHotkeyState = hotkeyManager.state
        cycleProviderHotkeyManager.update(hotkey: store.quotaSettings.cycleProviderHotkey)
        store.cycleProviderHotkeyState = cycleProviderHotkeyManager.state
    }

    func togglePopover(activateOnOpen: Bool = true, relativeTo button: NSStatusBarButton? = nil) {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            if activateOnOpen {
                activateApp()
            }
            showPopover(relativeTo: button)
        }
    }

    func dismissPopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    private func showPopover(relativeTo button: NSStatusBarButton? = nil) {
        guard let targetButton = button ?? activeStatusBarButton() else { return }
        store.performPopoverRefreshIfAllowed(.show)
        presentPopover(relativeTo: targetButton)
    }

    /// Anchors `NSPopover` to a dedicated transparent window pinned at the
    /// status-item button's screen frame so resizing `statusItem.length`
    /// while the popover is open never repositions the popover.
    func presentPopover(relativeTo button: NSStatusBarButton) {
        lastPopoverAnchorButton = button
        suppressedToggleEventNumber = nil
        preparePopoverContentSize()
        if let buttonWindow = button.window {
            let rectInWindow = button.convert(button.bounds, to: nil)
            let screenRect = buttonWindow.convertToScreen(rectInWindow)
            if screenRect.width > 0, screenRect.height > 0 {
                let anchor = ensurePopoverAnchorWindow()
                anchor.setFrame(screenRect, display: false)
                anchor.orderFrontRegardless()
                if let anchorView = anchor.contentView {
                    popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
                    popover.contentViewController?.view.window?.makeKey()
                    return
                }
            }
        }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func ensurePopoverAnchorWindow() -> NSWindow {
        if let existing = popoverAnchorWindow {
            return existing
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = .statusBar
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        popoverAnchorWindow = window
        return window
    }

    static func launchAtLoginMenuTitle(
        for state: LaunchAtLoginState,
        chinese: Bool = prefersChinese
    ) -> String {
        switch state {
        case .enabled:
            L("Disable Launch at Login", chinese: chinese)
        case .requiresApproval:
            L("Launch at Login (Approval Required)", chinese: chinese)
        case .disabled, .failed:
            L("Enable Launch at Login", chinese: chinese)
        }
    }

    struct KeepAwakeMenuActions {
        var target: AnyObject?
        var selectMode: Selector?
        var toggleDisplaySleep: Selector?
        var retry: Selector?
        var openSettings: Selector?
    }

    static func makeKeepAwakeMenuItem(
        mode: KeepAwakeMode,
        status: KeepAwakeStatus,
        preventDisplaySleep: Bool,
        actions: KeepAwakeMenuActions = KeepAwakeMenuActions(),
        chinese: Bool = prefersChinese
    ) -> NSMenuItem {
        let title = L("Keep Awake", chinese: chinese)
        let rootItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        rootItem.isEnabled = true

        let submenu = NSMenu(title: title)
        submenu.autoenablesItems = false
        appendKeepAwakeStatusItems(to: submenu, mode: mode, status: status, actions: actions, chinese: chinese)
        submenu.addItem(.separator())
        appendKeepAwakeModeItems(to: submenu, mode: mode, actions: actions, chinese: chinese)
        submenu.addItem(.separator())
        appendKeepAwakeFooterItems(
            to: submenu,
            mode: mode,
            preventDisplaySleep: preventDisplaySleep,
            actions: actions,
            chinese: chinese
        )

        rootItem.submenu = submenu
        return rootItem
    }

    private static func appendKeepAwakeStatusItems(
        to submenu: NSMenu,
        mode: KeepAwakeMode,
        status: KeepAwakeStatus,
        actions: KeepAwakeMenuActions,
        chinese: Bool
    ) {
        let summary = KeepAwakePresentation.statusMenuSummary(mode: mode, status: status, chinese: chinese)
        let statusItem = NSMenuItem(title: summary, action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        submenu.addItem(statusItem)

        guard status.isAssertionFailed else { return }
        let retryItem = NSMenuItem(title: L("Retry", chinese: chinese), action: actions.retry, keyEquivalent: "")
        retryItem.target = actions.target
        retryItem.isEnabled = true
        submenu.addItem(retryItem)
    }

    private static func appendKeepAwakeModeItems(
        to submenu: NSMenu,
        mode: KeepAwakeMode,
        actions: KeepAwakeMenuActions,
        chinese: Bool
    ) {
        for option in KeepAwakeMode.allCases {
            let modeItem = NSMenuItem(
                title: option.displayTitle(chinese: chinese),
                action: actions.selectMode,
                keyEquivalent: ""
            )
            modeItem.target = actions.target
            modeItem.representedObject = option.rawValue
            modeItem.isEnabled = true
            modeItem.state = option == mode ? .on : .off
            submenu.addItem(modeItem)
        }
    }

    private static func appendKeepAwakeFooterItems(
        to submenu: NSMenu,
        mode: KeepAwakeMode,
        preventDisplaySleep: Bool,
        actions: KeepAwakeMenuActions,
        chinese: Bool
    ) {
        let displaySleepItem = NSMenuItem(
            title: L("Prevent display sleep", chinese: chinese),
            action: actions.toggleDisplaySleep,
            keyEquivalent: ""
        )
        displaySleepItem.target = actions.target
        displaySleepItem.isEnabled = mode != .off
        displaySleepItem.state = preventDisplaySleep ? .on : .off
        submenu.addItem(displaySleepItem)

        let settingsItem = NSMenuItem(
            title: L("Keep Awake Settings…", chinese: chinese),
            action: actions.openSettings,
            keyEquivalent: ""
        )
        settingsItem.target = actions.target
        settingsItem.isEnabled = true
        submenu.addItem(settingsItem)
    }

    private func makeKeepAwakeMenuItem() -> NSMenuItem {
        Self.makeKeepAwakeMenuItem(
            mode: store.quotaSettings.keepAwakeMode,
            status: store.keepAwakeStatus,
            preventDisplaySleep: store.quotaSettings.keepAwakePreventDisplaySleep,
            actions: KeepAwakeMenuActions(
                target: self,
                selectMode: #selector(selectKeepAwakeMode(_:)),
                toggleDisplaySleep: #selector(toggleKeepAwakePreventDisplaySleep),
                retry: #selector(retryKeepAwake),
                openSettings: #selector(openKeepAwakeSettings)
            )
        )
    }

    func makeMenuItem(for command: AppShortcutCommand) -> NSMenuItem {
        let item = NSMenuItem(
            title: command.title,
            action: command.action,
            keyEquivalent: command.keyEquivalent
        )
        item.keyEquivalentModifierMask = [.command]
        if command.targetsDelegate {
            item.target = self
        }
        item.isEnabled = true
        return item
    }

    func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        menu.addItem(makeMenuItem(for: .refresh))
        menu.addItem(makeMenuItem(for: .settings))
        menu.addItem(makeKeepAwakeMenuItem())
        menu.addItem(makeProviderStatusMenuItem())
        menu.addItem(makeHidePersonalInfoMenuItem())

        let login = NSMenuItem(
            title: Self.launchAtLoginMenuTitle(for: store.launchAtLoginState),
            action: #selector(toggleLogin),
            keyEquivalent: ""
        )
        login.target = self
        login.isEnabled = true
        menu.addItem(login)

        menu.addItem(makeMenuItem(for: .openTUI))

        menu.addItem(.separator())
        menu.addItem(makeMenuItem(for: .openLogs))

        let copyDiagnosticsItem = NSMenuItem(
            title: L("Copy Diagnostics"),
            action: #selector(copyDiagnostics),
            keyEquivalent: ""
        )
        copyDiagnosticsItem.target = self
        copyDiagnosticsItem.isEnabled = true
        menu.addItem(copyDiagnosticsItem)

        let troubleshootingItem = NSMenuItem(
            title: L("Troubleshooting Guide"),
            action: #selector(openTroubleshootingGuide),
            keyEquivalent: ""
        )
        troubleshootingItem.target = self
        troubleshootingItem.isEnabled = true
        menu.addItem(troubleshootingItem)

        menu.addItem(.separator())
        menu.addItem(makeMenuItem(for: .quit))
        return menu
    }

    private func showContextMenu(relativeTo button: NSStatusBarButton? = nil) {
        if popover.isShown { popover.performClose(nil) }
        store.refreshLaunchAtLoginStatus()
        let menu = makeContextMenu()
        statusMenu = menu
        if let targetButton = button ?? activeStatusBarButton() {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: targetButton.bounds.maxY + 5), in: targetButton)
        }
    }

    // MARK: - Popover

    func setupPopover() {
        let hosting = NSHostingController(rootView: AnyView(EmptyView()))
        // Drive NSPopover geometry via preferredContentSize rather than
        // `.standardBounds` constraints so macOS 26/27 SDK popovers compute
        // initial and reopened origins from the real SwiftUI size instead of
        // stretching upward from the 320×320 fallback past the top of the screen.
        hosting.sizingOptions = [.preferredContentSize]
        popoverHosting = hosting
        isPopoverRootViewAttached = false
        popover.contentViewController = hosting
        popover.behavior = .transient
        lastSyncedPopoverAnimates = nil
        syncPopoverAnimationBehavior()
        popover.delegate = self
        ModalPanelCoordinator.suspender = self
        syncPopoverContentAppearance()
        if appearanceObservation == nil {
            appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.syncPopoverContentAppearance()
                }
            }
        }
    }

    func attachPopoverRootViewIfNeeded() {
        guard !isPopoverRootViewAttached, let hosting = popoverHosting else { return }
        hosting.rootView = AnyView(
            DashboardView(
                state: dashboardState,
                onBodyEvaluation: onDashboardBodyEvaluation
            )
            .environmentObjects(from: store)
        )
        isPopoverRootViewAttached = true
        syncPopoverContentAppearance()
    }

    func detachPopoverRootView() {
        guard activeModalPanelCount == 0, isPopoverRootViewAttached, let hosting = popoverHosting else { return }
        hosting.rootView = AnyView(EmptyView())
        hosting.view.layoutSubtreeIfNeeded()
        isPopoverRootViewAttached = false
    }

    func syncPopoverAnimationBehavior() {
        let desired = !shouldReduceMotion()
        if let lastSynced = lastSyncedPopoverAnimates, popover.animates != lastSynced {
            return
        }
        popover.animates = desired
        lastSyncedPopoverAnimates = desired
    }

    @discardableResult
    func preparePopoverContentSize() -> NSSize {
        let fallback = NSSize(width: ZMetrics.popoverWidth, height: ZMetrics.defaultPopoverHeight)
        attachPopoverRootViewIfNeeded()
        guard let hosting = popoverHosting else { return fallback }
        hosting.view.layoutSubtreeIfNeeded()
        let measured = hosting.sizeThatFits(
            in: CGSize(width: ZMetrics.popoverWidth, height: CGFloat.greatestFiniteMagnitude)
        )
        let resolvedHeight = measured.height.isFinite && measured.height >= ZMetrics.minPopoverHeight
            ? ceil(measured.height)
            : ZMetrics.defaultPopoverHeight
        let targetSize = NSSize(width: ZMetrics.popoverWidth, height: resolvedHeight)
        hosting.preferredContentSize = targetSize
        popover.contentSize = targetSize
        return targetSize
    }

    /// Keeps the outer `NSPopoverFrame` / `NSGlassView` on its native vibrant
    /// glass while switching the SwiftUI content view to non-vibrant
    /// `.darkAqua` / `.aqua` so `ScrollView` never breaks `.secondary` vibrancy.
    func syncPopoverContentAppearance() {
        guard let contentView = popover.contentViewController?.view else { return }
        let best = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        let targetName: NSAppearance.Name = (best == .darkAqua) ? .darkAqua : .aqua
        if contentView.appearance?.name != targetName {
            contentView.appearance = NSAppearance(named: targetName)
        }
    }

    func popoverShouldClose(_: NSPopover) -> Bool {
        activeModalPanelCount == 0
    }

    func beginModalPanelSession() {
        if activeModalPanelCount == 0 {
            shouldRestorePopoverFocusAfterModal = popover.isShown
            popover.behavior = .applicationDefined
        }
        activeModalPanelCount += 1
    }

    func endModalPanelSession() {
        activeModalPanelCount = max(0, activeModalPanelCount - 1)
        if activeModalPanelCount == 0 {
            popover.behavior = .transient
            if shouldRestorePopoverFocusAfterModal, popover.isShown {
                popover.contentViewController?.view.window?.makeKeyAndOrderFront(nil)
            }
            shouldRestorePopoverFocusAfterModal = false
        }
    }

    func activateForModalPanel() {
        activateApp()
    }

    func popoverWillShow(_: Notification) {
        attachPopoverRootViewIfNeeded()
        syncPopoverContentAppearance()
        syncPopoverAnimationBehavior()
        store.isPopoverOpen = true
        store.refreshLaunchAtLoginStatus()
        store.performPopoverRefreshIfAllowed(.willShow)
        installOutsideClickDismiss()
        installPopoverKeyMonitor()
    }

    func popoverWillClose(_: Notification) {
        if let event = NSApp.currentEvent,
           event.type == .leftMouseDown,
           isStatusItemWindow(event.window)
        {
            suppressedToggleEventNumber = event.eventNumber
        }
    }

    func popoverDidClose(_: Notification) {
        store.isPopoverOpen = false
        resetCleanSettingsIfNeeded()
        removeOutsideClickMonitor()
        removePopoverKeyMonitor()
        popoverAnchorWindow?.orderOut(nil)
        detachPopoverRootView()
        fitStatusItem()
    }

    /// `.transient` alone can't dismiss the popover: as an accessory app we
    /// never become active from a status-item click, so outside clicks are
    /// delivered to other apps and AppKit's own dismissal never sees them.
    /// Installing the global monitor only while the popover is open avoids
    /// waking the process on every click across the OS while idle.
    private func installOutsideClickDismiss() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleOutsideClick()
            }
        }
    }

    func handleOutsideClick() {
        guard popover.isShown, activeModalPanelCount == 0 else { return }
        debugLog("outside click → dismiss popover")
        popover.performClose(nil)
    }

    private func removeOutsideClickMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    /// Installs a popover-scoped local key monitor so `.accessory` activation
    /// never drops the five advertised Command shortcuts while the popover is
    /// open, without intercepting keys globally while idle.
    private func installPopoverKeyMonitor() {
        guard popoverKeyMonitor == nil else { return }
        popoverKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return event }
                return self.handlePopoverKeyEvent(event)
            }
        }
    }

    private func removePopoverKeyMonitor() {
        if let monitor = popoverKeyMonitor {
            NSEvent.removeMonitor(monitor)
            popoverKeyMonitor = nil
        }
    }

    @discardableResult
    func handlePopoverKeyEvent(_ event: NSEvent) -> NSEvent? {
        if !popover.isShown
            || store.isRecordingGlobalHotkey
            || activeModalPanelCount > 0
            || isForeignWindow(event.window)
        {
            return event
        }
        if isPopoverCloseShortcut(event) {
            guard !event.isARepeat else { return nil }
            dismissPopover()
            return nil
        }
        if isPopoverEscapeEvent(event) {
            guard !event.isARepeat else { return nil }
            handlePopoverEscapeKey(event: event)
            return nil
        }
        if handlePopoverExtendedKeyEvent(event) {
            return nil
        }
        guard let command = AppShortcutCommand.match(event: event) else {
            return event
        }
        guard !event.isARepeat else { return nil }
        performShortcutCommand(command)
        return nil
    }

    private func isForeignWindow(_ eventWindow: NSWindow?) -> Bool {
        guard let eventWindow, let popoverWindow = popover.contentViewController?.view.window else {
            return false
        }
        return eventWindow !== popoverWindow
    }

    func performShortcutCommand(_ command: AppShortcutCommand) {
        switch command {
        case .refresh:
            refreshNow()
        case .settings:
            if popover.isShown, store.isShowingSettings {
                store.closeSettings()
            } else {
                openQuotaSettings()
            }
        case .openTUI:
            openTUI()
        case .openLogs:
            openLogs()
        case .quit:
            terminateApp()
        }
    }

    private func openDebugWindow() {
        store.isPopoverOpen = true
        debugLog(
            "opening debug window (ZMETER_WINDOW=\(ProcessInfo.processInfo.environment["ZMETER_WINDOW"] ?? "nil"))"
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: ZMetrics.popoverWidth, height: 480),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "ZMeter"
        window.level = .floating
        // keep the window alive after close — resizeDebugWindow still touches
        // it on every store update; a released window here means SIGSEGV
        window.isReleasedWhenClosed = false
        // status-item preview strip on top: what the menu bar item renders
        let preview = StatusBarView(state: store.statusBarState)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
            .background(Color.secondary.opacity(0.12))
        let dashboard = DashboardView().environmentObjects(from: store)
        let hosting = NSHostingController(rootView: AnyView(VStack(spacing: 0) { preview
            dashboard
        }))
        window.contentViewController = hosting
        debugHosting = hosting
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        debugWindow = window
        store.onUpdate = { [weak self] in
            self?.updateTitle()
            self?.resizeDebugWindow()
        }
    }

    private func resizeDebugWindow() {
        guard let window = debugWindow, let hosting = debugHosting else { return }
        DispatchQueue.main.async {
            let fitting = hosting.view.fittingSize
            window.setContentSize(NSSize(width: ZMetrics.popoverWidth, height: max(fitting.height, 200)))
        }
    }

    private func debugLog(_ message: String) {
        if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
            print("[ZMeter] \(message)")
        }
    }

    // MARK: - Title

    /// The status item's numbers live in the hosting view (auto-updates via
    /// Store); this only maintains the tooltip.
    func updateTitle() {
        syncStatusItemsForCurrentContent()
        let currentNow = now()
        var sharedUsageHeader: [String]?
        if let button = statusItem?.button, statusItem?.isVisible != false {
            let context = store.quotaDefaultContext
            let statuses = store.quotaSettings.providerStatusChecksEnabled ? store.providerStatuses : [:]
            applyStatusTooltip(
                to: button,
                scope: StatusTooltipScope(
                    statusBarQuotas: store.statusBarQuotas(using: context),
                    activeQuotas: store.activeQuotas(using: context),
                    providerStatuses: statuses,
                    limitingSelection: store.limitingQuotaSelection
                ),
                now: currentNow,
                lastFingerprint: &lastPrimaryTooltipFingerprint,
                sharedUsageHeader: &sharedUsageHeader
            )
        }
        updateProviderStatusItemTooltips(at: currentNow, sharedUsageHeader: &sharedUsageHeader)
        if needsStatusItemFit() {
            scheduleFitStatusItem()
        }
    }

    static func statusTooltip(
        snapshot: UsageSnapshot?,
        installedInventory: InstalledAgentInventory?,
        statusBarQuotas: [ProviderQuota],
        activeQuotas: [ProviderQuota],
        statusBarStyle: StatusBarQuotaStyle,
        ringStyle: StatusBarRingStyle = .rainbowSegments,
        providerStyles: [String: StatusBarProviderStyle] = [:],
        quotaOrientation: StatusBarQuotaOrientation = .remaining,
        resetTimeDisplayStyle: ResetTimeDisplayStyle = .clockTime,
        paceSchedule: QuotaPaceSchedule = .default,
        lastError: ScanError? = nil,
        errorMessage: String? = nil,
        quotaHealth: QuotaHealthState = QuotaHealthState(),
        lastSuccessfulQuotaFetch: Date? = nil,
        providerStatuses: [String: ProviderServiceStatus] = [:],
        limitingSelection: LimitingQuotaSelection? = nil,
        usageHeaderLines: [String]? = nil,
        allQuotas: [ProviderQuota] = [],
        hidePersonalInfo: Bool = false,
        hiddenMetricLabels: [String: [String]] = [:],
        chinese: Bool = prefersChinese,
        calendar: Calendar = .current,
        now: Date = Date()
    ) -> String {
        var warningLines = ProviderServiceStatus.sortedIncidents(from: providerStatuses)
            .map { $0.formattedIncident(style: .tooltip, chinese: chinese) }
        if let errorMessage, !errorMessage.isEmpty {
            warningLines
                .append("⚠ \(L("Usage refresh failed", chinese: chinese)): \(ZMeterLogger.redact(errorMessage))")
        }
        if quotaHealth.isDegraded {
            let staleTitle = if let age = QuotaHealthState.staleAgeLabel(
                since: lastSuccessfulQuotaFetch,
                now: now,
                chinese: chinese
            ) {
                "⚠ \(L("Quota stale", chinese: chinese)) · \(age)"
            } else {
                "⚠ \(L("Quota stale", chinese: chinese))"
            }
            warningLines.append(staleTitle)
            warningLines.append(quotaHealth.failureSummary(chinese: chinese))
        }

        guard let snapshot else {
            if let lastError, !lastError.summary.isEmpty {
                return lastError.summary
            }
            if !warningLines.isEmpty {
                return warningLines.joined(separator: "\n")
            }
            return L("Waiting for first refresh…", chinese: chinese)
        }
        var lines = usageHeaderLines ?? tooltipUsageHeaderLines(
            snapshot: snapshot,
            installedInventory: installedInventory,
            chinese: chinese
        )
        let resolvedAllQuotas = allQuotas.isEmpty ? (activeQuotas.isEmpty ? statusBarQuotas : activeQuotas) : allQuotas
        let sectionContext = TooltipSectionContext(
            statusBarStyle: statusBarStyle,
            ringStyle: ringStyle,
            providerStyles: providerStyles,
            quotaOrientation: quotaOrientation,
            resetTimeDisplayStyle: resetTimeDisplayStyle,
            paceSchedule: paceSchedule,
            allQuotas: resolvedAllQuotas,
            hidePersonalInfo: hidePersonalInfo,
            hiddenMetricLabels: hiddenMetricLabels,
            chinese: chinese,
            calendar: calendar,
            now: now
        )
        appendStatusBarSummary(
            statusBarQuotas: statusBarQuotas,
            limitingSelection: limitingSelection,
            context: sectionContext,
            to: &lines
        )
        let statusBarKeys = Set(statusBarQuotas.map(\.accountKey))
        let menuBarQuotas = activeQuotas.filter { statusBarKeys.contains($0.accountKey) }
        let popoverHeaderQuotas = activeQuotas.filter { !statusBarKeys.contains($0.accountKey) }
        appendQuotaSection(
            title: L("Menu bar", chinese: chinese),
            quotas: menuBarQuotas,
            context: sectionContext,
            to: &lines
        )
        appendQuotaSection(
            title: L("Popover header", chinese: chinese),
            quotas: popoverHeaderQuotas,
            context: sectionContext,
            to: &lines
        )
        if !warningLines.isEmpty {
            lines.append("")
            lines.append(contentsOf: warningLines)
        }
        return lines.joined(separator: "\n")
    }

    private struct TooltipSectionContext {
        let statusBarStyle: StatusBarQuotaStyle
        let ringStyle: StatusBarRingStyle
        let providerStyles: [String: StatusBarProviderStyle]
        let quotaOrientation: StatusBarQuotaOrientation
        let resetTimeDisplayStyle: ResetTimeDisplayStyle
        let paceSchedule: QuotaPaceSchedule
        let allQuotas: [ProviderQuota]
        let hidePersonalInfo: Bool
        let hiddenMetricLabels: [String: [String]]
        let chinese: Bool
        let calendar: Calendar
        let now: Date
    }

    private static func appendStatusBarSummary(
        statusBarQuotas: [ProviderQuota],
        limitingSelection: LimitingQuotaSelection?,
        context: TooltipSectionContext,
        to lines: inout [String]
    ) {
        guard !statusBarQuotas.isEmpty else { return }
        lines.append("")
        appendLimitingTooltipLine(limitingSelection, context: context, to: &lines)
        if statusBarQuotas.count >= 2 {
            let orderNames = statusBarQuotas.map(\.provider).joined(separator: " → ")
            lines.append(context.chinese ? "从左到右：\(orderNames)" : "Left to right: \(orderNames)")
        }
        let defaultStyle = StatusBarProviderStyle(quotaStyle: context.statusBarStyle, ringStyle: context.ringStyle)
        var groups: [(style: StatusBarProviderStyle, providers: [String])] = []
        for quota in statusBarQuotas {
            let style = context.providerStyles[quota.accountKey] ?? defaultStyle
            let title = quota.displayTitle(in: context.allQuotas, hidePersonalInfo: context.hidePersonalInfo)
            if let idx = groups.firstIndex(where: { $0.style == style }) {
                groups[idx].providers.append(title)
            } else {
                groups.append((style: style, providers: [title]))
            }
        }
        if groups.count == 1, let only = groups.first {
            lines.append(only.style.legend(orientation: context.quotaOrientation, chinese: context.chinese))
        } else {
            let sep = context.chinese ? "：" : ": "
            for group in groups {
                let names = group.providers.joined(separator: " / ")
                let legend = group.style.legend(orientation: context.quotaOrientation, chinese: context.chinese)
                lines.append("\(names)\(sep)\(legend)")
            }
        }
    }

    private static func appendLimitingTooltipLine(
        _ selection: LimitingQuotaSelection?,
        context: TooltipSectionContext,
        to lines: inout [String]
    ) {
        guard let selection else { return }
        let providerName = PersonalInfoRedaction.limitingProviderName(
            providerKey: selection.providerKey,
            fallbackName: selection.providerName,
            in: context.allQuotas,
            hidePersonalInfo: context.hidePersonalInfo
        )
        lines.append(
            LimitingQuotaFormatter.tooltipHeaderLine(
                for: selection,
                orientation: context.quotaOrientation,
                resetTimeDisplayStyle: context.resetTimeDisplayStyle,
                providerNameOverride: providerName,
                now: context.now,
                calendar: context.calendar,
                chinese: context.chinese
            )
        )
    }

    private static func appendQuotaSection(
        title: String,
        quotas: [ProviderQuota],
        context: TooltipSectionContext,
        to lines: inout [String]
    ) {
        let entries = quotas.compactMap { quota -> (ProviderQuota, [QuotaMetricItem])? in
            let visible = QuotaDisplaySettings.visibleMetrics(
                for: quota,
                hiddenMetricLabels: context.hiddenMetricLabels
            )
            return visible.isEmpty ? nil : (quota, visible)
        }
        guard !entries.isEmpty else { return }
        lines.append("")
        lines.append(title)
        for (index, entry) in entries.enumerated() {
            let (quota, metrics) = entry
            if index > 0 {
                lines.append("")
            }
            lines.append(quota.headerTitle(in: context.allQuotas, hidePersonalInfo: context.hidePersonalInfo))
            for metric in metrics {
                if let line = formatQuotaMetricLine(metric, context: context) {
                    lines.append(line)
                }
            }
        }
    }

    private static func formatQuotaMetricLine(
        _ metric: QuotaMetricItem,
        context: TooltipSectionContext
    ) -> String? {
        let value = context.quotaOrientation.displayedPercent(fromRemaining: metric.remainingPercent)
            .flatMap(SafeNumerics.clampedRoundedPercent)
            .map { pct in
                switch context.quotaOrientation {
                case .remaining:
                    context.chinese ? "剩 \(pct)%" : "\(pct)% left"
                case .used:
                    context.chinese ? "已用 \(pct)%" : "\(pct)% used"
                }
            } ?? (metric.remainingLabel ?? "")
        guard !value.isEmpty else { return nil }
        var line = "\(metric.label) \(value)"
        if let pace = QuotaPaceCalculator.evaluate(
               metric: metric,
               now: context.now,
               schedule: context.paceSchedule,
               calendar: context.calendar
           ),
           let summary = QuotaPaceFormatter.summaryFragment(for: pace, chinese: context.chinese)
        {
            line += " · \(summary)"
        }
        line += resetsSuffix(
            metric.resetsAt,
            style: context.resetTimeDisplayStyle,
            now: context.now,
            chinese: context.chinese,
            calendar: context.calendar
        )
        return line
    }

    private static func resetsSuffix(
        _ date: Date?,
        style: ResetTimeDisplayStyle = .clockTime,
        now: Date,
        chinese: Bool,
        calendar: Calendar,
        locale: Locale? = nil
    ) -> String {
        guard let resetText = SharedDateFormatter.resetsLabel(
            for: date,
            style: style,
            now: now,
            detailed: false,
            capitalized: false,
            calendar: calendar,
            locale: locale,
            chinese: chinese
        ) else { return "" }
        return " · \(resetText)"
    }

    // MARK: - Actions

    @objc func refreshNow() {
        store.refresh(force: true)
    }

    @objc func openQuotaSettings() {
        openSettings()
    }

    @objc private func selectKeepAwakeMode(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let mode = KeepAwakeMode(rawValue: rawValue) else { return }
        store.setKeepAwakeMode(mode)
    }

    @objc private func toggleKeepAwakePreventDisplaySleep() {
        store.setKeepAwakePreventDisplaySleep(!store.quotaSettings.keepAwakePreventDisplaySleep)
    }

    @objc private func retryKeepAwake() {
        store.retryKeepAwake()
    }

    @objc func openKeepAwakeSettings() {
        openSettings(tab: .general, section: .keepAwake)
    }

    @objc private func toggleLogin() {
        store.toggleLaunchAtLogin()
        if store.launchAtLoginState.needsUserAttention {
            openSettings(tab: .general)
        }
    }

    @objc func openTUI() {
        if let onOpenTUI {
            onOpenTUI()
        } else {
            store.openTUI()
        }
    }

    @objc func openLogs() {
        if let onOpenLogs {
            onOpenLogs()
        } else {
            store.openLogs()
        }
    }

    @objc private func copyDiagnostics() {
        store.copyDiagnostics()
    }

    @objc private func openTroubleshootingGuide() {
        store.openTroubleshootingGuide()
    }

    func openSubscriptionLedgerWindow(year: Int) {
        if popover.isShown {
            popover.performClose(nil)
        }
        ledgerWindowController.show(year: year)
    }

    func openSessionExplorerWindow(
        dayKey: String? = nil,
        projectKey: String? = nil,
        projectName: String? = nil,
        mode: SessionExplorerMode = .sessions
    ) {
        if popover.isShown {
            popover.performClose(nil)
        }
        sessionExplorerWindowController.show(
            dayKey: dayKey,
            projectKey: projectKey,
            projectName: projectName,
            mode: mode
        )
    }

    func openSettings(tab: SettingsTab? = nil, section: SettingsSectionAnchor? = nil) {
        if let tab {
            store.selectedSettingsTab = tab
        } else if let section {
            store.selectedSettingsTab = section.tab
        }
        store.pendingSettingsSectionAnchor = section
        store.isShowingSettings = true
        presentInteractivePopover()
    }

    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent _: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive _: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor [weak self] in
            self?.store.closeSettings()
            self?.presentInteractivePopover()
            completionHandler()
        }
    }
}
