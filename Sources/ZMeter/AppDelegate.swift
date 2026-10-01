import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = Store()
    var statusItem: NSStatusItem?
    let popover = NSPopover()
    private var statusMenu: NSMenu?
    private var debugWindow: NSWindow?
    private var debugHosting: NSHostingController<AnyView>?
    private var statusHosting: NSHostingView<AnyView>?
    private var outsideClickMonitor: Any?

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        store.onUpdate = { [weak self] in self?.updateTitle() }
        setupStatusItem()
        setupPopover()

        store.startScheduler()

        if ProcessInfo.processInfo.environment["ZMETER_WINDOW"] == "1" {
            openDebugWindow()
        }

        if ProcessInfo.processInfo.environment["ZMETER_POPOVER"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, !self.popover.isShown else { return }
                self.showPopover()
            }
        }
    }

    // MARK: - Status item

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.title = ""
            let hosting = NSHostingView(rootView: AnyView(StatusBarView().environmentObject(store)))
            button.addSubview(hosting)
            button.action = #selector(statusClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            statusHosting = hosting
        }
        statusItem = item
        fitStatusItem()
    }

    /// Hugs the status item to its content width so there is no dead
    /// margin on either side (re-run when the displayed number changes).
    private func fitStatusItem() {
        guard let hosting = statusHosting, let item = statusItem, let button = item.button else { return }
        hosting.layoutSubtreeIfNeeded()
        let width = ceil(hosting.fittingSize.width)
        item.length = width
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: button.bounds.height)
        hosting.autoresizingMask = [.height]
    }

    @objc private func statusClicked() {
        guard let event = NSApp.currentEvent, let button = statusItem?.button else {
            togglePopover()
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem?.button else { return }
        store.refresh()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func showContextMenu() {
        if popover.isShown { popover.performClose(nil) }
        let menu = NSMenu()
        menu.autoenablesItems = false

        let refresh = NSMenuItem(title: L("Refresh Now"), action: #selector(refreshNow), keyEquivalent: "r")
        refresh.target = self
        refresh.isEnabled = true
        menu.addItem(refresh)

        let loginTitle = store.launchAtLogin
            ? (prefersChinese ? "停用登录启动" : "Disable Launch at Login")
            : (prefersChinese ? "启用登录启动" : "Enable Launch at Login")
        let login = NSMenuItem(title: loginTitle,
            action: #selector(toggleLogin),
            keyEquivalent: ""
        )
        login.target = self
        login.isEnabled = true
        menu.addItem(login)

        let tui = NSMenuItem(title: L("Open TUI in Terminal"), action: #selector(openTUI), keyEquivalent: "t")
        tui.target = self
        tui.isEnabled = true
        menu.addItem(tui)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: L("Quit ZMeter"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)

        statusMenu = menu
        if let button = statusItem?.button {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 5), in: button)
        }
    }

    // MARK: - Popover

    private func setupPopover() {
        popover.contentViewController = NSHostingController(
            rootView: DashboardView().environmentObject(store)
        )
        popover.behavior = .transient
        popover.animates = true
        installOutsideClickDismiss()
    }

    /// `.transient` alone can't dismiss the popover: as an accessory app we
    /// never become active from a status-item click, so outside clicks are
    /// delivered to other apps and AppKit's own dismissal never sees them.
    /// A global monitor only observes clicks that go to *other* apps — i.e.
    /// exactly the "clicked outside the card" case — without interfering
    /// with the status-item toggle (in-app clicks don't reach it).
    private func installOutsideClickDismiss() {
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.popover.isShown else { return }
                self.debugLog("outside click → dismiss popover")
                self.popover.performClose(nil)
            }
        }
    }

    private func openDebugWindow() {
        debugLog("opening debug window (ZMETER_WINDOW=\(ProcessInfo.processInfo.environment["ZMETER_WINDOW"] ?? "nil"))")
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 348, height: 480),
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
        let preview = StatusBarView()
            .environmentObject(store)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
            .background(Color.secondary.opacity(0.12))
        let dashboard = DashboardView().environmentObject(store)
        let hosting = NSHostingController(rootView: AnyView(VStack(spacing: 0) { preview; dashboard }))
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
            window.setContentSize(NSSize(width: 348, height: max(fitting.height, 200)))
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
    private func updateTitle() {
        guard let button = statusItem?.button else { return }
        if let snapshot = store.snapshot {
            var lines = snapshot.agents.map { agent in
                "\(AgentStyle.displayName(for: agent.id)): \(Fmt.tokens(agent.today.tokens)) · \(Fmt.cost(agent.today.cost))"
            }
            lines.append("Week \(Fmt.tokens(snapshot.week.tokens)) · Month \(Fmt.tokens(snapshot.month.tokens)) · All \(Fmt.tokens(snapshot.all.tokens))")
            if let quota = store.quota {
                lines.append("")
                lines.append("\(quota.provider) · \(quota.plan)")
                if let session = quota.sessionRemainingPercent {
                    lines.append("Session \(Int(session.rounded()))% left" + resetsSuffix(quota.sessionResetsAt))
                }
                if let weekly = quota.weeklyRemainingPercent {
                    lines.append("Weekly \(Int(weekly.rounded()))% left" + resetsSuffix(quota.weeklyResetsAt))
                }
            }
            button.toolTip = lines.joined(separator: "\n")
        } else {
            button.toolTip = store.errorMessage ?? "Waiting for first refresh…"
        }
        fitStatusItem()
    }

    private func resetsSuffix(_ date: Date?) -> String {
        guard let date else { return "" }
        let format = Calendar.current.isDateInToday(date) ? "HH:mm" : "MMM d"
        let formatter = DateFormatter()
        formatter.dateFormat = format
        return " · resets \(formatter.string(from: date))"
    }

    // MARK: - Actions

    @objc private func refreshNow() {
        store.refresh(force: true)
    }

    @objc private func toggleLogin() {
        store.toggleLaunchAtLogin()
    }

    @objc private func openTUI() {
        let script = """
        tell application "Terminal"
            do script "tokscale tui"
            activate
        end tell
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        try? process.run()
    }
}
