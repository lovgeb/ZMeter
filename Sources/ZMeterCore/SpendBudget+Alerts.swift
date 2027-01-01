import Foundation

public extension SpendBudgetSanitizer {
    static func parseLocalAmount(_ raw: String, currency: SubscriptionCurrency) -> Double? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        trimmed = stripCurrencyPrefix(trimmed, currency: currency)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("-"), !trimmed.hasPrefix("+"),
              let parsed = SubscriptionFmt.parseAmount(trimmed), parsed > 0 else { return nil }
        return parsed
    }

    static func parseCap(
        _ raw: String,
        currencyContext: CurrencyDisplayContext = .usdFallback
    ) -> Double? {
        guard let localAmount = parseLocalAmount(raw, currency: currencyContext.currency) else {
            return nil
        }
        let usdAmount = currencyContext.exchangeRates.convertToUSD(
            localAmount,
            from: currencyContext.currency
        )
        return sanitizeCapUSD(usdAmount)
    }

    private static func stripCurrencyPrefix(_ raw: String, currency: SubscriptionCurrency) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var prefixes: [String] = [
            currency.isoCode,
            currency.symbol.trimmingCharacters(in: .whitespacesAndNewlines),
            currency.displaySymbol.trimmingCharacters(in: .whitespacesAndNewlines)
        ]
        if currency == .cny || currency == .jpy {
            prefixes.append("￥")
        }
        if currency == .usd {
            prefixes.append("$")
        }
        let sortedPrefixes = prefixes
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }
        for prefix in sortedPrefixes {
            if text.count >= prefix.count,
               text.prefix(prefix.count).caseInsensitiveCompare(prefix) == .orderedSame
            {
                text.removeFirst(prefix.count)
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return text
    }
}

/// Identifies which configured spend cap scope triggered a proactive budget alert.
public enum SpendBudgetAlertScope: Codable, Equatable, Hashable, Sendable {
    case daily
    case monthly
    case agent(String)

    public var storageKey: String {
        switch self {
        case .daily:
            "daily"
        case .monthly:
            "monthly"
        case let .agent(key):
            "agent:\(SubscriptionAttribution.canonicalKey(for: key))"
        }
    }

    fileprivate var sortOrder: Int {
        switch self {
        case .monthly: 0
        case .daily: 1
        case .agent: 2
        }
    }
}

/// Deduplication and dismissal key for a budget threshold crossing in a calendar period.
public struct SpendBudgetAlertKey: Codable, Equatable, Hashable, Sendable {
    public let scope: SpendBudgetAlertScope
    public let periodKey: String
    public let severity: SpendBudgetSeverity

    public init(scope: SpendBudgetAlertScope, periodKey: String, severity: SpendBudgetSeverity) {
        self.scope = scope
        self.periodKey = periodKey
        self.severity = severity
    }

    public var identifier: String {
        "\(scope.storageKey)|\(periodKey)|\(severity.rawValue)"
    }
}

/// Active `.warning` or `.overage` spend budget breach evaluated against the current day or month.
public struct SpendBudgetBreach: Equatable, Identifiable, Sendable {
    public let scope: SpendBudgetAlertScope
    public let periodKey: String
    public let evaluation: SpendBudgetEvaluation

    public init(
        scope: SpendBudgetAlertScope,
        periodKey: String,
        evaluation: SpendBudgetEvaluation
    ) {
        self.scope = scope
        self.periodKey = periodKey
        self.evaluation = evaluation
    }

    public var severity: SpendBudgetSeverity {
        evaluation.severity
    }

    public var alertKey: SpendBudgetAlertKey {
        SpendBudgetAlertKey(scope: scope, periodKey: periodKey, severity: severity)
    }

    public var id: String {
        alertKey.identifier
    }
}

public extension SpendBudgetEvaluator {
    static func evaluateCurrentBreaches(
        in snapshot: UsageSnapshot,
        settings: QuotaDisplaySettings,
        referenceDate: Date? = nil
    ) -> [SpendBudgetBreach] {
        let resolvedReferenceDate = referenceDate ?? snapshot.generatedAt
        let calendar = snapshot.calendar
        var breaches: [SpendBudgetBreach] = []

        if let dayBreach = periodBreach(
            snapshot.period(.day, offset: 0),
            scope: .daily,
            settings: settings,
            referenceDate: resolvedReferenceDate,
            calendar: calendar
        ) {
            breaches.append(dayBreach)
        }

        let monthPeriod = snapshot.period(.month, offset: 0)
        if let monthBreach = periodBreach(
            monthPeriod,
            scope: .monthly,
            settings: settings,
            referenceDate: resolvedReferenceDate,
            calendar: calendar
        ) {
            breaches.append(monthBreach)
        }

        breaches.append(contentsOf: agentBreaches(in: monthPeriod, settings: settings))
        return sortBreaches(breaches)
    }

    private static func periodBreach(
        _ period: PeriodSnapshot,
        scope: SpendBudgetAlertScope,
        settings: QuotaDisplaySettings,
        referenceDate: Date,
        calendar: Calendar
    ) -> SpendBudgetBreach? {
        guard let evaluation = evaluatePeriod(
            period,
            settings: settings,
            referenceDate: referenceDate,
            calendar: calendar
        ), evaluation.severity != .normal else { return nil }
        return SpendBudgetBreach(scope: scope, periodKey: period.startKey, evaluation: evaluation)
    }

    private static func agentBreaches(
        in monthPeriod: PeriodSnapshot,
        settings: QuotaDisplaySettings
    ) -> [SpendBudgetBreach] {
        settings.agentMonthlySpendCapsUSD.keys.sorted().compactMap { agentKey in
            guard let evaluation = evaluateAgent(agentKey, in: monthPeriod, settings: settings),
                  evaluation.severity != .normal else { return nil }
            return SpendBudgetBreach(
                scope: .agent(agentKey),
                periodKey: monthPeriod.startKey,
                evaluation: evaluation
            )
        }
    }

    private static func sortBreaches(_ breaches: [SpendBudgetBreach]) -> [SpendBudgetBreach] {
        breaches.sorted { lhs, rhs in
            let lhsRank = lhs.severity == .overage ? 0 : 1
            let rhsRank = rhs.severity == .overage ? 0 : 1
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            if lhs.evaluation.utilization != rhs.evaluation.utilization {
                return lhs.evaluation.utilization > rhs.evaluation.utilization
            }
            if lhs.scope.sortOrder != rhs.scope.sortOrder {
                return lhs.scope.sortOrder < rhs.scope.sortOrder
            }
            return lhs.scope.storageKey < rhs.scope.storageKey
        }
    }
}
