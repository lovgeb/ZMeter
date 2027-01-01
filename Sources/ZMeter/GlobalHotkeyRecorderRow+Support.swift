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
        guard isCapturing, let hostingWindow, let notifyingWindow else { return false }
        return hostingWindow === notifyingWindow
    }
}

final class WeakWindowBox {
    weak var window: NSWindow?
}

struct HostingWindowAccessor: NSViewRepresentable {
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

extension GlobalHotkeyRecorderRow {
    var currentHotkey: GlobalHotkey? {
        switch slot {
        case .togglePopover:
            store.quotaSettings.globalHotkey
        case .cycleProvider:
            store.quotaSettings.cycleProviderHotkey
        }
    }

    var registrationState: GlobalHotkeyRegistrationState {
        switch slot {
        case .togglePopover:
            store.globalHotkeyState
        case .cycleProvider:
            store.cycleProviderHotkeyState
        }
    }

    var defaultHotkey: GlobalHotkey? {
        switch slot {
        case .togglePopover:
            .defaultToggle
        case .cycleProvider:
            nil
        }
    }

    var rowTitle: String {
        switch slot {
        case .togglePopover:
            L("Global Shortcut")
        case .cycleProvider:
            L("Cycle Provider")
        }
    }

    var rowSubtitle: String {
        switch slot {
        case .togglePopover:
            L("Toggle popover from anywhere")
        case .cycleProvider:
            L("Switch menu bar provider without activating app")
        }
    }

    func commitHotkey(_ hotkey: GlobalHotkey?) {
        switch slot {
        case .togglePopover:
            store.setGlobalHotkey(hotkey)
        case .cycleProvider:
            store.setCycleProviderHotkey(hotkey)
        }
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
