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

public enum SharedDateFormatter {
    /// Resolves the formatting locale. When an explicit `locale` is provided it is used directly;
    /// otherwise `currentLocale` is preserved whenever its language matches `chinese` so macOS
    /// 12-hour/24-hour and regional preferences remain intact, falling back to `zh_Hans_CN` or
    /// `en_US` when `ZMETER_LANG` or a caller explicitly overrides the display language.
    public static func resolvedLocale(
        chinese: Bool = prefersChinese,
        locale: Locale? = nil,
        currentLocale: Locale = .autoupdatingCurrent
    ) -> Locale {
        if let locale {
            return locale
        }
        let currentIsChinese = currentLocale.identifier.lowercased().hasPrefix("zh")
        if chinese == currentIsChinese {
            return currentLocale
        }
        return Locale(identifier: chinese ? "zh_Hans_CN" : "en_US")
    }

    public static func timeOfDay(
        for date: Date,
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool = prefersChinese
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
        chinese: Bool = prefersChinese
    ) -> String {
        let template = calendar.isDate(date, inSameDayAs: now) ? "jm" : "MMMd"
        return format(
            date,
            template: template,
            calendar: calendar,
            locale: resolvedLocale(chinese: chinese, locale: locale)
        )
    }

    /// Formats a detailed reset timestamp: localized time on the same day as `now`,
    /// otherwise localized short month/day plus time.
    public static func detailedResetStamp(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool = prefersChinese
    ) -> String {
        let template = calendar.isDate(date, inSameDayAs: now) ? "jm" : "Mdjm"
        return format(
            date,
            template: template,
            calendar: calendar,
            locale: resolvedLocale(chinese: chinese, locale: locale)
        )
    }

    /// Formats a reset clock timestamp with localized weekday + time for resets 2 to 6 days away,
    /// time-only on the same day, and month/day (plus time when `detailed` is `true`) otherwise.
    public static func resetClockStamp(
        for date: Date,
        now: Date = Date(),
        detailed: Bool = false,
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool = prefersChinese
    ) -> String {
        let template: String
        if calendar.isDate(date, inSameDayAs: now) {
            template = "jm"
        } else {
            let startOfNow = calendar.startOfDay(for: now)
            let startOfDate = calendar.startOfDay(for: date)
            let dayDiff = calendar.dateComponents([.day], from: startOfNow, to: startOfDate).day ?? 0
            if (2 ... 6).contains(dayDiff) {
                template = "Ejm"
            } else {
                template = detailed ? "Mdjm" : "MMMd"
            }
        }
        return format(
            date,
            template: template,
            calendar: calendar,
            locale: resolvedLocale(chinese: chinese, locale: locale)
        )
    }

    /// Formats a compact reset string without a `"Resets"` prefix (suitable for menu bar readouts
    /// and compact widget stamps), returning `nil` for missing or non-finite timestamps.
    public static func compactResetText(
        for date: Date?,
        style: ResetTimeDisplayStyle,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool = prefersChinese
    ) -> String? {
        guard let date, date.timeIntervalSince(now).isFinite else { return nil }
        switch style {
        case .countdown:
            return Fmt.resetCountdown(until: date, now: now)
        case .clockTime:
            return resetClockStamp(
                for: date,
                now: now,
                detailed: false,
                calendar: calendar,
                locale: locale,
                chinese: chinese
            )
        case .countdownAndClock:
            guard let countdown = Fmt.resetCountdown(until: date, now: now) else { return nil }
            if date <= now {
                return countdown
            }
            let clock = resetClockStamp(
                for: date,
                now: now,
                detailed: false,
                calendar: calendar,
                locale: locale,
                chinese: chinese
            )
            return "\(countdown) (\(clock))"
        }
    }

    /// Formats a localized `"Resets ..."` phrase honoring `style`, returning `nil` for missing
    /// or non-finite timestamps.
    public static func resetsLabel(
        for date: Date?,
        style: ResetTimeDisplayStyle,
        now: Date = Date(),
        detailed: Bool = false,
        capitalized: Bool = true,
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool = prefersChinese
    ) -> String? {
        guard let date, date.timeIntervalSince(now).isFinite else { return nil }
        let enPrefix = capitalized ? L("Resets", chinese: false) : L("resets", chinese: false)
        let zhSuffix = L(capitalized ? "Resets" : "resets", chinese: true)
        switch style {
        case .countdown:
            guard let countdown = Fmt.resetCountdown(until: date, now: now) else { return nil }
            return chinese ? "\(countdown) 后\(zhSuffix)" : "\(enPrefix) in \(countdown)"
        case .clockTime:
            let clock = resetClockStamp(
                for: date,
                now: now,
                detailed: detailed,
                calendar: calendar,
                locale: locale,
                chinese: chinese
            )
            return chinese ? "\(clock) \(zhSuffix)" : "\(enPrefix) \(clock)"
        case .countdownAndClock:
            guard let countdown = Fmt.resetCountdown(until: date, now: now) else { return nil }
            if date <= now {
                return chinese ? "\(countdown) 后\(zhSuffix)" : "\(enPrefix) in \(countdown)"
            }
            let clock = resetClockStamp(
                for: date,
                now: now,
                detailed: detailed,
                calendar: calendar,
                locale: locale,
                chinese: chinese
            )
            return chinese ? "\(countdown) 后\(zhSuffix) (\(clock))" : "\(enPrefix) in \(countdown) (\(clock))"
        }
    }

    /// Formats an exported report timestamp using locale-aware year, month, day, and time.
    public static func exportTimestamp(
        for date: Date,
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool = prefersChinese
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

    static func invalidateFormatterCache() {
        formatterCache.clear()
    }

    private static func format(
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
        chinese: Bool = prefersChinese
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
        chinese: Bool = prefersChinese,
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
        chinese: Bool = prefersChinese,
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
        return chinese
            ? "\(stamp) \(L("Resets", chinese: true))"
            : "\(L("Resets", chinese: false)) \(stamp)"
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
