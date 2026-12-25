import Carbon.HIToolbox
import Combine
import Foundation
import ZMeterCore

/// Snapshot of the active macOS keyboard layout data and localized name.
struct KeyboardLayoutSnapshot: Equatable, Sendable {
    let layoutData: Data?
    let localizedName: String?
    let keyboardType: UInt32
}

private final class NotificationObserverToken: @unchecked Sendable {
    private let center: NotificationCenter
    private let token: NSObjectProtocol

    init(center: NotificationCenter, token: NSObjectProtocol) {
        self.center = center
        self.token = token
    }

    deinit {
        center.removeObserver(token)
    }
}

/// Resolves macOS virtual key codes to keycap glyphs for the active keyboard input source
/// using Carbon TIS + `UCKeyTranslate`, falling back to `ZMeterCore` static labels when
/// translation does not produce a printable character.
@MainActor
final class KeyboardLayoutResolver: ObservableObject {
    static let shared = KeyboardLayoutResolver()

    static let inputSourceChangedNotification = Notification.Name(
        kTISNotifySelectedKeyboardInputSourceChanged as String
    )

    @Published private(set) var layoutRevision = 0
    @Published private(set) var currentLayoutName: String?

    private var cachedSnapshot: KeyboardLayoutSnapshot
    private let snapshotProvider: () -> KeyboardLayoutSnapshot
    private let keyTranslator: (UInt32, KeyboardLayoutSnapshot) -> String?
    private var observerToken: NotificationObserverToken?

    init(
        notificationCenter: NotificationCenter = DistributedNotificationCenter.default(),
        snapshotProvider: @escaping () -> KeyboardLayoutSnapshot = KeyboardLayoutResolver.loadSystemSnapshot,
        keyTranslator: @escaping (UInt32, KeyboardLayoutSnapshot) -> String? = KeyboardLayoutResolver.translateSnapshot
    ) {
        self.snapshotProvider = snapshotProvider
        self.keyTranslator = keyTranslator
        let initial = snapshotProvider()
        cachedSnapshot = initial
        currentLayoutName = initial.localizedName

        let token = notificationCenter.addObserver(
            forName: Self.inputSourceChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
        observerToken = NotificationObserverToken(center: notificationCenter, token: token)
    }

    /// Reloads the active keyboard layout snapshot and publishes a new layout revision.
    func refresh() {
        let next = snapshotProvider()
        cachedSnapshot = next
        currentLayoutName = next.localizedName
        layoutRevision &+= 1
    }

    /// Returns the layout-aware keycap label for a virtual key code, falling back to
    /// `GlobalHotkey.keyLabel(for:)` for non-printable, numpad, function, or untranslatable keys.
    func keyLabel(for keyCode: UInt32) -> String? {
        guard GlobalHotkey.layoutDependentKeyCodes.contains(keyCode) else {
            return GlobalHotkey.keyLabel(for: keyCode)
        }
        if let translated = keyTranslator(keyCode, cachedSnapshot), !translated.isEmpty {
            return translated
        }
        return GlobalHotkey.keyLabel(for: keyCode)
    }

    /// Formats a `GlobalHotkey` using the active keyboard layout with static fallback.
    func displayString(for hotkey: GlobalHotkey) -> String {
        hotkey.displayString { keyCode in
            keyLabel(for: keyCode)
        }
    }

    /// Reads the current macOS keyboard layout (`UCKeyboardLayout` bytes and localized name)
    /// from Carbon Text Input Sources, falling back to the ASCII-capable layout for IMEs.
    static func loadSystemSnapshot() -> KeyboardLayoutSnapshot {
        let keyboardType = UInt32(LMGetKbdType())
        let primarySource = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
        let fallbackSource = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue()

        let layoutData = primarySource.flatMap(extractLayoutData)
            ?? fallbackSource.flatMap(extractLayoutData)
        let localizedName = primarySource.flatMap(extractLocalizedName)
            ?? fallbackSource.flatMap(extractLocalizedName)

        return KeyboardLayoutSnapshot(
            layoutData: layoutData,
            localizedName: localizedName,
            keyboardType: keyboardType
        )
    }

    static func translateSnapshot(keyCode: UInt32, snapshot: KeyboardLayoutSnapshot) -> String? {
        guard let layoutData = snapshot.layoutData else { return nil }
        return translate(
            keyCode: keyCode,
            layoutData: layoutData,
            keyboardType: snapshot.keyboardType
        )
    }

    /// Translates a virtual key code against a raw `UCKeyboardLayout` buffer via `UCKeyTranslate`.
    static func translate(
        keyCode: UInt32,
        layoutData: Data,
        keyboardType: UInt32 = UInt32(LMGetKbdType())
    ) -> String? {
        guard keyCode <= UInt32(UInt16.max) else { return nil }
        return layoutData.withUnsafeBytes { rawBuffer -> String? in
            let minimumSize = MemoryLayout<UCKeyboardLayout>.size
            guard rawBuffer.count >= minimumSize, let baseAddress = rawBuffer.baseAddress else { return nil }
            let layoutPtr = baseAddress.assumingMemoryBound(to: UCKeyboardLayout.self)
            var deadKeyState: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var actualLength = 0
            let status = UCKeyTranslate(
                layoutPtr,
                UInt16(keyCode),
                UInt16(kUCKeyActionDisplay),
                0,
                keyboardType,
                OptionBits(kUCKeyTranslateNoDeadKeysMask),
                &deadKeyState,
                chars.count,
                &actualLength,
                &chars
            )
            guard status == noErr, actualLength > 0 else { return nil }
            let translated = String(utf16CodeUnits: chars, count: actualLength)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !translated.isEmpty else { return nil }
            let hasControlCharacter = translated.unicodeScalars.contains {
                CharacterSet.controlCharacters.contains($0)
            }
            guard !hasControlCharacter else { return nil }
            return translated.localizedUppercase
        }
    }

    private static func extractLayoutData(from source: TISInputSource) -> Data? {
        guard let rawProperty = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        return Unmanaged<CFData>.fromOpaque(rawProperty).takeUnretainedValue() as Data
    }

    private static func extractLocalizedName(from source: TISInputSource) -> String? {
        guard let rawProperty = TISGetInputSourceProperty(source, kTISPropertyLocalizedName) else {
            return nil
        }
        let name = (Unmanaged<CFString>.fromOpaque(rawProperty).takeUnretainedValue() as String)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}
