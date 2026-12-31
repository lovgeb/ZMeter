import Foundation

/// Canonical WidgetKit kind identifiers shared between the host ZMeter app
/// and the ZMeterWidget extension.
public enum ZMeterWidgetKind {
    public static let quota = "com.zmeter.menubar.widget.quota"
    public static let usageHistory = "com.zmeter.menubar.widget.history"
    public static let spendBudget = "com.zmeter.menubar.widget.spend"
    public static let burnDown = "com.zmeter.menubar.widget.burndown"
    public static let providerSwitcher = "com.zmeter.menubar.widget.switcher"

    public static let allKinds: [String] = [
        quota,
        usageHistory,
        spendBudget,
        burnDown,
        providerSwitcher
    ]
}

/// Compact daily token bar persisted inside `WidgetSnapshot` for the Usage History widget.
public struct WidgetDailyUsageBar: Codable, Equatable, Identifiable, Sendable {
    public var id: String { date }
    public let date: String
    public let totalTokens: Int
    public let estimatedCostUSD: Double?

    public init(date: String, totalTokens: Int, estimatedCostUSD: Double? = nil) {
        self.date = date
        self.totalTokens = max(0, totalTokens)
        if let cost = estimatedCostUSD, cost.isFinite, cost >= 0 {
            self.estimatedCostUSD = cost
        } else {
            self.estimatedCostUSD = nil
        }
    }
}

/// Codable projection of `SpendBudgetEvaluation` for WidgetKit rendering.
public struct WidgetSpendBudgetEvaluation: Codable, Equatable, Sendable {
    public let period: SpendBudgetPeriod
    public let spentUSD: Double
    public let capUSD: Double
    public let clampedProgress: Double
    public let percentUsed: Int
    public let remainingUSD: Double
    public let overageUSD: Double
    public let severity: SpendBudgetSeverity
    public let pace: SpendBudgetPace?
    public let hasPartialCostCoverage: Bool

    public init(
        period: SpendBudgetPeriod,
        spentUSD: Double,
        capUSD: Double,
        clampedProgress: Double,
        percentUsed: Int,
        remainingUSD: Double,
        overageUSD: Double,
        severity: SpendBudgetSeverity,
        pace: SpendBudgetPace?,
        hasPartialCostCoverage: Bool
    ) {
        self.period = period
        self.spentUSD = spentUSD.isFinite ? max(0, spentUSD) : 0
        self.capUSD = capUSD.isFinite ? max(0, capUSD) : 0
        self.clampedProgress = clampedProgress.isFinite ? min(max(clampedProgress, 0), 1) : 0
        self.percentUsed = max(0, percentUsed)
        self.remainingUSD = remainingUSD.isFinite ? max(0, remainingUSD) : 0
        self.overageUSD = overageUSD.isFinite ? max(0, overageUSD) : 0
        self.severity = severity
        self.pace = pace
        self.hasPartialCostCoverage = hasPartialCostCoverage
    }

    public init(evaluation: SpendBudgetEvaluation) {
        self.init(
            period: evaluation.period,
            spentUSD: evaluation.spentUSD,
            capUSD: evaluation.capUSD,
            clampedProgress: evaluation.clampedProgress,
            percentUsed: evaluation.percentUsed,
            remainingUSD: evaluation.remainingUSD,
            overageUSD: evaluation.overageUSD,
            severity: evaluation.severity,
            pace: evaluation.pace,
            hasPartialCostCoverage: evaluation.hasPartialCostCoverage
        )
    }
}

/// Compact resolved currency display metadata persisted inside `WidgetSnapshot`
/// so WidgetKit formats spend and budget caps without serializing the full FX rate table.
public struct WidgetCurrencyContext: Codable, Equatable, Hashable, Sendable {
    public let currency: SubscriptionCurrency
    public let usdToCurrencyRate: Double

    public static let usdFallback = WidgetCurrencyContext(currency: .usd, usdToCurrencyRate: 1.0)

    public init(currency: SubscriptionCurrency = .usd, usdToCurrencyRate: Double) {
        self.currency = currency
        if currency == .usd {
            self.usdToCurrencyRate = 1.0
        } else if ExchangeRateTable.isValidRate(usdToCurrencyRate) {
            self.usdToCurrencyRate = usdToCurrencyRate
        } else {
            self.usdToCurrencyRate = ExchangeRateTable.bundledRates[currency] ?? 1.0
        }
    }

    public init(displayContext: CurrencyDisplayContext) {
        self.init(
            currency: displayContext.currency,
            usdToCurrencyRate: displayContext.exchangeRates.rate(for: displayContext.currency)
        )
    }

    public var displayContext: CurrencyDisplayContext {
        if currency == .usd {
            return .usdFallback
        }
        let table = ExchangeRateTable(
            base: .usd,
            rates: [currency: usdToCurrencyRate],
            updatedAt: nil,
            source: .cached
        )
        return CurrencyDisplayContext(currency: currency, exchangeRates: table)
    }
}

/// Daily and monthly USD spend totals and budget evaluations persisted for the Spend Budget widget.
public struct WidgetSpendBudgetSummary: Codable, Equatable, Sendable {
    public let dailySpentUSD: Double
    public let monthlySpentUSD: Double
    public let dailyEvaluation: WidgetSpendBudgetEvaluation?
    public let monthlyEvaluation: WidgetSpendBudgetEvaluation?
    public let hasPartialCostCoverage: Bool

    public init(
        dailySpentUSD: Double,
        monthlySpentUSD: Double,
        dailyEvaluation: WidgetSpendBudgetEvaluation? = nil,
        monthlyEvaluation: WidgetSpendBudgetEvaluation? = nil,
        hasPartialCostCoverage: Bool = false
    ) {
        self.dailySpentUSD = dailySpentUSD.isFinite ? max(0, dailySpentUSD) : 0
        self.monthlySpentUSD = monthlySpentUSD.isFinite ? max(0, monthlySpentUSD) : 0
        self.dailyEvaluation = dailyEvaluation
        self.monthlyEvaluation = monthlyEvaluation
        self.hasPartialCostCoverage = hasPartialCostCoverage
    }
}

/// Deterministic downsampler capping burndown points per provider window to keep
/// serialized `WidgetSnapshot` payloads compact and within WidgetKit memory limits.
public enum WidgetQuotaBurndownDownsampler {
    public static let maxPointsPerWindow = 48

    public static func downsample(
        _ samples: [QuotaHistorySample],
        maxPoints: Int = WidgetQuotaBurndownDownsampler.maxPointsPerWindow
    ) -> [QuotaHistorySample] {
        guard maxPoints > 0, !samples.isEmpty else { return [] }
        guard samples.count > maxPoints else { return samples }
        if maxPoints == 1 {
            return samples.last.map { [$0] } ?? []
        }
        if maxPoints == 2 {
            guard let first = samples.first, let last = samples.last else { return [] }
            return [first, last]
        }

        let lastIndex = samples.count - 1
        var selectedIndices: [Int] = []
        selectedIndices.reserveCapacity(maxPoints)
        var previousIndex = -1

        for step in 0 ..< maxPoints {
            let targetIndex: Int
            if step == 0 {
                targetIndex = 0
            } else if step == maxPoints - 1 {
                targetIndex = lastIndex
            } else {
                let raw = Double(step) * Double(lastIndex) / Double(maxPoints - 1)
                let rounded = Int(raw.rounded())
                let minAllowed = previousIndex + 1
                let maxAllowed = lastIndex - (maxPoints - 1 - step)
                targetIndex = min(max(rounded, minAllowed), maxAllowed)
            }
            selectedIndices.append(targetIndex)
            previousIndex = targetIndex
        }

        return selectedIndices.map { samples[$0] }
    }
}

/// Downsampled active-cycle burndown series for one provider window persisted in `WidgetSnapshot`.
public struct WidgetQuotaBurndownSeries: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(providerKey):\(window.rawValue)" }
    public let providerKey: String
    public let window: QuotaHistoryWindow
    public let resetsAt: Date?
    public let windowDuration: TimeInterval?
    public let samples: [QuotaHistorySample]
    public let lastCapturedAt: Date?

    public init(
        providerKey: String,
        window: QuotaHistoryWindow,
        resetsAt: Date?,
        windowDuration: TimeInterval?,
        samples: [QuotaHistorySample],
        lastCapturedAt: Date? = nil,
        maxPoints: Int = WidgetQuotaBurndownDownsampler.maxPointsPerWindow
    ) {
        self.providerKey = QuotaParser.accountKey(for: providerKey)
        self.window = window
        self.resetsAt = resetsAt
        self.windowDuration = QuotaWindowDuration.sanitized(windowDuration)
        self.samples = WidgetQuotaBurndownDownsampler.downsample(samples, maxPoints: maxPoints)
        self.lastCapturedAt = lastCapturedAt ?? self.samples.last?.capturedAt
    }
}
