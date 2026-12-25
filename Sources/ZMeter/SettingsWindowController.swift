import AppKit
import SwiftUI
import ZMeterCore
import ZMeterShared

/// Top-level sections in the detached macOS Settings window.
enum SettingsTab: String, CaseIterable, Identifiable, Equatable, Hashable {
    case general
    case menuBar
    case providers
    case alerts
    case cli

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .general:
            "gearshape"
        case .menuBar:
            "menubar.rectangle"
        case .providers:
            "key.fill"
        case .alerts:
            "bell.badge"
        case .cli:
            "terminal"
        }
    }

    var shortcutKey: KeyEquivalent {
        switch self {
        case .general:
            "1"
        case .menuBar:
            "2"
        case .providers:
            "3"
        case .alerts:
            "4"
        case .cli:
            "5"
        }
    }

    func title(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .general:
            L("General", chinese: chinese)
        case .menuBar:
            L("Menu Bar", chinese: chinese)
        case .providers:
            L("Providers", chinese: chinese)
        case .alerts:
            L("Alerts", chinese: chinese)
        case .cli:
            L("CLI", chinese: chinese)
        }
    }

    init(_ deepLinkTab: WidgetDeepLink.SettingsTab) {
        switch deepLinkTab {
        case .general:
            self = .general
        case .menuBar:
            self = .menuBar
        case .providers:
            self = .providers
        case .alerts:
            self = .alerts
        case .cli:
            self = .cli
        }
    }
}

/// Shared observable state for the reusable macOS Settings window.
/// Holds the active tab and any in-progress API key input so switching tabs
/// or focusing another app (such as a password manager) preserves user input.
@MainActor
final class SettingsWindowState: ObservableObject {
    @Published var selectedTab: SettingsTab
    @Published var apiKeyInput: String

    init(selectedTab: SettingsTab = .general, apiKeyInput: String = "") {
        self.selectedTab = selectedTab
        self.apiKeyInput = apiKeyInput
    }
}

/// `NSWindow` subclass for Settings that dismisses on Escape only when
/// no text input (`NSText` / `NSTextField`) holds focus.
@MainActor
final class SettingsWindow: NSWindow {
    private static let escapeKeyCode: UInt16 = 0x35

    static func isTextInputResponder(_ responder: NSResponder?) -> Bool {
        guard let responder else { return false }
        return responder is NSText || responder is NSTextField
    }

    static func shouldDismissOnEscape(firstResponder: NSResponder?) -> Bool {
        !isTextInputResponder(firstResponder)
    }

    override func cancelOperation(_ sender: Any?) {
        guard Self.shouldDismissOnEscape(firstResponder: firstResponder) else { return }
        performClose(sender)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isEscapeKeyEvent(event), Self.shouldDismissOnEscape(firstResponder: firstResponder) {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func isEscapeKeyEvent(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.keyCode == Self.escapeKeyCode else { return false }
        let blockedModifiers: NSEvent.ModifierFlags = [.command, .option, .control]
        return event.modifierFlags.isDisjoint(with: blockedModifiers)
    }
}

/// Reusable `NSWindow` + `NSHostingController` manager for the detached
/// tabbed Settings window. Keeps the window alive across close/reopen
/// (`isReleasedWhenClosed = false`) while detaching the root SwiftUI view
/// on close so background `Store` updates stop when closed.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let store: Store
    private let onRender: (() -> Void)?
    let state: SettingsWindowState
    private(set) var window: NSWindow?
    private var hostingController: NSHostingController<AnyView>?
    private(set) var isRootViewAttached = false

    init(store: Store, initialTab: SettingsTab = .general, onRender: (() -> Void)? = nil) {
        self.store = store
        self.onRender = onRender
        state = SettingsWindowState(selectedTab: initialTab)
        super.init()
    }

    func show(tab: SettingsTab? = nil) {
        if let tab {
            state.selectedTab = tab
        }
        let settingsWindow = ensureWindow()
        attachRootViewIfNeeded()
        settingsWindow.title = L("ZMeter · Settings")
        settingsWindow.animationBehavior = ZMotion.shouldReduce(false) ? .none : .documentWindow
        if settingsWindow.isMiniaturized {
            settingsWindow.deminiaturize(nil)
        }
        store.refreshNotificationAuthorizationStatus()
        store.refreshClaudeHooksStatus()
        settingsWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowDidBecomeKey(_: Notification) {
        store.refreshNotificationAuthorizationStatus()
        store.refreshClaudeHooksStatus()
    }

    func close() {
        detachRootView()
        window?.orderOut(nil)
    }

    func windowWillClose(_: Notification) {
        detachRootView()
    }

    private func makeRootView() -> AnyView {
        AnyView(
            SettingsWindowView(state: state, onRender: onRender)
                .environmentObject(store)
        )
    }

    private func attachRootViewIfNeeded() {
        guard !isRootViewAttached else { return }
        hostingController?.rootView = makeRootView()
        isRootViewAttached = true
    }

    private func detachRootView() {
        guard isRootViewAttached else { return }
        hostingController?.rootView = AnyView(EmptyView())
        hostingController?.view.layoutSubtreeIfNeeded()
        isRootViewAttached = false
    }

    private func ensureWindow() -> NSWindow {
        if let existing = window {
            return existing
        }

        let initialSize = NSSize(
            width: max(ZMetrics.settingsWindowMinWidth, 580),
            height: max(ZMetrics.settingsWindowMinHeight, 540)
        )
        let newWindow = SettingsWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        newWindow.title = L("ZMeter · Settings")
        newWindow.minSize = NSSize(
            width: ZMetrics.settingsWindowMinWidth,
            height: ZMetrics.settingsWindowMinHeight
        )
        newWindow.isReleasedWhenClosed = false
        newWindow.delegate = self

        let hosting = NSHostingController(rootView: makeRootView())
        newWindow.contentViewController = hosting
        newWindow.center()

        hostingController = hosting
        isRootViewAttached = true
        window = newWindow
        return newWindow
    }
}

/// Dedicated tabbed macOS workspace for ZMeter settings.
struct SettingsWindowView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var state: SettingsWindowState
    var onRender: (() -> Void)?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        onRender?()
        return VStack(spacing: 0) {
            tabBar
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 10)

            CardHairline()

            ScrollView {
                QuotaSettingsView(
                    selectedTab: state.selectedTab,
                    apiKeyInputBinding: $state.apiKeyInput
                )
                .padding(16)
            }
        }
        .frame(
            minWidth: ZMetrics.settingsWindowMinWidth,
            minHeight: ZMetrics.settingsWindowMinHeight
        )
        .onAppear {
            store.refreshLaunchAtLoginStatus()
            store.refreshNotificationAuthorizationStatus()
            store.refreshCLIInstallPath()
            store.refreshClaudeCodeStatus()
        }
    }

    private var tabBar: some View {
        HStack(spacing: 6) {
            ForEach(SettingsTab.allCases) { tab in
                tabButton(for: tab)
            }
        }
        .padding(4)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07),
                    lineWidth: 0.5
                )
        }
    }

    private func tabButton(for tab: SettingsTab) -> some View {
        let isSelected = state.selectedTab == tab
        let title = tab.title()
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Button {
            let select = { state.selectedTab = tab }
            if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                withAnimation(anim, select)
            } else {
                select()
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: tab.symbolName)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                Text(title)
                    .font(isSelected ? ZType.captionSemibold : ZType.captionMedium)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(tabFill(isSelected: isSelected), in: shape)
            .overlay {
                if isSelected {
                    shape.strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10),
                        lineWidth: 0.5
                    )
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(tab.shortcutKey, modifiers: .command)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    private func tabFill(isSelected: Bool) -> Color {
        guard isSelected else { return .clear }
        return colorScheme == .dark
            ? Color.white.opacity(0.14)
            : Color.white.opacity(0.92)
    }
}
