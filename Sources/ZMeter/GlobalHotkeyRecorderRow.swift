import AppKit
import SwiftUI
import ZMeterCore

/// Inline settings row for recording, displaying, resetting, and clearing a global Carbon hotkey.
struct GlobalHotkeyRecorderRow: View {
    enum Slot: Equatable {
        case togglePopover
        case cycleProvider
    }

    var slot: Slot = .togglePopover

    @EnvironmentObject var store: Store
    @EnvironmentObject var settingsStore: SettingsStore
    @EnvironmentObject var quotaStore: QuotaStore
    @ObservedObject private var layoutResolver = KeyboardLayoutResolver.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isCapturing = false
    @State private var validationError: GlobalHotkey.ValidationError?
    @State private var keyMonitor: Any?
    @State private var hostingWindowBox = WeakWindowBox()

    private static let escapeKeyCode: UInt16 = 0x35
    private static let deleteKeyCode: UInt16 = 0x33
    private static let forwardDeleteKeyCode: UInt16 = 0x75

    var body: some View {
        let hotkey = currentHotkey
        let conflictHotkey = registrationState.conflictHotkey
        let isOtherRowCapturing = store.isRecordingGlobalHotkey && !isCapturing

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(rowTitle)
                        .font(ZType.rowTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(rowSubtitle)
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                HStack(spacing: 5) {
                    recorderPillButton(
                        hotkey: hotkey,
                        hasConflict: conflictHotkey != nil,
                        isDisabled: isOtherRowCapturing
                    )
                    if isCapturing || hotkey != nil {
                        clearOrCancelButton()
                    }
                    if !isCapturing, let defaultHotkey, hotkey != defaultHotkey {
                        resetToDefaultButton(defaultHotkey: defaultHotkey)
                    }
                }
                .fixedSize()
            }
            .hoverRowHighlight()

            inlineFeedbackView()
        }
        .background {
            HostingWindowAccessor { window in
                hostingWindowBox.window = window
            }
        }
        .animation(ZMotion.state(reduceMotion: reduceMotion), value: isCapturing)
        .animation(ZMotion.state(reduceMotion: reduceMotion), value: validationError)
        .animation(ZMotion.state(reduceMotion: reduceMotion), value: registrationState)
        .onDisappear {
            stopCapture()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            handleWindowTeardownNotification(notification)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
            handleWindowTeardownNotification(notification)
        }
    }

    @ViewBuilder
    private func inlineFeedbackView() -> some View {
        if isCapturing, let validationError, let message = validationMessage(for: validationError) {
            feedbackStrip(
                message: message,
                tint: ZColor.warning(for: colorScheme)
            )
            .transition(ZMotion.shouldReduce(reduceMotion) ? .identity : .opacity)
        } else if case let .conflict(rejected, retained, _) = registrationState {
            let rejectedLabel = layoutResolver.displayString(for: rejected)
            let message = if let retained {
                String(
                    format: L("Shortcut %@ unavailable — kept %@"),
                    rejectedLabel,
                    layoutResolver.displayString(for: retained)
                )
            } else {
                String(
                    format: L("Shortcut %@ unavailable — already used by another app"),
                    rejectedLabel
                )
            }
            let layoutCaption = layoutResolver.currentLayoutName.map {
                String(format: L("Layout: %@"), $0)
            }
            feedbackStrip(
                message: message,
                trailingCaption: layoutCaption,
                tint: ZColor.warning(for: colorScheme)
            )
            .transition(ZMotion.shouldReduce(reduceMotion) ? .identity : .opacity)
        }
    }

    private func validationMessage(for error: GlobalHotkey.ValidationError) -> String? {
        switch error {
        case .missingPrimaryModifier:
            L("Include ⌘, ⌥, or ⌃ (⇧ alone is not allowed)")
        case .unsupportedKeyCode:
            L("This key isn't supported for global shortcuts")
        case .modifierOnlyKey:
            nil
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

    private func recorderPillButton(
        hotkey: GlobalHotkey?,
        hasConflict: Bool,
        isDisabled: Bool
    ) -> some View {
        let labelText: String = if isCapturing {
            L("Press shortcut…")
        } else if let hotkey {
            layoutResolver.displayString(for: hotkey)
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
        .disabled(isDisabled)
        .opacity(isDisabled ? ZChromeInteraction.disabledOpacity : 1.0)
        .accessibilityLabel(rowTitle)
        .accessibilityValue(labelText)
    }

    private func clearOrCancelButton() -> some View {
        let actionLabel = isCapturing ? L("Cancel shortcut recording") : L("Clear shortcut")
        return Button {
            if isCapturing {
                stopCapture()
            } else {
                commitHotkey(nil)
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

    private func resetToDefaultButton(defaultHotkey: GlobalHotkey) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Button {
            commitHotkey(defaultHotkey)
        } label: {
            Text(L("Reset to Default"))
                .font(ZType.microMedium)
                .foregroundStyle(.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.04),
                    in: shape
                )
                .overlay {
                    shape.strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.14),
                        lineWidth: 0.85
                    )
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L("Reset to Default"))
    }
}

private extension GlobalHotkeyRecorderRow {
    func feedbackStrip(
        message: String,
        trailingCaption: String? = nil,
        tint: Color
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(message)
                .font(ZType.micro)
                .foregroundStyle(tint)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let trailingCaption {
                Text(trailingCaption)
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(tint.opacity(colorScheme == .dark ? 0.12 : 0.08), in: shape)
        .overlay {
            shape.strokeBorder(tint.opacity(colorScheme == .dark ? 0.28 : 0.22), lineWidth: 0.5)
        }
    }

    func handleWindowTeardownNotification(_ notification: Notification) {
        let shouldCancel = GlobalHotkeyCaptureWindowPolicy.shouldCancelCapture(
            isCapturing: isCapturing,
            hostingWindow: hostingWindowBox.window,
            notifyingWindow: notification.object as? NSWindow
        )
        if shouldCancel {
            stopCapture()
        }
    }

    func startCapture() {
        guard !isCapturing, !store.isRecordingGlobalHotkey else { return }
        isCapturing = true
        validationError = nil
        store.setGlobalHotkeyCaptureActive(true)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            MainActor.assumeIsolated {
                handleCapturedKeyEvent(event)
            }
        }
    }

    func stopCapture(resumeHotkey: Bool = true) {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        let wasCapturing = isCapturing
        if isCapturing {
            isCapturing = false
        }
        validationError = nil
        if wasCapturing {
            store.setGlobalHotkeyCaptureActive(false, resumeHotkey: resumeHotkey)
        }
    }

    func handleCapturedKeyEvent(_ event: NSEvent) -> NSEvent? {
        let modifiers = GlobalHotkeyManager.carbonModifiers(from: event.modifierFlags)
        if modifiers == 0 {
            if event.keyCode == Self.escapeKeyCode {
                stopCapture()
                return nil
            }
            if event.keyCode == Self.deleteKeyCode || event.keyCode == Self.forwardDeleteKeyCode {
                stopCapture(resumeHotkey: false)
                commitHotkey(nil)
                return nil
            }
        }

        let candidate = GlobalHotkey(keyCode: UInt32(event.keyCode), carbonModifiers: modifiers)
        if let error = candidate.validationError {
            if error != .modifierOnlyKey {
                validationError = error
            }
            return nil
        }

        stopCapture(resumeHotkey: false)
        commitHotkey(candidate)
        return nil
    }
}
