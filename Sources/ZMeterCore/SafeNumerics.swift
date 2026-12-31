import Foundation

/// Shared overflow-safe integer and bounded float-to-Int conversion helpers.
/// Used across local transcript/SQLite readers, JSON quota/graph parsers,
/// report builders, and UI percentage formatters to prevent fatal Swift runtime traps.
public enum SafeNumerics {
    /// Strict upper bound `2^63` for 64-bit signed `Int` represented as `Double`.
    /// `Double(Int.max)` rounds up to `2^63` (`9223372036854775808.0`), which is
    /// outside the representable `Int` range and would trap if passed to `Int(...)`.
    private static let doubleIntExclusiveUpperBound: Double = 9_223_372_036_854_775_808.0
    private static let doubleIntInclusiveLowerBound: Double = -9_223_372_036_854_775_808.0

    /// Clamps a signed integer to the non-negative range `0...Int.max`.
    public static func clampNonNegative(_ value: Int) -> Int {
        value > 0 ? value : 0
    }

    /// Saturating non-negative addition clamped to `0...Int.max`.
    /// Negative operands are clamped to `0`, and overflow saturates at `Int.max`.
    public static func addingSaturating(_ lhs: Int, _ rhs: Int) -> Int {
        let left = clampNonNegative(lhs)
        let right = clampNonNegative(rhs)
        let (sum, overflow) = left.addingReportingOverflow(right)
        return overflow ? Int.max : sum
    }

    /// Saturating non-negative sum of a sequence of integers, clamped to `0...Int.max`.
    public static func sumSaturating(_ values: some Sequence<Int>) -> Int {
        values.reduce(0) { addingSaturating($0, $1) }
    }

    /// Saturating non-negative sum of variadic integers, clamped to `0...Int.max`.
    public static func sumSaturating(_ values: Int...) -> Int {
        sumSaturating(values)
    }

    /// Saturating non-negative subtraction (`lhs - rhs`), clamped to `0...Int.max`.
    /// Uses `subtractingReportingOverflow` so extreme signed values (such as
    /// `Int.max - (-1)` or `Int.min - 1`) never trap.
    public static func subtractingClampedToZero(_ lhs: Int, _ rhs: Int) -> Int {
        let (diff, overflow) = lhs.subtractingReportingOverflow(rhs)
        if overflow {
            return lhs >= rhs ? Int.max : 0
        }
        return diff > 0 ? diff : 0
    }

    /// Safely converts a `Double` to a rounded `Int`, returning `nil` if non-finite
    /// or outside the representable `Int` range.
    public static func safeRoundedInt(_ value: Double) -> Int? {
        guard value.isFinite else { return nil }
        let rounded = value.rounded()
        guard rounded.isFinite,
              rounded >= doubleIntInclusiveLowerBound,
              rounded < doubleIntExclusiveUpperBound else
        {
            return nil
        }
        return Int(rounded)
    }

    /// Safely converts a `Double` to a rounded `Int64`, returning `nil` if non-finite
    /// or outside the representable `Int64` range.
    public static func safeRoundedInt64(_ value: Double) -> Int64? {
        guard value.isFinite else { return nil }
        let rounded = value.rounded()
        guard rounded.isFinite else { return nil }
        guard rounded >= doubleIntInclusiveLowerBound, rounded < doubleIntExclusiveUpperBound else { return nil }
        return Int64(rounded)
    }

    /// Saturating non-negative 64-bit addition clamped to `0...Int64.max`.
    /// Negative operands are clamped to `0`, and overflow saturates at `Int64.max`.
    public static func addingSaturating(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let left = lhs > 0 ? lhs : 0
        let right = rhs > 0 ? rhs : 0
        let (sum, overflow) = left.addingReportingOverflow(right)
        return overflow ? Int64.max : sum
    }

    /// Safely converts a `Double` to a rounded `Int` clamped to `0...Int.max`,
    /// returning `nil` if non-finite.
    public static func safeSaturatingRoundedInt(_ value: Double) -> Int? {
        guard value.isFinite else { return nil }
        let rounded = value.rounded()
        guard rounded.isFinite else { return nil }
        if rounded <= 0 { return 0 }
        if rounded >= doubleIntExclusiveUpperBound { return Int.max }
        return Int(rounded)
    }

    /// Validates finiteness and clamps a percentage value to `0...100`.
    public static func clampedPercent(_ value: Double) -> Double? {
        guard value.isFinite else { return nil }
        return min(max(value, 0), 100)
    }

    /// Validates finiteness, clamps a percentage to `0...100`, and returns the rounded `Int`.
    public static func clampedRoundedPercent(_ value: Double) -> Int? {
        guard let clamped = clampedPercent(value) else { return nil }
        return safeRoundedInt(clamped)
    }
}

public extension Int {
    func addingSaturating(_ other: Int) -> Int {
        SafeNumerics.addingSaturating(self, other)
    }

    func subtractingClampedToZero(_ other: Int) -> Int {
        SafeNumerics.subtractingClampedToZero(self, other)
    }
}
