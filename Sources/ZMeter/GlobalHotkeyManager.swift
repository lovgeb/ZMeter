import AppKit
import Carbon.HIToolbox
import ZMeterCore

/// Registration status for the Carbon global popover toggle hotkey.
enum GlobalHotkeyRegistrationState: Equatable, Sendable {
    case disabled
    case registered(GlobalHotkey)
    case conflict(rejected: GlobalHotkey, retained: GlobalHotkey?, status: OSStatus)

    var conflictHotkey: GlobalHotkey? {
        if case let .conflict(rejected, _, _) = self {
            return rejected
        }
        return nil
    }
}

/// Thin abstraction over Carbon `RegisterEventHotKey` / `InstallEventHandler`
/// so hotkey registration, pausing, conflicts, and teardown are unit-testable.
protocol CarbonHotKeyRegistering: AnyObject {
    func register(
        hotkey: GlobalHotkey,
        signature: OSType,
        hotKeyID: UInt32,
        handler: @escaping @MainActor () -> Void
    ) -> OSStatus
    func unregister()
}

/// Carbon `HIToolbox` hotkey registrar requiring no Accessibility permissions.
final class SystemCarbonHotKeyRegistrar: CarbonHotKeyRegistering {
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var currentSignature: OSType = 0
    private var currentHotKeyID: UInt32 = 0
    private var handler: (@MainActor () -> Void)?

    deinit {
        unregister()
        if let handlerRef = eventHandlerRef {
            RemoveEventHandler(handlerRef)
            eventHandlerRef = nil
        }
    }

    func register(
        hotkey: GlobalHotkey,
        signature: OSType,
        hotKeyID: UInt32,
        handler: @escaping @MainActor () -> Void
    ) -> OSStatus {
        unregister()

        let installStatus = ensureEventHandlerInstalled()
        guard installStatus == noErr else { return installStatus }

        currentSignature = signature
        currentHotKeyID = hotKeyID
        self.handler = handler

        var eventHotKeyID = EventHotKeyID(signature: signature, id: hotKeyID)
        var newRef: EventHotKeyRef?
        let status = RegisterEventHotKey(
            hotkey.keyCode,
            hotkey.carbonModifiers,
            eventHotKeyID,
            GetApplicationEventTarget(),
            0,
            &newRef
        )
        if status == noErr {
            hotKeyRef = newRef
        } else {
            self.handler = nil
        }
        return status
    }

    func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        handler = nil
    }

    private func ensureEventHandlerInstalled() -> OSStatus {
        guard eventHandlerRef == nil else { return noErr }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let callback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            let registrar = Unmanaged<SystemCarbonHotKeyRegistrar>.fromOpaque(userData).takeUnretainedValue()
            return registrar.handleCarbonEvent(event)
        }
        return InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventType,
            userData,
            &eventHandlerRef
        )
    }

    private func handleCarbonEvent(_ event: EventRef) -> OSStatus {
        var incomingID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &incomingID
        )
        let isMatchingHotKey = status == noErr
            && incomingID.signature == currentSignature
            && incomingID.id == currentHotKeyID
        guard isMatchingHotKey else {
            return OSStatus(eventNotHandledErr)
        }
        let callback = handler
        Task { @MainActor in
            callback?()
        }
        return noErr
    }
}

/// Manages the lifecycle of ZMeter's global popover toggle hotkey, including
/// temporary pausing while the user is recording a new shortcut in Settings.
@MainActor
final class GlobalHotkeyManager {
    /// Four-character signature `"ZMTR"` identifying ZMeter Carbon hotkeys.
    static let defaultSignature: OSType = 0x5A4D_5452
    static let togglePopoverHotKeyID: UInt32 = 1
    static let cycleProviderHotKeyID: UInt32 = 2
    static let conflictStatus = OSStatus(eventHotKeyExistsErr)

    private let registrar: CarbonHotKeyRegistering
    private let signature: OSType
    private let hotKeyID: UInt32

    private(set) var activeHotkey: GlobalHotkey?
    private(set) var isPaused = false
    private(set) var state: GlobalHotkeyRegistrationState = .disabled

    var onTrigger: (@MainActor () -> Void)?
    var onStateChange: (@MainActor (GlobalHotkeyRegistrationState) -> Void)?

    init(
        registrar: CarbonHotKeyRegistering = SystemCarbonHotKeyRegistrar(),
        signature: OSType = GlobalHotkeyManager.defaultSignature,
        hotKeyID: UInt32 = GlobalHotkeyManager.togglePopoverHotKeyID
    ) {
        self.registrar = registrar
        self.signature = signature
        self.hotKeyID = hotKeyID
    }

    @discardableResult
    func update(hotkey: GlobalHotkey?, resumeIfPaused: Bool = false) -> Bool {
        let sanitized: GlobalHotkey?
        if let hotkey {
            guard let valid = hotkey.sanitized else {
                return false
            }
            sanitized = valid
        } else {
            sanitized = nil
        }

        if resumeIfPaused {
            isPaused = false
        }

        guard !isPaused else {
            activeHotkey = sanitized
            registrar.unregister()
            if activeHotkey == nil {
                publishState(.disabled)
            }
            return true
        }
        return applyTransactionalRegistration(candidate: sanitized)
    }

    func pause() {
        guard !isPaused else { return }
        isPaused = true
        registrar.unregister()
    }

    func resume() {
        guard isPaused else { return }
        isPaused = false
        applyRegistration()
    }

    func unregister() {
        activeHotkey = nil
        isPaused = false
        registrar.unregister()
        publishState(.disabled)
    }

    func reportConflict(rejected: GlobalHotkey, status: OSStatus = OSStatus(eventHotKeyExistsErr)) {
        publishState(.conflict(rejected: rejected, retained: activeHotkey, status: status))
    }

    private func applyTransactionalRegistration(candidate: GlobalHotkey?) -> Bool {
        let previousHotkey = activeHotkey?.sanitized
        registrar.unregister()

        guard let hotkey = candidate else {
            activeHotkey = nil
            publishState(.disabled)
            return true
        }

        let status = register(hotkey)
        if status == noErr {
            activeHotkey = hotkey
            publishState(.registered(hotkey))
            return true
        }

        var retained: GlobalHotkey?
        if let previousHotkey {
            let rollbackStatus = register(previousHotkey)
            if rollbackStatus == noErr {
                retained = previousHotkey
            }
        }
        activeHotkey = retained
        publishState(.conflict(rejected: hotkey, retained: retained, status: status))
        return false
    }

    private func applyRegistration() {
        registrar.unregister()
        guard let hotkey = activeHotkey?.sanitized else {
            activeHotkey = nil
            publishState(.disabled)
            return
        }
        let status = register(hotkey)
        if status == noErr {
            publishState(.registered(hotkey))
        } else {
            publishState(.conflict(rejected: hotkey, retained: nil, status: status))
        }
    }

    private func register(_ hotkey: GlobalHotkey) -> OSStatus {
        registrar.register(
            hotkey: hotkey,
            signature: signature,
            hotKeyID: hotKeyID
        ) { [weak self] in
            self?.onTrigger?()
        }
    }

    private func publishState(_ next: GlobalHotkeyRegistrationState) {
        guard next != state else { return }
        state = next
        onStateChange?(next)
    }

    /// Converts AppKit `NSEvent.ModifierFlags` to a Carbon modifier mask.
    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.command) {
            mask |= GlobalHotkey.commandModifier
        }
        if flags.contains(.shift) {
            mask |= GlobalHotkey.shiftModifier
        }
        if flags.contains(.option) {
            mask |= GlobalHotkey.optionModifier
        }
        if flags.contains(.control) {
            mask |= GlobalHotkey.controlModifier
        }
        return mask
    }
}

/// Guards popover keyboard shortcuts when an AppKit text field or editor has focus.
@MainActor
enum KeyboardShortcutGuard {
    static func isTextInputActive(firstResponder: NSResponder? = NSApp.keyWindow?.firstResponder) -> Bool {
        guard let responder = firstResponder else { return false }
        return responder is NSTextView || responder is NSTextField
    }
}
