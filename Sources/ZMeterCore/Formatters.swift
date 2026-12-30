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
    /// Returns `key` unchanged if it is not a hyphen-separated `"yyyy-MM-dd"` key.
    public static func shortDay(_ key: String, includeYear: Bool = false) -> String {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        if parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) {
            return includeYear ? "\(year)/\(month)/\(day)" : "\(month)/\(day)"
        }
        return key
    }

    public static func tokens(_ n: Int) -> String {
        let sign = n < 0 ? "-" : ""
        let magnitude = n.magnitude
        if magnitude < 1000 {
            return "\(sign)\(magnitude)"
        }
        let scaled = Double(magnitude)
        let thousandsTenths = (scaled / 100).rounded()
        if thousandsTenths < 10000 {
            return String(format: "%@%.1fK", sign, thousandsTenths / 10)
        }
        let millionsTenths = (scaled / 100_000).rounded()
        if millionsTenths < 1000 {
            return String(format: "%@%.1fM", sign, millionsTenths / 10)
        }
        let millions = (scaled / 1_000_000).rounded()
        if millions < 1000 {
            return String(format: "%@%.0fM", sign, millions)
        }
        let billions = (scaled / 10_000_000).rounded() / 100
        return String(format: "%@%.2fB", sign, billions)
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
        amount(value, currency: .usd)
    }

    public static func usdSigned(_ value: Double) -> String {
        amountSigned(value, currency: .usd)
    }

    public static func usdCompact(_ value: Double) -> String {
        amountCompact(value, currency: .usd)
    }

    public static func currency(
        _ usdValue: Double,
        currency: SubscriptionCurrency,
        exchangeRates: ExchangeRateTable = .fallback
    ) -> String {
        guard usdValue.isFinite else { return amount(0, currency: currency) }
        return amount(exchangeRates.convertFromUSD(usdValue, to: currency), currency: currency)
    }

    public static func currencySigned(
        _ usdValue: Double,
        currency: SubscriptionCurrency,
        exchangeRates: ExchangeRateTable = .fallback
    ) -> String {
        guard usdValue.isFinite else { return amountSigned(0, currency: currency) }
        return amountSigned(exchangeRates.convertFromUSD(usdValue, to: currency), currency: currency)
    }

    public static func currencyCompact(
        _ usdValue: Double,
        currency: SubscriptionCurrency,
        exchangeRates: ExchangeRateTable = .fallback
    ) -> String {
        guard usdValue.isFinite else { return amountCompact(0, currency: currency) }
        return amountCompact(exchangeRates.convertFromUSD(usdValue, to: currency), currency: currency)
    }

    public static func amount(_ value: Double, currency: SubscriptionCurrency) -> String {
        let sym = currency.symbol
        if currency.usesZeroDecimals {
            guard value.isFinite, abs(value) >= 0.5 else {
                return "\(sym)0"
            }
            let sign = value < 0 ? "-" : ""
            return String(format: "%@%@%.0f", sign, sym, abs(value).rounded())
        }
        guard value.isFinite, abs(value) >= 0.005 else {
            return "\(sym)0.00"
        }
        let sign = value < 0 ? "-" : ""
        let mag = abs(value)
        let roundedCents = (mag * 100).rounded()
        if roundedCents >= 100_000 {
            return String(format: "%@%@%.0f", sign, sym, mag.rounded())
        }
        return String(format: "%@%@%.2f", sign, sym, roundedCents / 100)
    }

    public static func amountSigned(_ value: Double, currency: SubscriptionCurrency) -> String {
        let sym = currency.symbol
        if currency.usesZeroDecimals {
            guard value.isFinite, abs(value) >= 0.5 else {
                return "\(sym)0"
            }
            let sign = value > 0 ? "+" : "-"
            return String(format: "%@%@%.0f", sign, sym, abs(value).rounded())
        }
        guard value.isFinite, abs(value) >= 0.005 else {
            return "\(sym)0.00"
        }
        let sign = value > 0 ? "+" : "-"
        let mag = abs(value)
        let roundedCents = (mag * 100).rounded()
        if roundedCents >= 100_000 {
            return String(format: "%@%@%.0f", sign, sym, mag.rounded())
        }
        return String(format: "%@%@%.2f", sign, sym, roundedCents / 100)
    }

    public static func amountCompact(_ value: Double, currency: SubscriptionCurrency) -> String {
        let sym = currency.symbol
        let threshold = currency.usesZeroDecimals ? 0.5 : 0.005
        guard value.isFinite, abs(value) >= threshold else {
            return "\(sym)0"
        }
        let sign = value < 0 ? "-" : ""
        let mag = abs(value)
        if !currency.usesZeroDecimals {
            let roundedCents = (mag * 100).rounded()
            if roundedCents < 1000 {
                return String(format: "%@%@%.2f", sign, sym, roundedCents / 100)
            }
        }
        let roundedWhole = mag.rounded()
        if roundedWhole < 1000 {
            return String(format: "%@%@%.0f", sign, sym, roundedWhole)
        }
        let thousandsTenths = (mag / 100).rounded()
        if thousandsTenths < 10000 {
            return String(format: "%@%@%.1fK", sign, sym, thousandsTenths / 10)
        }
        let millions = (mag / 100_000).rounded() / 10
        return String(format: "%@%@%.1fM", sign, sym, millions)
    }

    public static func roiMultiple(_ ratio: Double) -> String {
        guard ratio.isFinite, ratio > 0 else { return "0x" }
        let roundedTenths = (ratio * 10).rounded()
        if roundedTenths >= 100 {
            return String(format: "%.0fx", ratio.rounded())
        }
        return String(format: "%.1fx", roundedTenths / 10)
    }
}

public extension Fmt {
    /// Formats a byte count into compact memory units (e.g. `4.7 GB`, `512 MB`).
    static func memoryBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 MB" }
        let gigabyte = 1_073_741_824.0
        let megabyte = 1_048_576.0
        let value = Double(bytes)
        if value >= gigabyte {
            let gigabytes = value / gigabyte
            if gigabytes >= 100 {
                return String(format: "%.0f GB", gigabytes)
            }
            return String(format: "%.1f GB", gigabytes)
        }
        let megabytes = max(1, (value / megabyte).rounded())
        return String(format: "%.0f MB", megabytes)
    }

    /// Formats a model context window size into compact K/M notation (e.g. `32K`, `128K`, `1M`).
    static func contextTokens(_ count: Int) -> String {
        guard count > 0 else { return "0" }
        if count >= 1_000_000 {
            let millions = Double(count) / 1_000_000.0
            let rounded = (millions * 10).rounded() / 10
            return rounded.truncatingRemainder(dividingBy: 1) == 0
                ? String(format: "%.0fM", rounded)
                : String(format: "%.1fM", rounded)
        }
        if count >= 1024 {
            let kValue = Int((Double(count) / 1024.0).rounded())
            return "\(kValue)K"
        }
        return "\(count)"
    }
}
