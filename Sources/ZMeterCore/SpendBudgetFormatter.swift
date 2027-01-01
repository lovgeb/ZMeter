import Foundation

/// Compact currency and status string formatting for spend budgets and menu bar readouts.
public enum SpendBudgetFormatter {
    public static func cap(
        _ usdValue: Double,
        currencyContext: CurrencyDisplayContext = .usdFallback
    ) -> String {
        let currency = currencyContext.currency
        let sym = currency.symbol
        guard usdValue.isFinite else { return "\(sym)0" }
        let converted = currencyContext.exchangeRates.convertFromUSD(usdValue, to: currency)
        if currency.usesZeroDecimals {
            guard converted.isFinite, converted >= 0.5 else { return "\(sym)0" }
            return String(format: "%@%.0f", sym, converted.rounded())
        }
        guard converted.isFinite, converted >= 0.005 else { return "\(sym)0" }
        let roundedCents = (converted * 100).rounded()
        if roundedCents >= 100_000 {
            return String(format: "%@%.0f", sym, converted.rounded())
        }
        let whole = (roundedCents / 100).rounded()
        if abs(roundedCents - whole * 100) < 0.5 {
            return String(format: "%@%.0f", sym, whole)
        }
        return String(format: "%@%.2f", sym, roundedCents / 100)
    }

    public static func capUSD(_ value: Double) -> String {
        cap(value, currencyContext: .usdFallback)
    }

    public static func compactMenuBar(
        _ usdValue: Double,
        currencyContext: CurrencyDisplayContext = .usdFallback
    ) -> String {
        let currency = currencyContext.currency
        let sym = currency.symbol
        guard usdValue.isFinite else { return "\(sym)0" }
        let converted = currencyContext.exchangeRates.convertFromUSD(usdValue, to: currency)
        let threshold = currency.usesZeroDecimals ? 0.5 : 0.005
        guard converted.isFinite, abs(converted) >= threshold else { return "\(sym)0" }
        if !currency.usesZeroDecimals {
            let mag = abs(converted)
            let roundedCents = (mag * 100).rounded()
            let whole = (roundedCents / 100).rounded()
            if roundedCents < 1000, abs(roundedCents - whole * 100) < 0.5 {
                let sign = converted < 0 ? "-" : ""
                return String(format: "%@%@%.0f", sign, sym, whole)
            }
        }
        return Fmt.amountCompact(converted, currency: currency)
    }

    public static func overageLabel(
        _ overageUSD: Double,
        currencyContext: CurrencyDisplayContext = .usdFallback,
        chinese: Bool = prefersChinese
    ) -> String {
        let formatted = cap(max(0, overageUSD), currencyContext: currencyContext)
        return chinese ? "超出 +\(formatted)" : "+\(formatted) over"
    }

    public static func statusSummary(
        for evaluation: SpendBudgetEvaluation,
        currencyContext: CurrencyDisplayContext = .usdFallback,
        chinese: Bool = prefersChinese
    ) -> String {
        if evaluation.severity == .overage {
            let over = overageLabel(
                evaluation.overageUSD,
                currencyContext: currencyContext,
                chinese: chinese
            )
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
            currencyContext: currencyContext,
            chinese: chinese
        )
        return "\(usedText) · \(paceText)"
    }

    private static func paceLabel(
        for pace: SpendBudgetPace,
        severity: SpendBudgetSeverity,
        overageUSD: Double,
        currencyContext: CurrencyDisplayContext,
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
            return overageLabel(overageUSD, currencyContext: currencyContext, chinese: chinese)
        }
    }

    public static func agentCapBadgeText(
        for evaluation: SpendBudgetEvaluation,
        currencyContext: CurrencyDisplayContext = .usdFallback,
        chinese: Bool = prefersChinese
    ) -> String {
        let capPrefix = "\(L("Cap", chinese: chinese)) \(cap(evaluation.capUSD, currencyContext: currencyContext))"
        if evaluation.severity == .overage {
            let over = overageLabel(evaluation.overageUSD, currencyContext: currencyContext, chinese: chinese)
            return "\(capPrefix) · \(over)"
        }
        return "\(capPrefix) · \(evaluation.percentUsed)%"
    }

    public static func sampleCapAmount(for currency: SubscriptionCurrency) -> String {
        let converted = ExchangeRateTable.fallback.convertFromUSD(100, to: currency)
        if currency.usesZeroDecimals {
            let rounded = max(100, (converted / 100).rounded() * 100)
            return String(format: "%.0f", rounded)
        }
        return "100"
    }

    public static func breachTitle(
        for breach: SpendBudgetBreach,
        agentDisplayName: (String) -> String = { $0.capitalized },
        chinese: Bool = prefersChinese
    ) -> String {
        let isOverage = breach.severity == .overage
        switch breach.scope {
        case .daily:
            return isOverage
                ? L("Daily budget exceeded", chinese: chinese)
                : L("Daily budget near cap", chinese: chinese)
        case .monthly:
            return isOverage
                ? L("Monthly budget exceeded", chinese: chinese)
                : L("Monthly budget near cap", chinese: chinese)
        case let .agent(agentKey):
            let name = agentDisplayName(agentKey)
            if chinese {
                return isOverage
                    ? "\(name) 本月预算已超出"
                    : "\(name) 本月预算接近上限"
            }
            return isOverage
                ? "\(name) monthly budget exceeded"
                : "\(name) monthly budget near cap"
        }
    }

    public static func breachDetail(
        for breach: SpendBudgetBreach,
        currencyContext: CurrencyDisplayContext = .usdFallback,
        chinese: Bool = prefersChinese
    ) -> String {
        let eval = breach.evaluation
        let spentText = Fmt.currency(
            eval.spentUSD,
            currency: currencyContext.currency,
            exchangeRates: currencyContext.exchangeRates
        )
        let capText = cap(eval.capUSD, currencyContext: currencyContext)
        if eval.severity == .overage {
            let over = overageLabel(
                eval.overageUSD,
                currencyContext: currencyContext,
                chinese: chinese
            )
            return chinese
                ? "\(spentText) / \(capText) · 已用 \(eval.percentUsed)% · \(over)"
                : "\(spentText) / \(capText) · \(eval.percentUsed)% used · \(over)"
        }
        return chinese
            ? "\(spentText) / \(capText) · 已用 \(eval.percentUsed)% · 接近上限"
            : "\(spentText) / \(capText) · \(eval.percentUsed)% used · Near cap"
    }

    public static func menuBarReadout(
        todaySpendUSD: Double?,
        monthSpendUSD: Double?,
        settings: QuotaDisplaySettings,
        currencyContext: CurrencyDisplayContext = .usdFallback
    ) -> String {
        if let monthlyCap = SpendBudgetSanitizer.sanitizeCapUSD(settings.monthlySpendCapUSD),
           let monthSpendUSD, monthSpendUSD.isFinite
        {
            let spent = compactMenuBar(max(0, monthSpendUSD), currencyContext: currencyContext)
            let capText = compactMenuBar(monthlyCap, currencyContext: currencyContext)
            return "\(spent)/\(capText)"
        }
        if let dailyCap = SpendBudgetSanitizer.sanitizeCapUSD(settings.dailySpendCapUSD),
           let todaySpendUSD, todaySpendUSD.isFinite
        {
            let spent = compactMenuBar(max(0, todaySpendUSD), currencyContext: currencyContext)
            let capText = compactMenuBar(dailyCap, currencyContext: currencyContext)
            return "\(spent)/\(capText)"
        }
        if let todaySpendUSD, todaySpendUSD.isFinite {
            return compactMenuBar(max(0, todaySpendUSD), currencyContext: currencyContext)
        }
        return "—"
    }

    public static func menuBarAccessibilitySummary(
        todaySpendUSD: Double?,
        monthSpendUSD: Double?,
        settings: QuotaDisplaySettings,
        currencyContext: CurrencyDisplayContext = .usdFallback,
        chinese: Bool = prefersChinese
    ) -> String? {
        if let monthlyCap = SpendBudgetSanitizer.sanitizeCapUSD(settings.monthlySpendCapUSD),
           let monthSpendUSD, monthSpendUSD.isFinite,
           let eval = SpendBudgetEvaluator.evaluate(spentUSD: monthSpendUSD, capUSD: monthlyCap, period: .month)
        {
            return monthlyAccessibilityText(eval: eval, currencyContext: currencyContext, chinese: chinese)
        }
        if let dailyCap = SpendBudgetSanitizer.sanitizeCapUSD(settings.dailySpendCapUSD),
           let todaySpendUSD, todaySpendUSD.isFinite,
           let eval = SpendBudgetEvaluator.evaluate(spentUSD: todaySpendUSD, capUSD: dailyCap, period: .day)
        {
            return dailyAccessibilityText(eval: eval, currencyContext: currencyContext, chinese: chinese)
        }
        guard settings.readoutMode == .spend, let todaySpendUSD, todaySpendUSD.isFinite else { return nil }
        let formatted = Fmt.currency(
            max(0, todaySpendUSD),
            currency: currencyContext.currency,
            exchangeRates: currencyContext.exchangeRates
        )
        return chinese ? "今日花费 \(formatted)" : "today spend \(formatted)"
    }

    private static func monthlyAccessibilityText(
        eval: SpendBudgetEvaluation,
        currencyContext: CurrencyDisplayContext,
        chinese: Bool
    ) -> String {
        let spent = Fmt.currency(
            eval.spentUSD,
            currency: currencyContext.currency,
            exchangeRates: currencyContext.exchangeRates
        )
        let capText = cap(eval.capUSD, currencyContext: currencyContext)
        if eval.severity == .overage {
            let over = overageLabel(eval.overageUSD, currencyContext: currencyContext, chinese: chinese)
            return chinese
                ? "本月花费 \(spent) / \(capText)（\(over)）"
                : "monthly spend \(spent) of \(capText) (\(over))"
        }
        return chinese
            ? "本月花费 \(spent) / \(capText)（已用 \(eval.percentUsed)%）"
            : "monthly spend \(spent) of \(capText) (\(eval.percentUsed)% used)"
    }

    private static func dailyAccessibilityText(
        eval: SpendBudgetEvaluation,
        currencyContext: CurrencyDisplayContext,
        chinese: Bool
    ) -> String {
        let spent = Fmt.currency(
            eval.spentUSD,
            currency: currencyContext.currency,
            exchangeRates: currencyContext.exchangeRates
        )
        let capText = cap(eval.capUSD, currencyContext: currencyContext)
        if eval.severity == .overage {
            let over = overageLabel(eval.overageUSD, currencyContext: currencyContext, chinese: chinese)
            return chinese
                ? "今日花费 \(spent) / \(capText)（\(over)）"
                : "daily spend \(spent) of \(capText) (\(over))"
        }
        return chinese
            ? "今日花费 \(spent) / \(capText)（已用 \(eval.percentUsed)%）"
            : "daily spend \(spent) of \(capText) (\(eval.percentUsed)% used)"
    }
}
