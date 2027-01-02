import Foundation

/// Supported `.lproj` language codes bundled with ZMeter and ZMeterWidget.
public enum AppLanguageCode: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    // swiftlint:disable identifier_name
    case en
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case ja
    case ko
    case de
    case fr
    case es
    // swiftlint:enable identifier_name

    public var id: String { rawValue }

    /// Fixed native language name so users can always recognize their language.
    public var nativeName: String {
        switch self {
        case .en:
            "English"
        case .zhHans:
            "简体中文"
        case .zhHant:
            "繁體中文"
        case .ja:
            "日本語"
        case .ko:
            "한국어"
        case .de:
            "Deutsch"
        case .fr:
            "Français"
        case .es:
            "Español"
        }
    }

    /// Canonical Foundation locale identifier for date, number, and plural formatting.
    public var defaultLocaleIdentifier: String {
        switch self {
        case .en:
            "en_US"
        case .zhHans:
            "zh_Hans_CN"
        case .zhHant:
            "zh_Hant_TW"
        case .ja:
            "ja_JP"
        case .ko:
            "ko_KR"
        case .de:
            "de_DE"
        case .fr:
            "fr_FR"
        case .es:
            "es_ES"
        }
    }

    /// Primary ISO 639-1 language code used for regional locale preservation.
    public var baseLanguageCode: String {
        switch self {
        case .en:
            "en"
        case .zhHans, .zhHant:
            "zh"
        case .ja:
            "ja"
        case .ko:
            "ko"
        case .de:
            "de"
        case .fr:
            "fr"
        case .es:
            "es"
        }
    }

    /// True for East Asian scripts whose square glyphs should not use Latin uppercase tracking.
    public var isCJK: Bool {
        switch self {
        case .zhHans, .zhHant, .ja, .ko:
            true
        case .en, .de, .fr, .es:
            false
        }
    }

    /// True for Simplified or Traditional Chinese locales.
    public var isChinese: Bool {
        self == .zhHans || self == .zhHant
    }

    public var preference: AppLanguagePreference {
        switch self {
        case .en:
            .english
        case .zhHans:
            .simplifiedChinese
        case .zhHant:
            .traditionalChinese
        case .ja:
            .japanese
        case .ko:
            .korean
        case .de:
            .german
        case .fr:
            .french
        case .es:
            .spanish
        }
    }

    /// Resolves a BCP-47 language tag or locale identifier (such as `"zh-Hant-TW"`, `"ja_JP"`, `"de"`)
    /// into a supported `AppLanguageCode`, or `nil` if unsupported.
    public static func resolve(from rawIdentifier: String) -> AppLanguageCode? {
        let normalized = rawIdentifier
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
        guard !normalized.isEmpty else { return nil }

        if normalized == "zh-hant"
            || normalized.hasPrefix("zh-hant-")
            || normalized == "zh-tw"
            || normalized.hasPrefix("zh-tw-")
            || normalized == "zh-hk"
            || normalized.hasPrefix("zh-hk-")
            || normalized == "zh-mo"
            || normalized.hasPrefix("zh-mo-")
        {
            return .zhHant
        }
        if normalized == "zh" || normalized.hasPrefix("zh-") {
            return .zhHans
        }
        if normalized == "en" || normalized.hasPrefix("en-") {
            return .en
        }
        if normalized == "ja" || normalized.hasPrefix("ja-") {
            return .ja
        }
        if normalized == "ko" || normalized.hasPrefix("ko-") {
            return .ko
        }
        if normalized == "de" || normalized.hasPrefix("de-") {
            return .de
        }
        if normalized == "fr" || normalized.hasPrefix("fr-") {
            return .fr
        }
        if normalized == "es" || normalized.hasPrefix("es-") {
            return .es
        }
        return nil
    }

    /// Resolves the best matching supported locale from `Locale.preferredLanguages`,
    /// falling back to `.en` when none match.
    public static func resolveBestMatch(from preferredLanguages: [String]) -> AppLanguageCode {
        for identifier in preferredLanguages {
            if let resolved = resolve(from: identifier) {
                return resolved
            }
        }
        return .en
    }
}

/// User-configured interface language preference persisted in `QuotaDisplaySettings`.
public enum AppLanguagePreference: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case system
    case english
    case simplifiedChinese
    case traditionalChinese
    case japanese
    case korean
    case german
    case french
    case spanish

    public var id: String { rawValue }

    /// All eight explicit language options in display order.
    public static var explicitLanguages: [AppLanguagePreference] {
        [
            .english,
            .simplifiedChinese,
            .traditionalChinese,
            .japanese,
            .korean,
            .german,
            .french,
            .spanish
        ]
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        if let exact = AppLanguagePreference(rawValue: raw) {
            self = exact
            return
        }
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.lowercased() == "system" {
            self = .system
            return
        }
        if let code = AppLanguageCode.resolve(from: normalized) {
            self = code.preference
            return
        }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "Unsupported AppLanguagePreference value: \(raw)"
        )
    }

    /// Explicit language code when the user selects a fixed language, or `nil` for `.system`.
    public var languageCode: AppLanguageCode? {
        switch self {
        case .system:
            nil
        case .english:
            .en
        case .simplifiedChinese:
            .zhHans
        case .traditionalChinese:
            .zhHant
        case .japanese:
            .ja
        case .korean:
            .ko
        case .german:
            .de
        case .french:
            .fr
        case .spanish:
            .es
        }
    }

    /// Fixed native language name for explicit locales, or `nil` for `.system`.
    public var nativeName: String? {
        languageCode?.nativeName
    }

    /// Canonical Foundation locale identifier for explicit locales, or `nil` for `.system`.
    public var localeIdentifier: String? {
        languageCode?.defaultLocaleIdentifier
    }

    /// Explicit Chinese override when the user selects a fixed language,
    /// or `nil` when following the system locale.
    public var prefersChineseOverride: Bool? {
        languageCode?.isChinese
    }

    /// Display label for the Settings language picker. Fixed languages use native names
    /// so users who switch to an unfamiliar language can always switch back.
    public func displayTitle(chinese: Bool = prefersChinese) -> String {
        if let nativeName {
            return nativeName
        }
        return L("System", chinese: chinese)
    }

    /// Display label localized for a specific `AppLanguageCode`.
    public func displayTitle(language: AppLanguageCode) -> String {
        if let nativeName {
            return nativeName
        }
        return L("System", language: language)
    }

    /// Menu option label for `.system` showing the detected macOS locale (e.g. `System (English — macOS)`).
    public static func systemOptionTitle(
        detectedLanguage: AppLanguageCode = AppLanguage.resolvedSystemLanguage(),
        displayLanguage: AppLanguageCode = AppLanguage.activeLanguage()
    ) -> String {
        let format = L("System (%@ — macOS)", language: displayLanguage)
        return String(format: format, detectedLanguage.nativeName)
    }
}
