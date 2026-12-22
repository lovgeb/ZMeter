import AppKit
import SwiftUI
import ZMeterCore

/// Inline settings row for recording, displaying, and clearing the global Carbon hotkey.
struct GlobalHotkeyRecorderRow: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isCapturing = false
    @State private var showModifierHint = false
    @State private var keyMonitor: Any?

    private static let escapeKeyCode: UInt16 = 0x35
    private static let deleteKeyCode: UInt16 = 0x33
    private static let forwardDeleteKeyCode: UInt16 = 0x75

    var body: some View {
        let hotkey = store.quotaSettings.globalHotkey
        let conflictHotkey = store.globalHotkeyState.conflictHotkey

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(L("Global Shortcut"))
                        .font(ZType.rowTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(L("Toggle popover from anywhere"))
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                HStack(spacing: 5) {
                    recorderPillButton(hotkey: hotkey, hasConflict: conflictHotkey != nil)
                    if isCapturing || hotkey != nil {
                        clearOrCancelButton()
                    }
                }
                .fixedSize()
            }
            .hoverRowHighlight()

            if isCapturing, showModifierHint {
                feedbackStrip(
                    message: L("Include ⌘, ⌥, ⌃, or ⇧"),
                    tint: ZColor.warning(for: colorScheme)
                )
                .transition(ZMotion.shouldReduce(reduceMotion) ? .identity : .opacity)
            } else if conflictHotkey != nil {
                feedbackStrip(
                    message: L("Shortcut unavailable — already used by another app"),
                    tint: ZColor.warning(for: colorScheme)
                )
                .transition(ZMotion.shouldReduce(reduceMotion) ? .identity : .opacity)
            }
        }
        .animation(ZMotion.state(reduceMotion: reduceMotion), value: isCapturing)
        .animation(ZMotion.state(reduceMotion: reduceMotion), value: showModifierHint)
        .animation(ZMotion.state(reduceMotion: reduceMotion), value: store.globalHotkeyState)
        .onDisappear {
            stopCapture()
        }
        .onChange(of: store.isPopoverOpen) { isOpen in
            if !isOpen {
                stopCapture()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in
            stopCapture()
        }
    }

    private func recorderStrokeColor(hotkey: GlobalHotkey?, hasConflict: Bool) -> Color {
        if isCapturing {
            return Color.accentColor
        }
        if hasConflict {
            return ZColor.warning(for: colorScheme).opacity(0.8)
        }
        if hotkey != nil {
            return Color.accentColor.opacity(colorScheme == .dark ? 0.65 : 0.55)
        }
        return Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.14)
    }

    private func recorderPillButton(hotkey: GlobalHotkey?, hasConflict: Bool) -> some View {
        let labelText: String = if isCapturing {
            L("Press shortcut…")
        } else if let hotkey {
            hotkey.displayString
        } else {
            L("Record shortcut")
        }
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let strokeColor = recorderStrokeColor(hotkey: hotkey, hasConflict: hasConflict)
        let fillColor = if isCapturing {
            Color.accentColor.opacity(colorScheme == .dark ? 0.18 : 0.12)
        } else {
            Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05)
        }

        return Button {
            if isCapturing {
                stopCapture()
            } else {
                startCapture()
            }
        } label: {
            Text(labelText)
                .font(
                    hotkey != nil && !isCapturing
                        ? .system(size: 11, weight: .medium, design: .monospaced)
                        : ZType.microMedium
                )
                .foregroundStyle(
                    isCapturing
                        ? Color.accentColor
                        : (hotkey != nil ? Color.primary : Color.secondary)
                )
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(fillColor, in: shape)
                .overlay {
                    shape.strokeBorder(strokeColor, lineWidth: isCapturing ? 1.1 : 0.85)
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L("Global Shortcut"))
        .accessibilityValue(labelText)
    }

    private func clearOrCancelButton() -> some View {
        let actionLabel = isCapturing ? L("Cancel shortcut recording") : L("Clear shortcut")
        return Button {
            if isCapturing {
                stopCapture()
            } else {
                store.setGlobalHotkey(nil)
            }
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .background(
                    Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08),
                    in: Circle()
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(actionLabel)
        .accessibilityLabel(actionLabel)
    }

    private func feedbackStrip(message: String, tint: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(alignment: .top, spacing: 5) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(message)
                .font(ZType.micro)
                .foregroundStyle(tint)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(tint.opacity(colorScheme == .dark ? 0.12 : 0.08), in: shape)
        .overlay {
            shape.strokeBorder(tint.opacity(colorScheme == .dark ? 0.28 : 0.22), lineWidth: 0.5)
        }
    }

    private func startCapture() {
        guard !isCapturing else { return }
        isCapturing = true
        showModifierHint = false
        store.setGlobalHotkeyCaptureActive(true)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            MainActor.assumeIsolated {
                handleCapturedKeyEvent(event)
            }
        }
    }

    private func stopCapture() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if isCapturing {
            isCapturing = false
        }
        showModifierHint = false
        store.setGlobalHotkeyCaptureActive(false)
    }

    private func handleCapturedKeyEvent(_ event: NSEvent) -> NSEvent? {
        let modifiers = GlobalHotkeyManager.carbonModifiers(from: event.modifierFlags)
        if modifiers == 0 {
            if event.keyCode == Self.escapeKeyCode {
                stopCapture()
                return nil
            }
            if event.keyCode == Self.deleteKeyCode || event.keyCode == Self.forwardDeleteKeyCode {
                store.setGlobalHotkey(nil)
                stopCapture()
                return nil
            }
        }

        let keyCode = UInt32(event.keyCode)
        if GlobalHotkey.modifierKeyCodes.contains(keyCode) {
            return nil
        }

        let candidate = GlobalHotkey(keyCode: keyCode, carbonModifiers: modifiers)
        guard candidate.isValid else {
            showModifierHint = true
            return nil
        }

        store.setGlobalHotkey(candidate)
        stopCapture()
        return nil
    }
}

/// Zero-size hidden button that binds a popover keyboard shortcut without
/// intercepting mouse interactions on visible controls.
struct PopoverShortcutTrigger: View {
    let key: KeyEquivalent
    let modifiers: EventModifiers
    let isDisabled: Bool
    let action: () -> Void

    init(
        _ key: KeyEquivalent,
        modifiers: EventModifiers = .command,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.key = key
        self.modifiers = modifiers
        self.isDisabled = isDisabled
        self.action = action
    }

    var body: some View {
        Button("", action: action)
            .keyboardShortcut(key, modifiers: modifiers)
            .disabled(isDisabled)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
    }
}
