import Foundation

/// User-configured interface language preference persisted in `QuotaDisplaySettings`.
public enum AppLanguagePreference: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case system
    case english
    case simplifiedChinese

    public var id: String { rawValue }

    /// Explicit language override when the user selects a fixed language,
    /// or `nil` when following the system locale.
    public var prefersChineseOverride: Bool? {
        switch self {
        case .system:
            nil
        case .english:
            false
        case .simplifiedChinese:
            true
        }
    }

    /// Display label for the Settings language picker. Fixed languages use native names
    /// so users who switch to an unfamiliar language can always switch back.
    public func displayTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .system:
            L("System", chinese: chinese)
        case .english:
            "English"
        case .simplifiedChinese:
            "简体中文"
        }
    }
}
