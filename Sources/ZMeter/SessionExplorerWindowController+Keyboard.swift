import AppKit
import Foundation
import ZMeterCore

@MainActor
extension SessionExplorerWindowController {
    private static let commandFocusModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
    private static let plainKeyBlockedModifiers: NSEvent.ModifierFlags = [.command, .option, .control]
    private static let arrowBlockedModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
    nonisolated static let escapeKeyCode: UInt16 = 53
    nonisolated static let leftArrowKeyCode: UInt16 = 123
    nonisolated static let rightArrowKeyCode: UInt16 = 124
    nonisolated static let downArrowKeyCode: UInt16 = 125
    nonisolated static let upArrowKeyCode: UInt16 = 126

    func installKeyMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return event }
                return self.handleKeyEvent(event)
            }
        }
    }

    func removeKeyMonitor() {
        guard let monitor = keyMonitor else { return }
        NSEvent.removeMonitor(monitor)
        keyMonitor = nil
    }

    func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
        guard event.type == .keyDown, let window, event.window === window else {
            return event
        }
        let isTextInput = KeyboardShortcutGuard.isTextInputActive(firstResponder: window.firstResponder)

        if state.mode == .compare {
            return handleCompareKeyEvent(event, isTextInput: isTextInput)
        }

        if isFindShortcut(event) {
            state.requestSearchFocus()
            return nil
        }
        if isSlashShortcut(event) {
            guard !isTextInput else { return event }
            state.requestSearchFocus()
            return nil
        }
        if isEscapeEvent(event) {
            return handleEscapeKey(event, in: window, isTextInput: isTextInput)
        }
        if let delta = arrowNavigationDelta(for: event) {
            guard !isTextInput else { return event }
            state.moveSelection(by: delta, in: visibleSessionsForNavigation())
            return nil
        }
        return event
    }

    private func handleCompareKeyEvent(_ event: NSEvent, isTextInput: Bool) -> NSEvent? {
        guard !isTextInput else { return event }
        if isEscapeEvent(event) {
            if state.selectedCompareDayIndex != nil {
                state.clearCompareDaySelection()
            } else {
                state.mode = .sessions
            }
            return nil
        }
        if let delta = compareArrowNavigationDelta(for: event) {
            state.moveCompareDaySelection(by: delta, in: pairedDaysForNavigation())
            return nil
        }
        return event
    }

    private func isFindShortcut(_ event: NSEvent) -> Bool {
        guard let chars = event.charactersIgnoringModifiers else { return false }
        return event.modifierFlags.intersection(Self.commandFocusModifiers) == .command
            && chars.lowercased() == "f"
    }

    private func isSlashShortcut(_ event: NSEvent) -> Bool {
        event.charactersIgnoringModifiers == "/"
            && event.modifierFlags.isDisjoint(with: Self.plainKeyBlockedModifiers)
    }

    private func isEscapeEvent(_ event: NSEvent) -> Bool {
        event.keyCode == Self.escapeKeyCode
            && event.modifierFlags.isDisjoint(with: Self.plainKeyBlockedModifiers)
    }

    private func arrowNavigationDelta(for event: NSEvent) -> Int? {
        guard event.modifierFlags.isDisjoint(with: Self.arrowBlockedModifiers) else { return nil }
        switch event.keyCode {
        case Self.upArrowKeyCode:
            return -1
        case Self.downArrowKeyCode:
            return 1
        default:
            return nil
        }
    }

    private func compareArrowNavigationDelta(for event: NSEvent) -> Int? {
        guard event.modifierFlags.isDisjoint(with: Self.arrowBlockedModifiers) else { return nil }
        switch event.keyCode {
        case Self.leftArrowKeyCode:
            return -1
        case Self.rightArrowKeyCode:
            return 1
        default:
            return nil
        }
    }

    private func handleEscapeKey(_ event: NSEvent, in window: NSWindow, isTextInput: Bool) -> NSEvent? {
        if isTextInput {
            if !state.searchText.isEmpty {
                state.searchText = ""
            } else {
                window.makeFirstResponder(nil)
                state.requestSearchDefocus()
            }
            return nil
        }
        if !state.searchText.isEmpty {
            state.searchText = ""
            return nil
        }
        if state.hasActiveFilters {
            state.clearFilters()
            return nil
        }
        return event
    }

    private func visibleSessionsForNavigation() -> [IndexedSession] {
        viewModel.visibleSessions
    }

    private func pairedDaysForNavigation() -> [ComparisonPairedDay] {
        viewModel.comparisonResult?.pairedDays ?? []
    }
}
