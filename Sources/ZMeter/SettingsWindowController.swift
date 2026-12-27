import AppKit
import Combine
import SwiftUI
import ZMeterCore
import ZMeterShared

/// Top-level sections in the detached macOS Settings window.
enum SettingsTab: String, CaseIterable, Identifiable, Equatable, Hashable {
    case general
    case menuBar
    case providers

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .general:
            "gearshape"
        case .menuBar:
            "menubar.rectangle"
        case .providers:
            "key.fill"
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
        }
    }

    var shortcutDigit: String {
        switch self {
        case .general:
            "1"
        case .menuBar:
            "2"
        case .providers:
            "3"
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
    var onSelectTabShortcut: ((SettingsTab) -> Void)?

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
        if let tab = matchedTabShortcut(for: event) {
            onSelectTabShortcut?(tab)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func matchedTabShortcut(for event: NSEvent) -> SettingsTab? {
        guard event.type == .keyDown,
              let chars = event.charactersIgnoringModifiers else { return nil }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags == [.command] else { return nil }
        return SettingsTab.allCases.first { $0.shortcutDigit == chars }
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
final class SettingsWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    private static let toolbarIdentifier = NSToolbar.Identifier("ZMeterSettingsToolbar")

    let state: SettingsWindowState
    private let hostingWindowController: DetachedHostingWindowController
    private var toolbar: NSToolbar?
    private var tabCancellable: AnyCancellable?

    var window: NSWindow? { hostingWindowController.window }
    var isRootViewAttached: Bool { hostingWindowController.isRootViewAttached }

    init(store: Store, initialTab: SettingsTab = .general, onRender: (() -> Void)? = nil) {
        let state = SettingsWindowState(selectedTab: initialTab)
        self.state = state
        hostingWindowController = DetachedHostingWindowController(
            configuration: DetachedHostingWindowController.Configuration(
                title: { state.selectedTab.title() },
                minSize: NSSize(
                    width: ZMetrics.settingsWindowMinWidth,
                    height: ZMetrics.settingsWindowMinHeight
                ),
                initialSize: NSSize(
                    width: max(ZMetrics.settingsWindowMinWidth, 600),
                    height: max(ZMetrics.settingsWindowMinHeight, 620)
                ),
                detachesRootViewOnClose: true,
                usesContentMinSize: true,
                makeWindow: { contentRect, styleMask in
                    SettingsWindow(
                        contentRect: contentRect,
                        styleMask: styleMask,
                        backing: .buffered,
                        defer: false
                    )
                },
                makeRootView: {
                    AnyView(
                        SettingsWindowView(state: state, showsTabBar: false, onRender: onRender)
                            .environmentObject(store)
                    )
                }
            )
        )
        super.init()
        hostingWindowController.configureWindow = { [weak self] window in
            self?.configureToolbar(for: window)
        }
        tabCancellable = state.$selectedTab.sink { [weak self] tab in
            self?.syncToolbarAndTitle(for: tab)
        }
    }

    func show(tab: SettingsTab? = nil) {
        if let tab {
            state.selectedTab = tab
        }
        hostingWindowController.show()
        syncToolbarAndTitle(for: state.selectedTab)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        hostingWindowController.windowDidBecomeKey(notification)
    }

    func close() {
        hostingWindowController.close()
    }

    func windowWillClose(_ notification: Notification) {
        hostingWindowController.windowWillClose(notification)
    }

    private func configureToolbar(for window: NSWindow) {
        let toolbar = NSToolbar(identifier: Self.toolbarIdentifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.selectedItemIdentifier = Self.toolbarItemIdentifier(for: state.selectedTab)
        window.toolbar = toolbar
        window.toolbarStyle = .preference
        window.title = state.selectedTab.title()
        window.standardWindowButton(.miniaturizeButton)?.isEnabled = false
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        if let settingsWindow = window as? SettingsWindow {
            settingsWindow.onSelectTabShortcut = { [weak self] tab in
                self?.state.selectedTab = tab
            }
        }
        self.toolbar = toolbar
    }

    private func syncToolbarAndTitle(for tab: SettingsTab) {
        guard let window else { return }
        window.title = tab.title()
        toolbar?.selectedItemIdentifier = Self.toolbarItemIdentifier(for: tab)
    }

    private static func toolbarItemIdentifier(for tab: SettingsTab) -> NSToolbarItem.Identifier {
        NSToolbarItem.Identifier(tab.rawValue)
    }

    @objc private func handleToolbarSelection(_ sender: NSToolbarItem) {
        guard let tab = SettingsTab(rawValue: sender.itemIdentifier.rawValue) else { return }
        state.selectedTab = tab
    }

    func toolbarDefaultItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(Self.toolbarItemIdentifier(for:))
    }

    func toolbarAllowedItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(Self.toolbarItemIdentifier(for:))
    }

    func toolbarSelectableItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(Self.toolbarItemIdentifier(for:))
    }

    func toolbar(
        _: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar _: Bool
    ) -> NSToolbarItem? {
        guard let tab = SettingsTab(rawValue: itemIdentifier.rawValue) else { return nil }
        let title = tab.title()
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = title
        item.paletteLabel = title
        item.toolTip = "\(title) (⌘\(tab.shortcutDigit))"
        item.image = NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: title)
        item.target = self
        item.action = #selector(handleToolbarSelection(_:))
        item.isEnabled = true
        return item
    }
}

/// Dedicated tabbed macOS workspace for ZMeter settings.
struct SettingsWindowView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var state: SettingsWindowState
    var showsTabBar: Bool = true
    var onRender: (() -> Void)?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        onRender?()
        return VStack(spacing: 0) {
            if showsTabBar {
                tabBar
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    .padding(.bottom, 10)

                CardHairline()
            }

            ScrollView {
                QuotaSettingsView(
                    selectedTab: state.selectedTab,
                    apiKeyInputBinding: $state.apiKeyInput
                )
                .padding(.horizontal, 18)
                .padding(.top, showsTabBar ? 14 : 16)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .frame(
            minWidth: ZMetrics.settingsWindowMinWidth,
            minHeight: showsTabBar ? nil : ZMetrics.settingsWindowMinHeight
        )
        .frame(maxWidth: .infinity, maxHeight: showsTabBar ? nil : .infinity, alignment: .top)
        .onAppear {
            store.refreshLaunchAtLoginStatus()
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
