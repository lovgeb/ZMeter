import Foundation

/// Persisted global keyboard shortcut backed by Carbon virtual key codes and modifier masks.
public struct GlobalHotkey: Codable, Equatable, Hashable, Sendable {
    /// Carbon modifier bitmasks from `Carbon.HIToolbox` (`cmdKey`, `shiftKey`, `optionKey`, `controlKey`).
    public static let commandModifier: UInt32 = 1 << 8
    public static let shiftModifier: UInt32 = 1 << 9
    public static let optionModifier: UInt32 = 1 << 11
    public static let controlModifier: UInt32 = 1 << 12
    /// Primary modifiers that may anchor a global hotkey (`⌘`, `⌥`, or `⌃`).
    /// Shift alone is excluded so global hotkeys cannot hijack uppercase typing.
    public static let primaryModifiersMask: UInt32 =
        commandModifier | optionModifier | controlModifier
    public static let supportedModifiersMask: UInt32 =
        primaryModifiersMask | shiftModifier

    /// Typed validation errors explaining why a candidate `GlobalHotkey` cannot be registered.
    public enum ValidationError: Error, Equatable, Hashable, Sendable {
        case modifierOnlyKey
        case missingPrimaryModifier
        case unsupportedKeyCode
    }

    /// `kVK_ANSI_Z` virtual key code on macOS.
    public static let defaultKeyCode: UInt32 = 0x06

    /// Default global shortcut: `⌃⌥Z` (Control+Option+Z).
    public static let defaultToggle = GlobalHotkey(
        keyCode: defaultKeyCode,
        carbonModifiers: controlModifier | optionModifier
    )

    /// Virtual key codes representing standalone modifier keys that cannot be the primary key.
    public static let modifierKeyCodes: Set<UInt32> = [
        0x36, // Right Command
        0x37, // Left Command
        0x38, // Left Shift
        0x39, // Caps Lock
        0x3A, // Left Option
        0x3B, // Left Control
        0x3C, // Right Shift
        0x3D, // Right Option
        0x3E, // Right Control
        0x3F // Function (Fn)
    ]

    /// Printable alphanumeric, punctuation, and ISO section virtual key codes whose
    /// visible keycap depends on the active macOS keyboard layout.
    public static let layoutDependentKeyCodes: Set<UInt32> = [
        0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09,
        0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x10, 0x11, 0x12, 0x13,
        0x14, 0x15, 0x16, 0x17, 0x18, 0x19, 0x1A, 0x1B, 0x1C, 0x1D,
        0x1E, 0x1F, 0x20, 0x21, 0x22, 0x23, 0x25, 0x26, 0x27, 0x28,
        0x29, 0x2A, 0x2B, 0x2C, 0x2D, 0x2E, 0x2F, 0x32
    ]

    public let keyCode: UInt32
    public let carbonModifiers: UInt32

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers & Self.supportedModifiersMask
    }

    /// True when at least one primary modifier (Command, Option, or Control) is present.
    /// Shift is only allowed alongside a primary modifier.
    public var hasRequiredModifier: Bool {
        (carbonModifiers & Self.primaryModifiersMask) != 0
    }

    /// First validation failure for this candidate shortcut, or `nil` when valid.
    public var validationError: ValidationError? {
        if Self.modifierKeyCodes.contains(keyCode) {
            return .modifierOnlyKey
        }
        if !hasRequiredModifier {
            return .missingPrimaryModifier
        }
        if Self.keyLabel(for: keyCode) == nil {
            return .unsupportedKeyCode
        }
        return nil
    }

    /// True when the shortcut has a valid non-modifier key and at least one primary modifier.
    public var isValid: Bool {
        validationError == nil
    }

    /// Returns a normalized shortcut when valid, or `nil` if invalid.
    public var sanitized: GlobalHotkey? {
        let normalized = GlobalHotkey(
            keyCode: keyCode,
            carbonModifiers: carbonModifiers & Self.supportedModifiersMask
        )
        return normalized.isValid ? normalized : nil
    }

    /// Ordered macOS modifier glyph tokens (`⌃`, `⌥`, `⇧`, `⌘`).
    public var modifierSymbols: [String] {
        var symbols: [String] = []
        if (carbonModifiers & Self.controlModifier) != 0 {
            symbols.append("⌃")
        }
        if (carbonModifiers & Self.optionModifier) != 0 {
            symbols.append("⌥")
        }
        if (carbonModifiers & Self.shiftModifier) != 0 {
            symbols.append("⇧")
        }
        if (carbonModifiers & Self.commandModifier) != 0 {
            symbols.append("⌘")
        }
        return symbols
    }

    /// Compact keycap representation using the static fallback table (for example `⌃⌥Z`).
    public var displayString: String {
        displayString { _ in nil }
    }

    /// Compact keycap representation using a layout-aware key label resolver with fallback
    /// to the static US ANSI/ISO/numpad keycap table.
    public func displayString(keyLabelResolver: (UInt32) -> String?) -> String {
        let key = keyLabelResolver(keyCode) ?? Self.keyLabel(for: keyCode) ?? "Key \(keyCode)"
        return modifierSymbols.joined() + key
    }

    /// Human-readable fallback keycap label for a macOS virtual key code.
    public static func keyLabel(for keyCode: UInt32) -> String? {
        keyCodeLabels[keyCode]
    }

    private static let keyCodeLabels: [UInt32: String] = [
        // ANSI alphanumeric & punctuation
        0x00: "A", 0x01: "S", 0x02: "D", 0x03: "F", 0x04: "H", 0x05: "G",
        0x06: "Z", 0x07: "X", 0x08: "C", 0x09: "V", 0x0B: "B", 0x0C: "Q",
        0x0D: "W", 0x0E: "E", 0x0F: "R", 0x10: "Y", 0x11: "T", 0x12: "1",
        0x13: "2", 0x14: "3", 0x15: "4", 0x16: "6", 0x17: "5", 0x18: "=",
        0x19: "9", 0x1A: "7", 0x1B: "-", 0x1C: "8", 0x1D: "0", 0x1E: "]",
        0x1F: "O", 0x20: "U", 0x21: "[", 0x22: "I", 0x23: "P", 0x24: "↩",
        0x25: "L", 0x26: "J", 0x27: "'", 0x28: "K", 0x29: ";", 0x2A: "\\",
        0x2B: ",", 0x2C: "/", 0x2D: "N", 0x2E: "M", 0x2F: ".", 0x30: "⇥",
        0x31: "Space", 0x32: "`", 0x33: "⌫", 0x35: "⎋",
        // ISO & JIS extra keys
        0x0A: "§", 0x5D: "¥", 0x5E: "_", 0x5F: "Num,", 0x66: "Eisu", 0x68: "Kana",
        // Numpad keys
        0x41: "Num.", 0x43: "Num*", 0x45: "Num+", 0x47: "⌧", 0x4B: "Num/",
        0x4C: "⌤", 0x4E: "Num-", 0x51: "Num=", 0x52: "Num0", 0x53: "Num1",
        0x54: "Num2", 0x55: "Num3", 0x56: "Num4", 0x57: "Num5", 0x58: "Num6",
        0x59: "Num7", 0x5B: "Num8", 0x5C: "Num9",
        // Function keys F1-F20 & navigation
        0x40: "F17", 0x4F: "F18", 0x50: "F19", 0x5A: "F20",
        0x60: "F5", 0x61: "F6", 0x62: "F7", 0x63: "F3", 0x64: "F8", 0x65: "F9",
        0x67: "F11", 0x69: "F13", 0x6A: "F16", 0x6B: "F14", 0x6D: "F10",
        0x6F: "F12", 0x71: "F15", 0x72: "Help", 0x73: "↖", 0x74: "⇞",
        0x75: "⌦", 0x76: "F4", 0x77: "↘", 0x78: "F2", 0x79: "⇟", 0x7A: "F1",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑"
    ]
}
