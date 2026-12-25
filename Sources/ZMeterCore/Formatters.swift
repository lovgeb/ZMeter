import Foundation

public enum Fmt {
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
        guard value.isFinite, abs(value) >= 0.005 else {
            return "$0.00"
        }
        let sign = value < 0 ? "-" : ""
        let mag = abs(value)
        let roundedCents = (mag * 100).rounded()
        if roundedCents >= 100_000 {
            return String(format: "%@$%.0f", sign, mag.rounded())
        }
        return String(format: "%@$%.2f", sign, roundedCents / 100)
    }

    public static func usdSigned(_ value: Double) -> String {
        guard value.isFinite, abs(value) >= 0.005 else {
            return "$0.00"
        }
        let sign = value > 0 ? "+" : "-"
        let mag = abs(value)
        let roundedCents = (mag * 100).rounded()
        if roundedCents >= 100_000 {
            return String(format: "%@$%.0f", sign, mag.rounded())
        }
        return String(format: "%@$%.2f", sign, roundedCents / 100)
    }

    public static func usdCompact(_ value: Double) -> String {
        guard value.isFinite, abs(value) >= 0.005 else {
            return "$0"
        }
        let sign = value < 0 ? "-" : ""
        let mag = abs(value)
        let roundedCents = (mag * 100).rounded()
        if roundedCents < 1000 {
            return String(format: "%@$%.2f", sign, roundedCents / 100)
        }
        let roundedDollars = mag.rounded()
        if roundedDollars < 1000 {
            return String(format: "%@$%.0f", sign, roundedDollars)
        }
        let thousandsTenths = (mag / 100).rounded()
        if thousandsTenths < 10000 {
            return String(format: "%@$%.1fK", sign, thousandsTenths / 10)
        }
        let millions = (mag / 100_000).rounded() / 10
        return String(format: "%@$%.1fM", sign, millions)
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
