import Foundation

public extension SharedDateFormatter {
    /// Formats a reset clock timestamp with localized weekday + time for resets 1 to 6 days away,
    /// time-only on the same day, and month/day (plus time when `detailed` is `true`) otherwise.
    static func resetClockStamp(
        for date: Date,
        now: Date = Date(),
        detailed: Bool = false,
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool? = nil
    ) -> String {
        let template: String
        if calendar.isDate(date, inSameDayAs: now) {
            template = "jm"
        } else {
            let startOfNow = calendar.startOfDay(for: now)
            let startOfDate = calendar.startOfDay(for: date)
            let dayDiff = calendar.dateComponents([.day], from: startOfNow, to: startOfDate).day ?? 0
            if (1 ... 6).contains(dayDiff) {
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
    static func compactResetText(
        for date: Date?,
        style: ResetTimeDisplayStyle,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool? = nil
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
    static func resetsLabel(
        for date: Date?,
        style: ResetTimeDisplayStyle,
        now: Date = Date(),
        detailed: Bool = false,
        capitalized: Bool = true,
        calendar: Calendar = .current,
        locale: Locale? = nil,
        chinese: Bool? = nil
    ) -> String? {
        guard let date, date.timeIntervalSince(now).isFinite else { return nil }
        let language = resolvedLanguage(chinese: chinese)
        switch style {
        case .countdown:
            guard let countdown = Fmt.resetCountdown(until: date, now: now) else { return nil }
            return formatCountdownPhrase(countdown, clock: nil, capitalized: capitalized, language: language)
        case .clockTime:
            let clock = resetClockStamp(
                for: date,
                now: now,
                detailed: detailed,
                calendar: calendar,
                locale: locale,
                chinese: chinese
            )
            return formatClockPhrase(clock, capitalized: capitalized, language: language)
        case .countdownAndClock:
            guard let countdown = Fmt.resetCountdown(until: date, now: now) else { return nil }
            let clock = date <= now
                ? nil
                : resetClockStamp(
                    for: date,
                    now: now,
                    detailed: detailed,
                    calendar: calendar,
                    locale: locale,
                    chinese: chinese
                )
            return formatCountdownPhrase(countdown, clock: clock, capitalized: capitalized, language: language)
        }
    }

    private static func formatClockPhrase(
        _ clock: String,
        capitalized: Bool,
        language: AppLanguageCode
    ) -> String {
        let key = capitalized ? "Resets %@" : "resets %@"
        return String(format: L(key, language: language), clock)
    }

    private static func formatCountdownPhrase(
        _ countdown: String,
        clock: String?,
        capitalized: Bool,
        language: AppLanguageCode
    ) -> String {
        let key = capitalized ? "Resets in %@" : "resets in %@"
        let base = String(format: L(key, language: language), countdown)
        if let clock {
            return "\(base) (\(clock))"
        }
        return base
    }
}
