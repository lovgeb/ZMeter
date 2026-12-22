import Foundation

public enum Fmt {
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
