import AppKit

extension AppDelegate {
    private static let closeShortcutModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
    private static let escapeBlockedModifiers: NSEvent.ModifierFlags = [.command, .option, .control]
    nonisolated static let escapeKeyCode: UInt16 = 53

    func resetCleanSettingsIfNeeded() {
        if !store.hasUnsavedSettingsDraft {
            store.closeSettings()
        }
    }

    func isPopoverCloseShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let characters = event.charactersIgnoringModifiers else {
            return false
        }
        return event.modifierFlags.intersection(Self.closeShortcutModifiers) == .command
            && characters.lowercased() == "w"
    }

    func isPopoverEscapeEvent(_ event: NSEvent) -> Bool {
        event.type == .keyDown
            && event.keyCode == Self.escapeKeyCode
            && event.modifierFlags.isDisjoint(with: Self.escapeBlockedModifiers)
    }

    func handlePopoverEscapeKey(event: NSEvent) {
        let popoverWindow = popover.contentViewController?.view.window
        let targetWindow = popoverWindow ?? event.window
        let activeResponder = targetWindow?.firstResponder ?? NSApp.keyWindow?.firstResponder
        if KeyboardShortcutGuard.isTextInputActive(firstResponder: activeResponder) {
            targetWindow?.makeFirstResponder(nil)
            return
        }
        if store.isShowingSettings {
            store.closeSettings()
            return
        }
        if dashboardState.hasPinnedSankeyFocus {
            dashboardState.clearSankeyFocus()
            return
        }
        dismissPopover()
    }
}
