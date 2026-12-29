import Foundation

/// Compact USD and status string formatting for spend budgets and menu bar readouts.
public enum SpendBudgetFormatter {
    public static func capUSD(_ value: Double) -> String {
        guard value.isFinite, value >= 0.005 else { return "$0" }
        let roundedCents = (value * 100).rounded()
        if roundedCents >= 100_000 {
            return String(format: "$%.0f", value.rounded())
        }
        let wholeDollars = (roundedCents / 100).rounded()
        if abs(roundedCents - wholeDollars * 100) < 0.5 {
            return String(format: "$%.0f", wholeDollars)
        }
        return String(format: "$%.2f", roundedCents / 100)
    }

    public static func compactMenuBarUSD(_ value: Double) -> String {
        guard value.isFinite, abs(value) >= 0.005 else { return "$0" }
        let mag = abs(value)
        let roundedCents = (mag * 100).rounded()
        let wholeDollars = (roundedCents / 100).rounded()
        if roundedCents < 1000, abs(roundedCents - wholeDollars * 100) < 0.5 {
            let sign = value < 0 ? "-" : ""
            return String(format: "%@$%.0f", sign, wholeDollars)
        }
        return Fmt.usdCompact(value)
    }

    public static func overageLabel(_ overageUSD: Double, chinese: Bool = prefersChinese) -> String {
        let formatted = capUSD(max(0, overageUSD))
        return chinese ? "超出 +\(formatted)" : "+\(formatted) over"
    }

    public static func statusSummary(
        for evaluation: SpendBudgetEvaluation,
        chinese: Bool = prefersChinese
    ) -> String {
        if evaluation.severity == .overage {
            let over = overageLabel(evaluation.overageUSD, chinese: chinese)
            return chinese
                ? "已用 \(evaluation.percentUsed)% · \(over)"
                : "\(evaluation.percentUsed)% used · \(over)"
        }
        let usedText = chinese
            ? "已用 \(evaluation.percentUsed)%"
            : "\(evaluation.percentUsed)% used"
        guard let pace = evaluation.pace else {
            if evaluation.severity == .warning {
                return "\(usedText) · \(L("Near cap", chinese: chinese))"
            }
            return usedText
        }
        let paceText = paceLabel(
            for: pace,
            severity: evaluation.severity,
            overageUSD: evaluation.overageUSD,
            chinese: chinese
        )
        return "\(usedText) · \(paceText)"
    }

    private static func paceLabel(
        for pace: SpendBudgetPace,
        severity: SpendBudgetSeverity,
        overageUSD: Double,
        chinese: Bool
    ) -> String {
        switch pace {
        case .onPace:
            if severity == .warning {
                return L("Near cap", chinese: chinese)
            }
            return L("On pace", chinese: chinese)
        case .aheadOfPace:
            return L("High pace", chinese: chinese)
        case .overBudget:
            return overageLabel(overageUSD, chinese: chinese)
        }
    }

    public static func agentCapBadgeText(
        for evaluation: SpendBudgetEvaluation,
        chinese: Bool = prefersChinese
    ) -> String {
        let capPrefix = "\(L("Cap", chinese: chinese)) \(capUSD(evaluation.capUSD))"
        if evaluation.severity == .overage {
            return "\(capPrefix) · \(overageLabel(evaluation.overageUSD, chinese: chinese))"
        }
        return "\(capPrefix) · \(evaluation.percentUsed)%"
    }

    public static func menuBarReadout(
        todaySpendUSD: Double?,
        monthSpendUSD: Double?,
        settings: QuotaDisplaySettings
    ) -> String {
        if let monthlyCap = SpendBudgetSanitizer.sanitizeCapUSD(settings.monthlySpendCapUSD),
           let monthSpendUSD, monthSpendUSD.isFinite
        {
            return "\(compactMenuBarUSD(max(0, monthSpendUSD)))/\(compactMenuBarUSD(monthlyCap))"
        }
        if let dailyCap = SpendBudgetSanitizer.sanitizeCapUSD(settings.dailySpendCapUSD),
           let todaySpendUSD, todaySpendUSD.isFinite
        {
            return "\(compactMenuBarUSD(max(0, todaySpendUSD)))/\(compactMenuBarUSD(dailyCap))"
        }
        if let todaySpendUSD, todaySpendUSD.isFinite {
            return compactMenuBarUSD(max(0, todaySpendUSD))
        }
        return "—"
    }

    public static func menuBarAccessibilitySummary(
        todaySpendUSD: Double?,
        monthSpendUSD: Double?,
        settings: QuotaDisplaySettings,
        chinese: Bool = prefersChinese
    ) -> String? {
        if let monthlyCap = SpendBudgetSanitizer.sanitizeCapUSD(settings.monthlySpendCapUSD),
           let monthSpendUSD, monthSpendUSD.isFinite,
           let eval = SpendBudgetEvaluator.evaluate(spentUSD: monthSpendUSD, capUSD: monthlyCap, period: .month)
        {
            return monthlyAccessibilityText(eval: eval, chinese: chinese)
        }
        if let dailyCap = SpendBudgetSanitizer.sanitizeCapUSD(settings.dailySpendCapUSD),
           let todaySpendUSD, todaySpendUSD.isFinite,
           let eval = SpendBudgetEvaluator.evaluate(spentUSD: todaySpendUSD, capUSD: dailyCap, period: .day)
        {
            return dailyAccessibilityText(eval: eval, chinese: chinese)
        }
        guard settings.readoutMode == .spend, let todaySpendUSD, todaySpendUSD.isFinite else { return nil }
        let formatted = Fmt.usd(max(0, todaySpendUSD))
        return chinese ? "今日花费 \(formatted)" : "today spend \(formatted)"
    }

    private static func monthlyAccessibilityText(eval: SpendBudgetEvaluation, chinese: Bool) -> String {
        let spent = Fmt.usd(eval.spentUSD)
        let cap = capUSD(eval.capUSD)
        if eval.severity == .overage {
            let over = overageLabel(eval.overageUSD, chinese: chinese)
            return chinese
                ? "本月花费 \(spent) / \(cap)（\(over)）"
                : "monthly spend \(spent) of \(cap) (\(over))"
        }
        return chinese
            ? "本月花费 \(spent) / \(cap)（已用 \(eval.percentUsed)%）"
            : "monthly spend \(spent) of \(cap) (\(eval.percentUsed)% used)"
    }

    private static func dailyAccessibilityText(eval: SpendBudgetEvaluation, chinese: Bool) -> String {
        let spent = Fmt.usd(eval.spentUSD)
        let cap = capUSD(eval.capUSD)
        if eval.severity == .overage {
            let over = overageLabel(eval.overageUSD, chinese: chinese)
            return chinese
                ? "今日花费 \(spent) / \(cap)（\(over)）"
                : "daily spend \(spent) of \(cap) (\(over))"
        }
        return chinese
            ? "今日花费 \(spent) / \(cap)（已用 \(eval.percentUsed)%）"
            : "daily spend \(spent) of \(cap) (\(eval.percentUsed)% used)"
    }
}
