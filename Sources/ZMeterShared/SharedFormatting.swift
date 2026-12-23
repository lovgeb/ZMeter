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

public enum WidgetResetFormatter {
    public static func shortStamp(
        for date: Date,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateFormat = calendar.isDateInToday(date) ? "HH:mm" : "MMM d"
        return formatter.string(from: date)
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
