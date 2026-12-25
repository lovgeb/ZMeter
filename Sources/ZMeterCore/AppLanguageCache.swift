import Foundation
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// Thread-safe cache for the active process language preference, reading
/// `ZMETER_LANG` via `getenv` on cache miss and invalidating on system locale
/// changes.
final class AppLanguageCache: @unchecked Sendable {
    static let shared = AppLanguageCache()

    private let lock = NSLock()
    private var cachedPrefersChinese: Bool?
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
        return cachedPrefersChinese != nil
    }

    var resolutionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return resolutions
    }

    func invalidate() {
        lock.lock()
        defer { lock.unlock() }
        cachedPrefersChinese = nil
    }

    func prefersChinese() -> Bool {
        lock.lock()
        if let cached = cachedPrefersChinese {
            lock.unlock()
            return cached
        }
        let resolved = Self.resolveFromCurrentProcess()
        cachedPrefersChinese = resolved
        resolutions += 1
        lock.unlock()
        return resolved
    }

    static func parseOverride(_ rawValue: String?) -> Bool? {
        let trimmed = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let override = trimmed, !override.isEmpty else { return nil }
        if override.hasPrefix("en") { return false }
        if override.hasPrefix("zh") { return true }
        return nil
    }

    private static func resolveFromCurrentProcess() -> Bool {
        let envOverride = getenv("ZMETER_LANG").map { String(cString: $0) }
        if let override = parseOverride(envOverride) {
            return override
        }
        return Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true
    }
}
