import Foundation
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// Thread-safe cache for the active process language, reading `ZMETER_LANG` via
/// `getenv` on cache miss and invalidating on system locale changes.
final class AppLanguageCache: @unchecked Sendable {
    static let shared = AppLanguageCache()

    private let lock = NSLock()
    private var userPreference: AppLanguagePreference = .system
    private var cachedLanguage: AppLanguageCode?
    private var resolutions = 0
    private var localeObserver: NSObjectProtocol?

    init(notificationCenter: NotificationCenter = .default) {
        localeObserver = notificationCenter.addObserver(
            forName: NSLocale.currentLocaleDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.invalidate()
        }
    }

    deinit {
        if let localeObserver {
            NotificationCenter.default.removeObserver(localeObserver)
        }
    }

    var isCached: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cachedLanguage != nil
    }

    var resolutionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return resolutions
    }

    func invalidate() {
        lock.lock()
        defer { lock.unlock() }
        cachedLanguage = nil
    }

    func setUserPreference(_ preference: AppLanguagePreference) {
        lock.lock()
        defer { lock.unlock() }
        guard userPreference != preference else { return }
        userPreference = preference
        cachedLanguage = nil
    }

    func activeLanguage() -> AppLanguageCode {
        lock.lock()
        if let cached = cachedLanguage {
            lock.unlock()
            return cached
        }
        let preference = userPreference
        let resolved = Self.resolveFromCurrentProcess(preference: preference)
        cachedLanguage = resolved
        resolutions += 1
        lock.unlock()
        return resolved
    }

    func prefersChinese() -> Bool {
        activeLanguage().isChinese
    }

    static var hasEnvironmentOverride: Bool {
        let envOverride = getenv("ZMETER_LANG").map { String(cString: $0) }
        return parseLanguageOverride(envOverride) != nil
    }

    static func parseLanguageOverride(_ rawValue: String?) -> AppLanguageCode? {
        guard let rawValue else { return nil }
        return AppLanguageCode.resolve(from: rawValue)
    }

    static func parseOverride(_ rawValue: String?) -> Bool? {
        parseLanguageOverride(rawValue)?.isChinese
    }

    private static func resolveFromCurrentProcess(preference: AppLanguagePreference) -> AppLanguageCode {
        let envOverride = getenv("ZMETER_LANG").map { String(cString: $0) }
        if let override = parseLanguageOverride(envOverride) {
            return override
        }
        if let userOverride = preference.languageCode {
            return userOverride
        }
        return AppLanguageCode.resolveBestMatch(from: Locale.preferredLanguages)
    }
}
