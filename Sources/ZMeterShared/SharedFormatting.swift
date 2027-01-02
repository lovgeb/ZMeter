import Foundation

public enum SharedTokenFormatter {
    public static func tokens(_ count: Int) -> String {
        Fmt.tokens(count)
    }
}

public enum SharedPercentFormatter {
    /// Formats a percentage clamped to `0...100` as a rounded integer string (for example `"76%"`),
    /// returning `"—"` when the input is non-finite.
    public static func roundedPercent(_ value: Double) -> String {
        guard let clamped = SafeNumerics.clampedRoundedPercent(value) else {
            return "—"
        }
        return "\(clamped)%"
    }
}

public enum SharedPlanFormatter {
    private static let trailingRenewalPattern = try? NSRegularExpression(
        pattern: #"\s*[\(（]\s*(?:(?:renews?|renewing|expires?|expiring|resets?|valid\s+until)\b"#
            + #"|续费|到期|有效期至)[^\)）]*[\)）]\s*$"#,
        options: [.caseInsensitive]
    )

    /// Strips verbose trailing parenthetical renewal or expiry clauses (for example
    /// `"GLM Coding Max (renews 2027-01-23)"` -> `"GLM Coding Max"`) so compact widget
    /// subtitles stay readable without awkward mid-date truncation.
    public static func compactLabel(_ rawPlan: String) -> String {
        let trimmed = rawPlan.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let regex = trailingRenewalPattern else {
            return trimmed
        }
        let range = NSRange(trimmed.startIndex ..< trimmed.endIndex, in: trimmed)
        return regex.stringByReplacingMatches(in: trimmed, range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum SharedDateFormatter {
    /// Resolves the formatting locale. When an explicit `locale` is provided it is used directly;
    /// otherwise `currentLocale` is preserved whenever its base language matches `language` so macOS
    /// 12-hour/24-hour and regional preferences remain intact, falling back to the language's default
    /// locale identifier when `ZMETER_LANG` or a caller explicitly overrides the display language.
    public static func resolvedLocale(
        language: AppLanguageCode,
        locale: Locale? = nil,
        currentLocale: Locale = .autoupdatingCurrent
    ) -> Locale {
        if let locale {
            return locale
        }
        let normalizedCurrent = currentLocale.identifier
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
        let currentBase = normalizedCurrent.split(separator: "-").first.map(String.init) ?? ""
        if currentBase == language.baseLanguageCode {
            return currentLocale
        }
        return Locale(identifier: language.defaultLocaleIdentifier)
    }

    public static func resolvedLocale(
        chinese: Bool? = nil,
        locale: Locale? = nil,
        currentLocale: Locale = .autoupdatingCurrent
    ) -> Locale {
        let language = resolvedLanguage(chinese: chinese)
        return resolvedLocale(language: language, locale: locale, currentLocale: currentLocale)
    }

    static func resolvedLanguage(chinese: Bool?) -> AppLanguageCode {
        if let chinese {
            return chinese ? .zhHans : .en
        }
        return AppLanguage.activeLanguage()
    }

    public static func timeOfDay(
        for date: Date,
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool? = nil
    ) -> String {
        format(
            date,
            template: "jm",
            calendar: calendar,
            locale: resolvedLocale(chinese: chinese, locale: locale)
        )
    }

    /// Formats a reset timestamp compactly: localized time on the same day as `now`,
    /// otherwise localized short month and day (e.g. `"Mar 15"`, `"15 Mar"`, `"3月15日"`).
    public static func shortResetStamp(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool? = nil
    ) -> String {
        let template = calendar.isDate(date, inSameDayAs: now) ? "jm" : "MMMd"
        return format(
            date,
            template: template,
            calendar: calendar,
            locale: resolvedLocale(chinese: chinese, locale: locale)
        )
    }

    /// Formats an exported report timestamp using locale-aware year, month, day, and time.
    public static func exportTimestamp(
        for date: Date,
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool? = nil
    ) -> String {
        format(
            date,
            template: "yMMMdjm",
            calendar: calendar,
            locale: resolvedLocale(chinese: chinese, locale: locale)
        )
    }

    private static let formatterCache = FormatterCache()

    static var cachedFormatterCount: Int {
        formatterCache.cachedCount
    }

    static var formatterCacheMissCount: Int {
        formatterCache.missCount
    }

    public static func invalidateFormatterCache() {
        formatterCache.clear()
    }

    static func format(
        _ date: Date,
        template: String,
        calendar: Calendar,
        locale: Locale
    ) -> String {
        formatterCache.format(date, template: template, calendar: calendar, locale: locale)
    }
}

private final class FormatterCache: @unchecked Sendable {
    private struct CacheKey: Hashable {
        let template: String
        let calendarIdentifier: Calendar.Identifier
        let timeZoneIdentifier: String
        let localeIdentifier: String
    }

    static let maxEntries = 64

    private let lock = NSLock()
    private var formatters: [CacheKey: DateFormatter] = [:]
    private var misses = 0
    private var observers: [NSObjectProtocol] = []

    init(notificationCenter: NotificationCenter = .default) {
        let localeObserver = notificationCenter.addObserver(
            forName: NSLocale.currentLocaleDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.clear()
        }
        let timeZoneObserver = notificationCenter.addObserver(
            forName: .NSSystemTimeZoneDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.clear()
        }
        observers = [localeObserver, timeZoneObserver]
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    var cachedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return formatters.count
    }

    var missCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return misses
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        formatters.removeAll(keepingCapacity: false)
    }

    func format(
        _ date: Date,
        template: String,
        calendar: Calendar,
        locale: Locale
    ) -> String {
        let key = CacheKey(
            template: template,
            calendarIdentifier: calendar.identifier,
            timeZoneIdentifier: calendar.timeZone.identifier,
            localeIdentifier: locale.identifier
        )

        lock.lock()
        defer { lock.unlock() }

        let formatter: DateFormatter
        if let cached = formatters[key] {
            formatter = cached
        } else {
            if formatters.count >= Self.maxEntries {
                formatters.removeAll(keepingCapacity: true)
            }
            let created = DateFormatter()
            created.calendar = calendar
            created.timeZone = calendar.timeZone
            created.locale = locale
            created.dateFormat = DateFormatter.dateFormat(
                fromTemplate: template,
                options: 0,
                locale: locale
            ) ?? template
            formatters[key] = created
            misses += 1
            formatter = created
        }

        return formatter.string(from: date)
    }
}

public enum WidgetResetFormatter {
    public static func shortStamp(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool? = nil
    ) -> String {
        SharedDateFormatter.shortResetStamp(
            for: date,
            now: now,
            calendar: calendar,
            locale: locale,
            chinese: chinese
        )
    }

    public static func shortStamp(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool? = nil,
        style: ResetTimeDisplayStyle
    ) -> String {
        SharedDateFormatter.compactResetText(
            for: date,
            style: style,
            now: now,
            calendar: calendar,
            locale: locale,
            chinese: chinese
        ) ?? shortStamp(for: date, now: now, calendar: calendar, locale: locale, chinese: chinese)
    }

    public static func resetsLabel(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool? = nil,
        style: ResetTimeDisplayStyle = .clockTime
    ) -> String {
        if let label = SharedDateFormatter.resetsLabel(
            for: date,
            style: style,
            now: now,
            detailed: false,
            capitalized: true,
            calendar: calendar,
            locale: locale,
            chinese: chinese
        ) {
            return label
        }
        let stamp = shortStamp(for: date, now: now, calendar: calendar, locale: locale, chinese: chinese)
        let language = SharedDateFormatter.resolvedLanguage(chinese: chinese)
        return String(format: L("Resets %@", language: language), stamp)
    }

    public static func nextResetDate(for quota: ProviderQuota, after now: Date = Date()) -> Date? {
        let candidates = [quota.sessionResetsAt, quota.weeklyResetsAt]
            .compactMap { $0 }
            .filter { $0 > now }
        return candidates.min()
    }

    public static func nextResetDate(in quotas: [ProviderQuota], after now: Date = Date()) -> Date? {
        quotas.compactMap { nextResetDate(for: $0, after: now) }.min()
    }
}

public enum WidgetFreshnessFormatter {
    public static func compactAge(from referenceDate: Date, to now: Date = Date()) -> String {
        let elapsed = max(0, now.timeIntervalSince(referenceDate))
        if elapsed < 60 {
            return "<1m"
        }
        let minutes = Int(elapsed / 60)
        if minutes < 60 {
            return "\(minutes)m"
        }
        let hours = minutes / 60
        if hours < 24 {
            return "\(hours)h"
        }
        let days = hours / 24
        return "\(days)d"
    }

    public static func staleBadgeText(for snapshot: WidgetSnapshot, now: Date = Date()) -> String {
        "Stale · \(compactAge(from: snapshot.freshnessReferenceDate, to: now))"
    }

    public static func staleAccessibilityLabel(for snapshot: WidgetSnapshot, now: Date = Date()) -> String {
        let age = compactAge(from: snapshot.freshnessReferenceDate, to: now)
        return "Stale data, last updated \(age) ago"
    }
}
