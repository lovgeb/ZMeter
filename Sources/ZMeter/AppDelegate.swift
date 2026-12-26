import AppKit
import SwiftUI
import ZMeterCore
import ZMeterShared

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, ModalPanelSuspending {
    nonisolated static let defaultDeepLinkRefreshCooldown: TimeInterval = 15
    nonisolated static let statusItemAutosaveName = "com.zmeter.menubar.statusItem"

    let store: Store
    let hotkeyManager: GlobalHotkeyManager
    var statusItem: NSStatusItem?
    let popover = NSPopover()
    var logger: ZMeterLogger = .shared
    private let now: () -> Date
    private let deepLinkRefreshCooldown: TimeInterval
    private let activateApp: @MainActor () -> Void
    private var lastDeepLinkRefreshAt: Date?
    private var statusMenu: NSMenu?
    private var debugWindow: NSWindow?
    private var debugHosting: NSHostingController<AnyView>?
    private var popoverHosting: NSHostingController<AnyView>?
    private lazy var ledgerWindowController = SubscriptionLedgerWindowController(store: store)
    private(set) var notchHUDController: NotchHUDController?
    private(set) lazy var settingsWindowController = SettingsWindowController(store: store)
    private var statusHosting: NSHostingView<AnyView>?
    private var outsideClickMonitor: Any?
    private var popoverKeyMonitor: Any?
    private var popoverAnchorWindow: NSWindow?
    private var suppressedToggleEventNumber: Int?
    private var appearanceObservation: NSKeyValueObservation?
    private var widgetRefreshObserver: WidgetRefreshObserver?
    private var didAutoOpenSetupPopover = false
    private(set) var activeModalPanelCount = 0
    private var shouldRestorePopoverFocusAfterModal = false
    private(set) var fitStatusItemCount = 0
    private var lastFittedStatusBarContent: StatusBarContent?
    private var isFitStatusItemScheduled = false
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
        hotkeyManager: GlobalHotkeyManager? = nil
    ) {
        self.store = store
        self.hotkeyManager = hotkeyManager ?? GlobalHotkeyManager()
        self.now = now
        self.deepLinkRefreshCooldown = deepLinkRefreshCooldown
        self.activateApp = activateApp ?? { NSApp.activate(ignoringOtherApps: true) }
        super.init()
    }

    func applicationDidFinishLaunching(_: Notification) {
        store.onUpdate = { [weak self] in self?.updateTitle() }
        store.notificationManager.onNotificationClick = { [weak self] in
            self?.openPopoverFromNotification()
        }
        store.notificationManager.onSessionNotificationClick = { [weak self] context in
            self?.store.focusTerminal(context)
        }
        store.notificationManager.registerDelegate()
        store.onOpenSubscriptionLedger = { [weak self] year in
            self?.openSubscriptionLedgerWindow(year: year)
        }
        store.onOpenSettings = { [weak self] tab in
            self?.openSettingsWindow(tab: tab)
        }
        installMainMenu()
        setupGlobalHotkey()
        setupStatusItem()
        setupPopover()
        setupNotchHUD()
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
            openSettingsWindow()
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
        store.stopClaudeCodeHookServer()
        store.stopLocalAPIServer()
        store.releaseKeepAwake()
        hotkeyManager.unregister()
        if ModalPanelCoordinator.suspender === self {
            ModalPanelCoordinator.suspender = nil
        }
        removeOutsideClickMonitor()
        removePopoverKeyMonitor()
        popoverAnchorWindow?.orderOut(nil)
        notchHUDController?.tearDown()
        notchHUDController = nil
        ledgerWindowController.close()
        settingsWindowController.close()
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        widgetRefreshObserver?.invalidate()
        widgetRefreshObserver = nil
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

    func setupNotchHUD() {
        guard notchHUDController == nil else { return }
        notchHUDController = NotchHUDController(
            store: store,
            onOpenPopover: { [weak self] in
                self?.presentInteractivePopover()
            },
            onOpenSettings: { [weak self] in
                self?.openSettingsWindow(tab: .menuBar)
            }
        )
    }

    func application(_: NSApplication, open urls: [URL]) {
        for url in urls where handleDeepLink(url) {
            break
        }
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        openSettingsWindow()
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
            presentInteractivePopover()
        case let .refresh(silent):
            handleRefreshDeepLink(silent: silent)
        case let .settings(tab):
            openSettingsWindow(tab: tab.map(SettingsTab.init))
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
        if !popover.isShown, statusItem?.button != nil {
            showPopover()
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
        if !popover.isShown, let button = statusItem?.button {
            presentPopover(relativeTo: button)
        }
    }

    private func isDeepLinkRefreshThrottled(at currentTime: Date) -> Bool {
        guard let lastDeepLinkRefreshAt else { return false }
        let elapsed = currentTime.timeIntervalSince(lastDeepLinkRefreshAt)
        return elapsed >= 0 && elapsed < deepLinkRefreshCooldown
    }

    /// Detects missing `tokscale` / `npx` on launch and opens the popover once
    /// to the inline setup card when no cached usage snapshot exists.
    private func checkFirstRunPrerequisites() {
        guard ProcessInfo.processInfo.environment["ZMETER_WINDOW"] != "1" else {
            return
        }
        #if DEBUG
            guard !DebugSnapshot.isRequested else {
                return
            }
        #endif
        store.checkPrerequisites { [weak self] status in
            guard let self,
                  status.needsTokscaleSetup,
                  store.snapshot == nil,
                  !self.didAutoOpenSetupPopover,
                  !self.popover.isShown else
            {
                return
            }
            didAutoOpenSetupPopover = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self,
                      store.isBinaryMissing,
                      store.snapshot == nil,
                      !self.popover.isShown else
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
            button.action = #selector(statusClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            statusHosting = hosting
        }
        statusItem = item
        fitStatusItem()
    }

    /// Hugs the status item to its content width so there is no dead
    /// margin on either side. Because the popover is anchored to a separate
    /// screen-pinned window rather than `NSStatusBarWindow`, resizing the
    /// status item never shifts an open popover.
    func fitStatusItem() {
        guard let hosting = statusHosting, let item = statusItem, let button = item.button else { return }
        fitStatusItemCount += 1
        lastFittedStatusBarContent = store.statusBarState.content
        hosting.layoutSubtreeIfNeeded()
        let contentWidth = ceil(hosting.fittingSize.width)
        if item.length < 0 || abs(item.length - contentWidth) > 0.5 {
            item.length = contentWidth
        }
        let targetFrame = NSRect(x: 0, y: 0, width: contentWidth, height: button.bounds.height)
        if abs(hosting.frame.origin.x - targetFrame.origin.x) > 0.5
            || abs(hosting.frame.width - targetFrame.width) > 0.5
            || abs(hosting.frame.height - targetFrame.height) > 0.5
        {
            hosting.frame = targetFrame
        }
        hosting.autoresizingMask = [.height]
    }

    private func scheduleFitStatusItem() {
        guard !isFitStatusItemScheduled else { return }
        isFitStatusItemScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isFitStatusItemScheduled = false
            if store.statusBarState.content != lastFittedStatusBarContent {
                fitStatusItem()
            }
        }
    }

    @objc private func statusClicked() {
        guard let event = NSApp.currentEvent else {
            togglePopover()
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showContextMenu()
        } else if event.type == .leftMouseUp {
            if let suppressed = suppressedToggleEventNumber {
                suppressedToggleEventNumber = nil
                if event.eventNumber == suppressed {
                    return
                }
            }
            togglePopover()
        } else {
            togglePopover()
        }
    }

    private func setupGlobalHotkey() {
        hotkeyManager.onTrigger = { [weak self] in
            self?.togglePopover(activateOnOpen: true)
        }
        hotkeyManager.onStateChange = { [weak self] state in
            self?.store.globalHotkeyState = state
        }
        store.onGlobalHotkeyCommit = { [weak self] hotkey in
            guard let self else { return false }
            let accepted = hotkeyManager.update(hotkey: hotkey, resumeIfPaused: true)
            store.globalHotkeyState = hotkeyManager.state
            return accepted
        }
        store.onGlobalHotkeyCaptureChange = { [weak self] capturing in
            if capturing {
                self?.hotkeyManager.pause()
            } else {
                self?.hotkeyManager.resume()
            }
        }
        store.onDismissPopover = { [weak self] in
            self?.dismissPopover()
        }
        hotkeyManager.update(hotkey: store.quotaSettings.globalHotkey)
        store.globalHotkeyState = hotkeyManager.state
    }

    func togglePopover(activateOnOpen: Bool = true) {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            if activateOnOpen {
                activateApp()
            }
            showPopover()
        }
    }

    func dismissPopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    private func showPopover() {
        guard let button = statusItem?.button else { return }
        store.performPopoverRefreshIfAllowed(.show)
        presentPopover(relativeTo: button)
    }

    private func openPopoverFromNotification() {
        NSApp.activate(ignoringOtherApps: true)
        if !popover.isShown {
            showPopover()
        }
    }

    /// Anchors `NSPopover` to a dedicated transparent window pinned at the
    /// status-item button's screen frame so resizing `statusItem.length`
    /// while the popover is open never repositions the popover.
    func presentPopover(relativeTo button: NSStatusBarButton) {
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

    static func cliMenuTitle(
        installPath: String?,
        chinese: Bool = prefersChinese
    ) -> String {
        installPath != nil
            ? L("Reinstall CLI", chinese: chinese)
            : L("Install CLI", chinese: chinese)
    }

    func setupMainMenu() {
        installMainMenu()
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

        let login = NSMenuItem(
            title: Self.launchAtLoginMenuTitle(for: store.launchAtLoginState),
            action: #selector(toggleLogin),
            keyEquivalent: ""
        )
        login.target = self
        login.isEnabled = true
        menu.addItem(login)

        menu.addItem(makeMenuItem(for: .openTUI))

        let installCLIItem = NSMenuItem(
            title: Self.cliMenuTitle(installPath: store.cliInstallPath),
            action: #selector(installCLI),
            keyEquivalent: ""
        )
        installCLIItem.target = self
        installCLIItem.isEnabled = true
        menu.addItem(installCLIItem)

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

    private func showContextMenu() {
        if popover.isShown { popover.performClose(nil) }
        store.refreshLaunchAtLoginStatus()
        store.refreshCLIInstallPath()
        let menu = makeContextMenu()
        statusMenu = menu
        if let button = statusItem?.button {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 5), in: button)
        }
    }

    // MARK: - Popover

    func setupPopover() {
        let hosting = NSHostingController(
            rootView: AnyView(DashboardView().environmentObject(store))
        )
        // Drive NSPopover geometry via preferredContentSize rather than
        // `.standardBounds` constraints so macOS 26/27 SDK popovers compute
        // initial and reopened origins from the real SwiftUI size instead of
        // stretching upward from the 320×320 fallback past the top of the screen.
        hosting.sizingOptions = [.preferredContentSize]
        popoverHosting = hosting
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

    @discardableResult
    func withModalPanelSuspended<T>(_ body: () throws -> T) rethrows -> T {
        beginModalPanelSession()
        defer { endModalPanelSession() }
        activateForModalPanel()
        return try body()
    }

    func popoverWillShow(_: Notification) {
        syncPopoverContentAppearance()
        syncPopoverAnimationBehavior()
        store.isPopoverOpen = true
        store.refreshLaunchAtLoginStatus()
        store.refreshNotificationAuthorizationStatus()
        store.performPopoverRefreshIfAllowed(.willShow)
        installOutsideClickDismiss()
        installPopoverKeyMonitor()
    }

    func popoverWillClose(_: Notification) {
        if let event = NSApp.currentEvent,
           event.type == .leftMouseDown,
           event.window === statusItem?.button?.window
        {
            suppressedToggleEventNumber = event.eventNumber
        }
    }

    func popoverDidClose(_: Notification) {
        store.isPopoverOpen = false
        removeOutsideClickMonitor()
        removePopoverKeyMonitor()
        popoverAnchorWindow?.orderOut(nil)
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
        if !popover.isShown || store.isRecordingGlobalHotkey || isForeignWindow(event.window) {
            return event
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
            openQuotaSettings()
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
        let dashboard = DashboardView().environmentObject(store)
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
        guard let button = statusItem?.button else { return }
        let tooltip = Self.statusTooltip(
            snapshot: store.snapshot,
            installedInventory: store.installedAgentInventory,
            statusBarQuotas: store.statusBarQuotas,
            activeQuotas: store.activeQuotas,
            statusBarStyle: store.quotaSettings.statusBarStyle,
            ringStyle: store.quotaSettings.ringStyle,
            providerStyles: store.quotaSettings.providerStyles,
            quotaOrientation: store.quotaSettings.quotaOrientation,
            paceSchedule: store.quotaSettings.paceSchedule,
            lastError: store.lastError,
            errorMessage: store.errorMessage,
            quotaHealth: store.quotaHealth,
            lastSuccessfulQuotaFetch: store.lastSuccessfulQuotaFetch,
            providerStatuses: store.quotaSettings.providerStatusChecksEnabled ? store.providerStatuses : [:],
            limitingSelection: store.limitingQuotaSelection
        )
        if button.toolTip != tooltip {
            button.toolTip = tooltip
        }
        if store.statusBarState.content != lastFittedStatusBarContent {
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
        paceSchedule: QuotaPaceSchedule = .default,
        lastError: ScanError? = nil,
        errorMessage: String? = nil,
        quotaHealth: QuotaHealthState = QuotaHealthState(),
        lastSuccessfulQuotaFetch: Date? = nil,
        providerStatuses: [String: ProviderServiceStatus] = [:],
        limitingSelection: LimitingQuotaSelection? = nil,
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
        let activeAgents = snapshot.agents.filter { agent in
            agent.isActiveToday && (installedInventory?.isInstalled(agent.id) ?? true)
        }
        var lines: [String] = activeAgents.isEmpty
            ? [L("No usage today", chinese: chinese)]
            : activeAgents.map { agent in
                "\(AgentStyle.displayName(for: agent.id)): \(Fmt.tokens(agent.today.tokens))"
            }
        lines.append(
            "\(L("Week", chinese: chinese)) \(Fmt.tokens(snapshot.week.tokens)) · "
                + "\(L("Month", chinese: chinese)) \(Fmt.tokens(snapshot.month.tokens)) · "
                + "\(L("all", chinese: chinese)) \(Fmt.tokens(snapshot.all.tokens))"
        )
        let sectionContext = TooltipSectionContext(
            quotaOrientation: quotaOrientation,
            paceSchedule: paceSchedule,
            chinese: chinese,
            calendar: calendar,
            now: now
        )
        if !statusBarQuotas.isEmpty {
            lines.append("")
            appendLimitingTooltipLine(limitingSelection, context: sectionContext, to: &lines)
            if statusBarQuotas.count >= 2 {
                let orderNames = statusBarQuotas.map(\.provider).joined(separator: " → ")
                lines.append(chinese ? "从左到右：\(orderNames)" : "Left to right: \(orderNames)")
            }
            let defaultStyle = StatusBarProviderStyle(quotaStyle: statusBarStyle, ringStyle: ringStyle)
            var groups: [(style: StatusBarProviderStyle, providers: [String])] = []
            for quota in statusBarQuotas {
                let style = providerStyles[quota.accountKey] ?? defaultStyle
                if let idx = groups.firstIndex(where: { $0.style == style }) {
                    groups[idx].providers.append(quota.displayTitle)
                } else {
                    groups.append((style: style, providers: [quota.displayTitle]))
                }
            }
            if groups.count == 1, let only = groups.first {
                lines.append(only.style.legend(orientation: quotaOrientation, chinese: chinese))
            } else {
                let sep = chinese ? "：" : ": "
                for group in groups {
                    let names = group.providers.joined(separator: " / ")
                    let legend = group.style.legend(orientation: quotaOrientation, chinese: chinese)
                    lines.append("\(names)\(sep)\(legend)")
                }
            }
        }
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
        let quotaOrientation: StatusBarQuotaOrientation
        let paceSchedule: QuotaPaceSchedule
        let chinese: Bool
        let calendar: Calendar
        let now: Date
    }

    private static func appendLimitingTooltipLine(
        _ selection: LimitingQuotaSelection?,
        context: TooltipSectionContext,
        to lines: inout [String]
    ) {
        guard let selection else { return }
        lines.append(
            LimitingQuotaFormatter.tooltipHeaderLine(
                for: selection,
                orientation: context.quotaOrientation,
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
        guard !quotas.isEmpty else { return }
        lines.append("")
        lines.append(title)
        for (index, quota) in quotas.enumerated() {
            if index > 0 {
                lines.append("")
            }
            lines.append(quota.plan.isEmpty ? quota.displayTitle : "\(quota.displayTitle) · \(quota.plan)")
            for metric in quota.metrics {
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
                guard !value.isEmpty else { continue }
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
                    now: context.now,
                    chinese: context.chinese,
                    calendar: context.calendar
                )
                lines.append(line)
            }
        }
    }

    private static func resetsSuffix(
        _ date: Date?,
        now: Date,
        chinese: Bool,
        calendar: Calendar,
        locale: Locale? = nil
    ) -> String {
        guard let date else { return "" }
        let stamp = SharedDateFormatter.shortResetStamp(
            for: date,
            now: now,
            calendar: calendar,
            locale: locale,
            chinese: chinese
        )
        return chinese ? " · \(stamp) \(L("resets", chinese: chinese))" : " · \(L("resets", chinese: chinese)) \(stamp)"
    }

    // MARK: - Actions

    @objc func refreshNow() {
        store.refresh(force: true)
    }

    @objc func openQuotaSettings() {
        openSettingsWindow()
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

    @objc private func openKeepAwakeSettings() {
        openSettingsWindow(tab: .general)
    }

    @objc private func toggleLogin() {
        store.toggleLaunchAtLogin()
        if store.launchAtLoginState.needsUserAttention {
            openSettingsWindow(tab: .general)
        }
    }

    @objc func openTUI() {
        if let onOpenTUI {
            onOpenTUI()
        } else {
            store.openTUI()
        }
    }

    @objc private func installCLI() {
        let result = store.installCLI()
        withModalPanelSuspended {
            let alert = NSAlert()
            var copySnippet: String?
            switch result {
            case let .success(installed):
                alert.alertStyle = .informational
                alert.messageText = L("CLI Installation")
                let quickStartLine = "\(L("Quick start")): \(CLIInstaller.quickStartCommand)"
                if store.cliNeedsPathSetup {
                    let snippet = CLIInstaller.pathExportSnippet()
                    copySnippet = snippet
                    let guidance = String(
                        format: L("CLI installed at %@. Add %@ to PATH to run zmeter from Terminal."),
                        installed.destinationPath,
                        "~/.local/bin"
                    )
                    alert.informativeText = "\(guidance)\n\n\(snippet)\n\n\(quickStartLine)"
                } else {
                    let installedLine = String(format: L("CLI installed at %@"), installed.destinationPath)
                    alert.informativeText = "\(installedLine)\n\n\(quickStartLine)"
                }
            case let .failure(error):
                alert.alertStyle = .warning
                alert.messageText = L("CLI Installation Failed")
                alert.informativeText = error.localizedDescription
            }
            alert.addButton(withTitle: L("Done"))
            if copySnippet != nil {
                alert.addButton(withTitle: L("Copy PATH Command"))
            }
            let response = alert.runModal()
            if response == .alertSecondButtonReturn, let copySnippet {
                store.copyToPasteboard(copySnippet)
            }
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

    func openSettingsWindow(tab: SettingsTab? = nil) {
        if popover.isShown {
            popover.performClose(nil)
        }
        settingsWindowController.show(tab: tab)
    }
}
