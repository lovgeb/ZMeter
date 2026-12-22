import Foundation

/// Centralizes projection and localized formatting of remaining quota percentages
/// for `.remaining` and `.used` display orientations across app, widgets, and CLI.
public enum QuotaOrientationFormatter {
    /// Projects a raw remaining percentage (`0...100`) to the displayed percentage
    /// for `orientation`, returning `nil` when `remainingPercent` is `nil` or non-finite.
    public static func displayedPercent(
        fromRemaining remainingPercent: Double?,
        orientation: StatusBarQuotaOrientation
    ) -> Double? {
        orientation.displayedPercent(fromRemaining: remainingPercent)
    }

    /// Projects a raw remaining percentage (`0...100`) to a clamped rounded integer percentage (`0...100`).
    public static func roundedPercent(
        fromRemaining remainingPercent: Double?,
        orientation: StatusBarQuotaOrientation
    ) -> Int? {
        displayedPercent(fromRemaining: remainingPercent, orientation: orientation)
            .flatMap(SafeNumerics.clampedRoundedPercent)
    }

    /// Projects a raw remaining percentage (`0...100`) to a bar fill fraction in `0...1`.
    public static func barFillFraction(
        fromRemaining remainingPercent: Double?,
        orientation: StatusBarQuotaOrientation
    ) -> Double? {
        guard let displayed = displayedPercent(fromRemaining: remainingPercent, orientation: orientation) else {
            return nil
        }
        return min(max(displayed / 100.0, 0), 1)
    }

    /// Formats a raw remaining percentage as `"<n>%"`, or `nil` when unavailable.
    public static func percentText(
        fromRemaining remainingPercent: Double?,
        orientation: StatusBarQuotaOrientation
    ) -> String? {
        guard let pct = roundedPercent(fromRemaining: remainingPercent, orientation: orientation) else {
            return nil
        }
        return "\(pct)%"
    }

    /// Localized orientation suffix for headers or compact rows (`"left"`/`"used"`, `"剩余"`/`"已用"`).
    public static func suffixLabel(
        orientation: StatusBarQuotaOrientation,
        chinese: Bool = prefersChinese
    ) -> String {
        switch orientation {
        case .remaining:
            chinese ? "剩余" : "left"
        case .used:
            chinese ? "已用" : "used"
        }
    }

    /// Formats a raw remaining percentage with its compact localized orientation label
    /// (`"75% left"`/`"25% used"` in English, `"剩 75%"`/`"已用 25%"` in Chinese).
    public static func labeledPercent(
        fromRemaining remainingPercent: Double?,
        orientation: StatusBarQuotaOrientation,
        chinese: Bool = prefersChinese
    ) -> String? {
        guard let pct = roundedPercent(fromRemaining: remainingPercent, orientation: orientation) else {
            return nil
        }
        switch orientation {
        case .remaining:
            return chinese ? "剩 \(pct)%" : "\(pct)% left"
        case .used:
            return chinese ? "已用 \(pct)%" : "\(pct)% used"
        }
    }
}
