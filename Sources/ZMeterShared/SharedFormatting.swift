import Foundation

public enum SharedTokenFormatter {
    public static func tokens(_ count: Int) -> String {
        let value = Double(count)
        switch count {
        case ..<1000: return "\(count)"
        case ..<1_000_000: return String(format: "%.1fK", value / 1000)
        case 1_000_000 ..< 100_000_000: return String(format: "%.1fM", value / 1_000_000)
        case 100_000_000 ..< 1_000_000_000: return String(format: "%.0fM", value / 1_000_000)
        default: return String(format: "%.2fB", value / 1_000_000_000)
        }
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
