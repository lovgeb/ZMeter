import Foundation

/// Resolves active UI language dynamically from `ZMETER_LANG` override,
/// persisted `AppLanguagePreference`, or current `Locale.preferredLanguages`.
public enum AppLanguage {
    public static func activeLanguage() -> AppLanguageCode {
        AppLanguageCache.shared.activeLanguage()
    }

    public static func activeLanguage(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        preferredLanguages: [String] = Locale.preferredLanguages,
        preference: AppLanguagePreference = .system
    ) -> AppLanguageCode {
        if let override = AppLanguageCache.parseLanguageOverride(environment["ZMETER_LANG"]) {
            return override
        }
        if let userOverride = preference.languageCode {
            return userOverride
        }
        return AppLanguageCode.resolveBestMatch(from: preferredLanguages)
    }

    public static func resolvedSystemLanguage(
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> AppLanguageCode {
        AppLanguageCode.resolveBestMatch(from: preferredLanguages)
    }

    public static func isCJKScript() -> Bool {
        activeLanguage().isCJK
    }

    public static func currentLocale() -> Locale {
        Locale(identifier: activeLanguage().defaultLocaleIdentifier)
    }

    public static func prefersChinese() -> Bool {
        AppLanguageCache.shared.prefersChinese()
    }

    public static func prefersChinese(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        preferredLanguages: [String] = Locale.preferredLanguages,
        preference: AppLanguagePreference = .system
    ) -> Bool {
        activeLanguage(
            environment: environment,
            preferredLanguages: preferredLanguages,
            preference: preference
        ).isChinese
    }

    public static func setUserPreference(_ preference: AppLanguagePreference) {
        AppLanguageCache.shared.setUserPreference(preference)
    }

    public static var hasEnvironmentOverride: Bool {
        AppLanguageCache.hasEnvironmentOverride
    }

    public static func invalidateCache() {
        AppLanguageCache.shared.invalidate()
    }
}

/// Active Chinese preference shorthand preserved for backward compatibility.
public var prefersChinese: Bool {
    AppLanguage.prefersChinese()
}

/// Bundle-backed `.lproj` localization catalog supporting all eight bundled locales.
public enum LocalizationCatalog {
    private final class BundleToken {}

    private static let missingSentinel = "__ZMETER_MISSING_LOCALIZATION_KEY__"
    private static let bundleCacheLock = NSLock()
    private static var cachedBundles: [AppLanguageCode: Bundle] = [:]

    /// All supported locales bundled in `.lproj` catalogs.
    public static var supportedLanguages: [AppLanguageCode] {
        AppLanguageCode.allCases
    }

    /// Resolves the `.lproj` `Bundle` for `language` across SwiftPM, app bundle,
    /// widget extension bundle, and unit test targets.
    public static func bundle(for language: AppLanguageCode) -> Bundle? {
        bundleCacheLock.lock()
        if let cached = cachedBundles[language] {
            bundleCacheLock.unlock()
            return cached
        }
        bundleCacheLock.unlock()

        let resolved = locateLanguageBundle(for: language)
        if let resolved {
            bundleCacheLock.lock()
            cachedBundles[language] = resolved
            bundleCacheLock.unlock()
        }
        return resolved
    }

    /// Looks up `key` in `language`'s `.lproj` catalog, falling back to `en.lproj` and then `key`.
    public static func localizedString(forKey key: String, language: AppLanguageCode) -> String {
        if let bundle = bundle(for: language) {
            let localized = bundle.localizedString(forKey: key, value: missingSentinel, table: "Localizable")
            if localized != missingSentinel {
                return localized
            }
        }
        if language != .en, let englishBundle = bundle(for: .en) {
            let fallback = englishBundle.localizedString(forKey: key, value: missingSentinel, table: "Localizable")
            if fallback != missingSentinel {
                return fallback
            }
        }
        return key
    }

    /// Formats a pluralized string using CLDR rules from `Localizable.stringsdict`.
    public static func localizedPlural(
        forKey key: String,
        count: Int,
        language: AppLanguageCode = AppLanguage.activeLanguage()
    ) -> String {
        let format = localizedString(forKey: key, language: language)
        let locale = Locale(identifier: language.defaultLocaleIdentifier)
        return String(format: format, locale: locale, count)
    }

    /// Loads the raw `Localizable.strings` dictionary for `language` (for parity and glossary tests).
    public static func stringsTable(for language: AppLanguageCode) -> [String: String] {
        guard let bundle = bundle(for: language),
              let url = bundle.url(forResource: "Localizable", withExtension: "strings"),
              let dict = NSDictionary(contentsOf: url) as? [String: String]
        else {
            return [:]
        }
        return dict
    }

    /// Exposes Simplified Chinese translations for verification and glossary consistency checks.
    public static var chineseTranslations: [String: String] {
        stringsTable(for: .zhHans)
    }

    private static func locateLanguageBundle(for language: AppLanguageCode) -> Bundle? {
        let code = language.rawValue

        #if SWIFT_PACKAGE
            if let path = Bundle.module.path(forResource: code, ofType: "lproj"),
               let bundle = Bundle(path: path)
            {
                return bundle
            }
        #endif

        // Widget extension embeds core `.lproj` catalogs under `Resources/<locale>.lproj`
        // to avoid colliding with widget-specific AppIntents `Localizable.strings`.
        if let path = Bundle.main.path(forResource: code, ofType: "lproj", inDirectory: "Resources"),
           let bundle = Bundle(path: path)
        {
            return bundle
        }

        if let path = Bundle.main.path(forResource: code, ofType: "lproj"),
           let bundle = Bundle(path: path)
        {
            return bundle
        }

        let tokenBundle = Bundle(for: BundleToken.self)
        if let path = tokenBundle.path(forResource: code, ofType: "lproj"),
           let bundle = Bundle(path: path)
        {
            return bundle
        }

        for candidate in Bundle.allBundles {
            if let path = candidate.path(forResource: code, ofType: "lproj", inDirectory: "Resources"),
               let bundle = Bundle(path: path)
            {
                return bundle
            }
            if let path = candidate.path(forResource: code, ofType: "lproj"),
               let bundle = Bundle(path: path),
               bundle.url(forResource: "Localizable", withExtension: "strings") != nil
            {
                return bundle
            }
        }
        return nil
    }
}

/// Translates `key` using the active `.lproj` bundle. Preserves the `L(_:)` signature
/// across all call sites.
// swiftlint:disable:next identifier_name
public func L(_ key: String) -> String {
    LocalizationCatalog.localizedString(forKey: key, language: AppLanguage.activeLanguage())
}

/// Translates `key` using a specific `AppLanguageCode`.
// swiftlint:disable:next identifier_name
public func L(_ key: String, language: AppLanguageCode) -> String {
    LocalizationCatalog.localizedString(forKey: key, language: language)
}

/// Translates `key` in Simplified Chinese (`true`) or English (`false`).
// swiftlint:disable:next identifier_name
public func L(_ key: String, chinese: Bool) -> String {
    LocalizationCatalog.localizedString(forKey: key, language: chinese ? .zhHans : .en)
}

/// Formats a CLDR-pluralized string from `Localizable.stringsdict`.
// swiftlint:disable:next identifier_name
public func LPlural(_ key: String, count: Int, language: AppLanguageCode? = nil) -> String {
    LocalizationCatalog.localizedPlural(
        forKey: key,
        count: count,
        language: language ?? AppLanguage.activeLanguage()
    )
}
