import AppKit

extension AppDelegate {
    enum ProviderSwitcherShortcut: Equatable {
        case previous
        case next
        case direct(Int)
    }

    private static let closeShortcutModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
    private static let escapeBlockedModifiers: NSEvent.ModifierFlags = [.command, .option, .control]
    nonisolated static let escapeKeyCode: UInt16 = 53
    nonisolated static let leftArrowKeyCode: UInt16 = 123
    nonisolated static let rightArrowKeyCode: UInt16 = 124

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

    func isSettingsSearchShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let characters = event.charactersIgnoringModifiers else {
            return false
        }
        return event.modifierFlags.intersection(Self.closeShortcutModifiers) == .command
            && characters.lowercased() == "f"
    }

    func matchProviderSwitcherShortcut(_ event: NSEvent) -> ProviderSwitcherShortcut? {
        guard event.type == .keyDown else { return nil }
        let modifiers = event.modifierFlags.intersection(Self.closeShortcutModifiers)
        if modifiers.isEmpty {
            if event.keyCode == Self.leftArrowKeyCode {
                return .previous
            }
            if event.keyCode == Self.rightArrowKeyCode {
                return .next
            }
            return nil
        }
        if modifiers == .command,
           let characters = event.charactersIgnoringModifiers,
           characters.count == 1,
           let digit = Int(characters),
           (1 ... 9).contains(digit)
        {
            return .direct(digit - 1)
        }
        return nil
    }

    func handlePopoverExtendedKeyEvent(_ event: NSEvent) -> Bool {
        if store.isShowingSettings, isSettingsSearchShortcut(event) {
            if !event.isARepeat {
                store.requestSettingsSearchFocus()
            }
            return true
        }
        if !store.isShowingSettings,
           let switcher = matchProviderSwitcherShortcut(event),
           !isPopoverTextInputActive(event: event)
        {
            if !event.isARepeat {
                handleProviderSwitcherShortcut(switcher)
            }
            return true
        }
        return false
    }

    func handleProviderSwitcherShortcut(_ shortcut: ProviderSwitcherShortcut) {
        switch shortcut {
        case .previous:
            store.cyclePrimaryTrackedProvider(step: -1)
        case .next:
            store.cyclePrimaryTrackedProvider(step: 1)
        case let .direct(index):
            store.selectTrackedProvider(at: index)
        }
    }

    func isPopoverTextInputActive(event: NSEvent) -> Bool {
        let popoverWindow = popover.contentViewController?.view.window
        let targetWindow = popoverWindow ?? event.window
        let activeResponder = targetWindow?.firstResponder ?? NSApp.keyWindow?.firstResponder
        return KeyboardShortcutGuard.isTextInputActive(firstResponder: activeResponder)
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
        if store.isShowingSettings, !store.settingsSearchQuery.isEmpty {
            store.clearSettingsSearch()
            if KeyboardShortcutGuard.isTextInputActive(firstResponder: activeResponder) {
                targetWindow?.makeFirstResponder(nil)
            }
            return
        }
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
