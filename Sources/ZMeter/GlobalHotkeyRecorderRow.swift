import AppKit
import SwiftUI
import ZMeterCore

/// Pure window-scoping policy determining whether a window close/resign-key notification
/// should cancel active global shortcut capture.
enum GlobalHotkeyCaptureWindowPolicy {
    static func shouldCancelCapture(
        isCapturing: Bool,
        hostingWindow: NSWindow?,
        notifyingWindow: NSWindow?
    ) -> Bool {
        guard isCapturing, let hostingWindow, let notifyingWindow else {
            return false
        }
        return hostingWindow === notifyingWindow
    }
}

private final class WeakWindowBox {
    weak var window: NSWindow?
}

private struct HostingWindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow?) -> Void

    func makeNSView(context _: Context) -> WindowObservingView {
        let view = WindowObservingView()
        view.onWindowChange = onResolve
        return view
    }

    func updateNSView(_ nsView: WindowObservingView, context _: Context) {
        nsView.onWindowChange = onResolve
        DispatchQueue.main.async {
            onResolve(nsView.window)
        }
    }

    final class WindowObservingView: NSView {
        var onWindowChange: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let currentWindow = window
            DispatchQueue.main.async { [weak self] in
                self?.onWindowChange?(currentWindow)
            }
        }
    }
}

/// Inline settings row for recording, displaying, resetting, and clearing the global Carbon hotkey.
struct GlobalHotkeyRecorderRow: View {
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
                    if !isCapturing, hotkey != GlobalHotkey.defaultToggle {
                        resetToDefaultButton()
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
        .animation(ZMotion.state(reduceMotion: reduceMotion), value: store.globalHotkeyState)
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
        } else if case let .conflict(rejected, retained, _) = store.globalHotkeyState {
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

    private func recorderPillButton(hotkey: GlobalHotkey?, hasConflict: Bool) -> some View {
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

    private func resetToDefaultButton() -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Button {
            store.setGlobalHotkey(.defaultToggle)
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

    private func feedbackStrip(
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
}

private extension GlobalHotkeyRecorderRow {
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
        guard !isCapturing else { return }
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
        if isCapturing {
            isCapturing = false
        }
        validationError = nil
        store.setGlobalHotkeyCaptureActive(false, resumeHotkey: resumeHotkey)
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
                store.setGlobalHotkey(nil)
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
        store.setGlobalHotkey(candidate)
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
