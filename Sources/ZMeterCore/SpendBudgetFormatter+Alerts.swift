import Foundation

public extension SpendBudgetFormatter {
    static func sampleCapAmount(for currency: SubscriptionCurrency) -> String {
        let converted = ExchangeRateTable.fallback.convertFromUSD(100, to: currency)
        if currency.usesZeroDecimals {
            let rounded = max(100, (converted / 100).rounded() * 100)
            return String(format: "%.0f", rounded)
        }
        return "100"
    }

    static func breachTitle(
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

    static func breachDetail(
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
}
