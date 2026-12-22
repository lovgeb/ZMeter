import AppKit
import ZMeterCore

/// Shared command table for the five advertised Command shortcuts, wired to
/// both the hidden `NSApp.mainMenu`, the status-item right-click menu, and the
/// popover-scoped local key monitor.
enum AppShortcutCommand: CaseIterable, Equatable {
    case refresh
    case settings
    case openTUI
    case openLogs
    case quit

    private static let shortcutModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    var keyEquivalent: String {
        switch self {
        case .refresh: "r"
        case .settings: ","
        case .openTUI: "t"
        case .openLogs: "l"
        case .quit: "q"
        }
    }

    var title: String {
        switch self {
        case .refresh: L("Refresh Now")
        case .settings: L("Settings…")
        case .openTUI: L("Open TUI in Terminal")
        case .openLogs: L("Open Logs")
        case .quit: L("Quit ZMeter")
        }
    }

    @MainActor
    var action: Selector {
        switch self {
        case .refresh: #selector(AppDelegate.refreshNow)
        case .settings: #selector(AppDelegate.openQuotaSettings)
        case .openTUI: #selector(AppDelegate.openTUI)
        case .openLogs: #selector(AppDelegate.openLogs)
        case .quit: #selector(NSApplication.terminate(_:))
        }
    }

    var targetsDelegate: Bool {
        self != .quit
    }

    static func match(keyEquivalent: String, modifiers: NSEvent.ModifierFlags) -> AppShortcutCommand? {
        guard modifiers.intersection(shortcutModifiers) == .command else { return nil }
        let normalized = keyEquivalent.lowercased()
        return allCases.first { $0.keyEquivalent == normalized }
    }

    static func match(event: NSEvent) -> AppShortcutCommand? {
        guard event.type == .keyDown, let characters = event.charactersIgnoringModifiers else {
            return nil
        }
        return match(keyEquivalent: characters, modifiers: event.modifierFlags)
    }
}
