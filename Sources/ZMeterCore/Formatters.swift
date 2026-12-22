import Foundation

public enum Fmt {
    public enum ResetStampStyle: Sendable {
        /// Non-today format `"MMM d"` using the ambient locale (matches `AppDelegate` tooltips).
        case monthDayAmbient
        /// Non-today format `"MMM d"` using `en_US_POSIX` locale (matches English quota alerts).
        case monthDayPOSIX
        /// Non-today format `"M/d"` using the ambient locale (matches Chinese quota alerts).
        case numericMonthDay
        /// Non-today format `"M/d HH:mm"` using the ambient locale (matches `DashboardView` rows/tooltips).
        case numericMonthDayTime
    }

    private static let dateFormatterLock = NSLock()

    private static let timeHHMMFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let monthDayAmbientFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d"
        return formatter
    }()

    private static let monthDayPOSIXFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM d"
        return formatter
    }()

    private static let numericMonthDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d"
        return formatter
    }()

    private static let numericMonthDayTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d HH:mm"
        return formatter
    }()

    private static let isoDayInputFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static func withDateFormatterLock<T>(_ body: () -> T) -> T {
        dateFormatterLock.lock()
        defer { dateFormatterLock.unlock() }
        return body()
    }

    /// Formats a date as `"HH:mm"` using the ambient locale and time zone.
    public static func timeHHMM(_ date: Date) -> String {
        withDateFormatterLock {
            timeHHMMFormatter.string(from: date)
        }
    }

    /// Formats a reset timestamp as `"HH:mm"` when `date` falls on today in `calendar`,
    /// or using `style` otherwise.
    public static func resetStamp(
        _ date: Date,
        style: ResetStampStyle,
        calendar: Calendar = .current
    ) -> String {
        if calendar.isDateInToday(date) {
            return timeHHMM(date)
        }
        return withDateFormatterLock {
            let formatter: DateFormatter = switch style {
            case .monthDayAmbient:
                monthDayAmbientFormatter
            case .monthDayPOSIX:
                monthDayPOSIXFormatter
            case .numericMonthDay:
                numericMonthDayFormatter
            case .numericMonthDayTime:
                numericMonthDayTimeFormatter
            }
            return formatter.string(from: date)
        }
    }

    /// Formats an ISO `"yyyy-MM-dd"` day key into `"M/d"` (or `"yyyy/M/d"` when `includeYear` is `true`).
    /// Falls back to `"yyyy-MM-dd"` parsing or returns `key` unchanged if unparseable.
    public static func shortDay(_ key: String, includeYear: Bool = false) -> String {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        if parts.count == 3 {
            if let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) {
                return includeYear ? "\(year)/\(month)/\(day)" : "\(month)/\(day)"
            }
        }
        return withDateFormatterLock {
            guard let parsed = isoDayInputFormatter.date(from: key) else { return key }
            return numericMonthDayFormatter.string(from: parsed)
        }
    }

    public static func tokens(_ n: Int) -> String {
        let d = Double(n)
        switch n {
        case ..<1000: return "\(n)"
        case ..<1_000_000: return String(format: "%.1fK", d / 1000)
        case 1_000_000 ..< 100_000_000: return String(format: "%.1fM", d / 1_000_000)
        case 100_000_000 ..< 1_000_000_000: return String(format: "%.0fM", d / 1_000_000)
        default: return String(format: "%.2fB", d / 1_000_000_000)
        }
    }

    /// Formats a compact remaining duration until a quota reset timestamp
    /// (for example `4h20m`, `35m`, `2d`, or `0m` when already elapsed).
    public static func resetCountdown(until date: Date?, now: Date = Date()) -> String? {
        guard let date else { return nil }
        let remaining = date.timeIntervalSince(now)
        guard remaining.isFinite else { return nil }
        if remaining <= 0 {
            return "0m"
        }
        guard let totalMinutes = SafeNumerics.safeRoundedInt(ceil(remaining / 60.0)) else {
            return nil
        }
        let minutesPerHour = 60
        let minutesPerDay = 24 * minutesPerHour
        if totalMinutes >= minutesPerDay {
            let days = totalMinutes / minutesPerDay
            let hours = (totalMinutes % minutesPerDay) / minutesPerHour
            return hours > 0 ? "\(days)d\(hours)h" : "\(days)d"
        }
        if totalMinutes >= minutesPerHour {
            let hours = totalMinutes / minutesPerHour
            let minutes = totalMinutes % minutesPerHour
            return minutes > 0 ? "\(hours)h\(minutes)m" : "\(hours)h"
        }
        return "\(max(1, totalMinutes))m"
    }

    /// Returns the delay until the next display transition of `resetCountdown(until:now:)`,
    /// or `nil` when the date is missing, non-finite, or already elapsed (`0m`).
    public static func nextResetCountdownBoundaryDelay(until date: Date?, now: Date = Date()) -> TimeInterval? {
        guard let date else { return nil }
        let remaining = date.timeIntervalSince(now)
        let roundedMinutes = remaining.isFinite && remaining > 0
            ? SafeNumerics.safeRoundedInt(ceil(remaining / 60.0))
            : nil
        guard let totalMinutes = roundedMinutes, totalMinutes > 0 else { return nil }
        let minutesPerHour = 60
        let minutesPerDay = 24 * minutesPerHour
        let nextTotalMinutes: Int
        if totalMinutes >= minutesPerDay {
            let totalHours = totalMinutes / minutesPerHour
            nextTotalMinutes = totalHours * minutesPerHour - 1
        } else {
            nextTotalMinutes = totalMinutes - 1
        }
        let nextThresholdSeconds = Double(nextTotalMinutes) * 60.0
        return max(0, remaining - nextThresholdSeconds)
    }

    public static func usd(_ value: Double) -> String {
        guard value.isFinite, abs(value) >= 0.005 else {
            return "$0.00"
        }
        let sign = value < 0 ? "-" : ""
        let mag = abs(value)
        if mag >= 1000 {
            return String(format: "%@$%.0f", sign, mag)
        }
        return String(format: "%@$%.2f", sign, mag)
    }

    public static func usdSigned(_ value: Double) -> String {
        guard value.isFinite, abs(value) >= 0.005 else {
            return "$0.00"
        }
        let sign = value > 0 ? "+" : "-"
        let mag = abs(value)
        if mag >= 1000 {
            return String(format: "%@$%.0f", sign, mag)
        }
        return String(format: "%@$%.2f", sign, mag)
    }

    public static func usdCompact(_ value: Double) -> String {
        guard value.isFinite, abs(value) >= 0.005 else {
            return "$0"
        }
        let sign = value < 0 ? "-" : ""
        let mag = abs(value)
        if mag >= 1000 {
            let tenths = (mag / 100).rounded() / 10
            return String(format: "%@$%.1fK", sign, tenths)
        }
        if mag >= 10 {
            return String(format: "%@$%.0f", sign, mag)
        }
        return String(format: "%@$%.2f", sign, mag)
    }

    public static func roiMultiple(_ ratio: Double) -> String {
        guard ratio.isFinite, ratio > 0 else { return "0x" }
        if ratio >= 10 {
            return String(format: "%.0fx", ratio)
        }
        return String(format: "%.1fx", ratio)
    }
}
