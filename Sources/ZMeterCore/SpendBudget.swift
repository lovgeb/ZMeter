import Foundation

/// Threshold classification for a spend budget cap evaluation.
public enum SpendBudgetSeverity: String, Codable, Equatable, Hashable, Sendable {
    case normal
    case warning
    case overage
}

/// Supported spend budget cap periods.
public enum SpendBudgetPeriod: String, Codable, Equatable, Hashable, Sendable {
    case day
    case month
}

/// Pacing classification relative to elapsed time in the current budget period.
public enum SpendBudgetPace: String, Codable, Equatable, Hashable, Sendable {
    case onPace
    case aheadOfPace
    case overBudget
}

/// Result of comparing estimated USD spend against a configured USD budget cap.
public struct SpendBudgetEvaluation: Equatable, Sendable {
    public let period: SpendBudgetPeriod
    public let spentUSD: Double
    public let capUSD: Double
    public let utilization: Double
    public let clampedProgress: Double
    public let percentUsed: Int
    public let overageUSD: Double
    public let remainingUSD: Double
    public let severity: SpendBudgetSeverity
    public let pace: SpendBudgetPace?
    public let hasPartialCostCoverage: Bool

    public init(
        period: SpendBudgetPeriod,
        spentUSD: Double,
        capUSD: Double,
        utilization: Double,
        clampedProgress: Double,
        percentUsed: Int,
        overageUSD: Double,
        remainingUSD: Double,
        severity: SpendBudgetSeverity,
        pace: SpendBudgetPace?,
        hasPartialCostCoverage: Bool
    ) {
        self.period = period
        self.spentUSD = spentUSD
        self.capUSD = capUSD
        self.utilization = utilization
        self.clampedProgress = clampedProgress
        self.percentUsed = percentUsed
        self.overageUSD = overageUSD
        self.remainingUSD = remainingUSD
        self.severity = severity
        self.pace = pace
        self.hasPartialCostCoverage = hasPartialCostCoverage
    }
}

/// Sanitization and parsing helpers for USD spend budget caps.
public enum SpendBudgetSanitizer {
    public static let minCapUSD: Double = 0.01
    public static let maxCapUSD: Double = 1_000_000_000

    public static func sanitizeCapUSD(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value >= 0.005 else { return nil }
        let clamped = min(value, maxCapUSD)
        let rounded = (clamped * 100).rounded() / 100
        return rounded >= minCapUSD ? rounded : nil
    }

    public static func sanitizeAgentCapsUSD(_ raw: [String: Double]) -> [String: Double] {
        var result: [String: Double] = [:]
        let orderedKeys = raw.keys.sorted { lhs, rhs in
            let lhsCanonical = SubscriptionAttribution.canonicalKey(for: lhs) == lhs
            let rhsCanonical = SubscriptionAttribution.canonicalKey(for: rhs) == rhs
            if lhsCanonical != rhsCanonical {
                return lhsCanonical
            }
            return lhs < rhs
        }
        for rawKey in orderedKeys {
            let key = SubscriptionAttribution.canonicalKey(for: rawKey)
            guard !key.isEmpty, result[key] == nil,
                  let sanitized = sanitizeCapUSD(raw[rawKey]) else { continue }
            result[key] = sanitized
        }
        return result
    }

    public static func parseCapUSD(_ raw: String) -> Double? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("$") {
            trimmed.removeFirst()
            trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trimmed.isEmpty, !trimmed.hasPrefix("-"), !trimmed.hasPrefix("+"),
              let parsed = SubscriptionFmt.parseAmount(trimmed), parsed > 0 else { return nil }
        return sanitizeCapUSD(parsed)
    }
}

/// Evaluates period-level and per-agent estimated USD spend against configured USD caps.
public enum SpendBudgetEvaluator {
    public static let warningThreshold: Double = 0.75
    public static let overageEpsilonUSD: Double = 0.005

    public static func evaluate(
        spentUSD: Double,
        capUSD: Double,
        period: SpendBudgetPeriod,
        hasPartialCostCoverage: Bool = false,
        pace: SpendBudgetPace? = nil
    ) -> SpendBudgetEvaluation? {
        guard let sanitizedCap = SpendBudgetSanitizer.sanitizeCapUSD(capUSD) else { return nil }
        let safeSpent = spentUSD.isFinite ? max(0, spentUSD) : 0
        let utilization = safeSpent / sanitizedCap
        let clampedProgress = min(max(utilization, 0), 1)
        let percentUsed = SafeNumerics.safeSaturatingRoundedInt(utilization * 100.0) ?? 0
        let rawOverage = max(0, safeSpent - sanitizedCap)
        let isOverage = rawOverage >= overageEpsilonUSD
        let overageUSD = isOverage ? rawOverage : 0
        let remainingUSD = max(0, sanitizedCap - safeSpent)
        let severity: SpendBudgetSeverity = if isOverage {
            .overage
        } else if utilization >= warningThreshold {
            .warning
        } else {
            .normal
        }
        let resolvedPace: SpendBudgetPace? = isOverage ? .overBudget : pace
        return SpendBudgetEvaluation(
            period: period,
            spentUSD: safeSpent,
            capUSD: sanitizedCap,
            utilization: utilization,
            clampedProgress: clampedProgress,
            percentUsed: percentUsed,
            overageUSD: overageUSD,
            remainingUSD: remainingUSD,
            severity: severity,
            pace: resolvedPace,
            hasPartialCostCoverage: hasPartialCostCoverage
        )
    }

    public static func evaluatePeriod(
        _ period: PeriodSnapshot,
        settings: QuotaDisplaySettings,
        referenceDate: Date? = nil,
        calendar: Calendar = .current
    ) -> SpendBudgetEvaluation? {
        let budgetPeriod: SpendBudgetPeriod
        let configuredCap: Double?
        switch period.period {
        case .day:
            budgetPeriod = .day
            configuredCap = settings.dailySpendCapUSD
        case .month:
            budgetPeriod = .month
            configuredCap = settings.monthlySpendCapUSD
        case .week, .year:
            return nil
        }
        guard let capUSD = SpendBudgetSanitizer.sanitizeCapUSD(configuredCap) else { return nil }
        let safeSpent = period.estimatedCostUSD.isFinite ? max(0, period.estimatedCostUSD) : 0
        let pace = computePace(
            utilization: safeSpent / capUSD,
            period: period,
            budgetPeriod: budgetPeriod,
            referenceDate: referenceDate,
            calendar: calendar
        )
        return evaluate(
            spentUSD: safeSpent,
            capUSD: capUSD,
            period: budgetPeriod,
            hasPartialCostCoverage: period.hasPartialCostCoverage,
            pace: pace
        )
    }

    public static func evaluateAgent(
        _ agentID: String,
        in period: PeriodSnapshot,
        settings: QuotaDisplaySettings
    ) -> SpendBudgetEvaluation? {
        guard period.period == .month,
              let capUSD = settings.monthlySpendCapUSD(forAgent: agentID) else { return nil }
        let usage = period.subscription(for: agentID)
        let spentUSD = usage.bucket.estimatedCostUSD > 0
            ? usage.bucket.estimatedCostUSD
            : period.estimatedCostUSD(forAgent: agentID)
        return evaluate(
            spentUSD: spentUSD,
            capUSD: capUSD,
            period: .month,
            hasPartialCostCoverage: usage.bucket.hasPartialCostCoverage || period.hasPartialCostCoverage
        )
    }

    private static func computePace(
        utilization: Double,
        period: PeriodSnapshot,
        budgetPeriod: SpendBudgetPeriod,
        referenceDate: Date?,
        calendar: Calendar
    ) -> SpendBudgetPace? {
        guard period.offset == 0, let referenceDate else { return nil }
        let elapsedFraction = elapsedPeriodFraction(
            budgetPeriod: budgetPeriod,
            periodStart: period.calendarStartDate,
            referenceDate: referenceDate,
            calendar: calendar
        )
        guard let elapsedFraction, elapsedFraction > 0 else { return .onPace }
        return utilization > elapsedFraction * 1.15 ? .aheadOfPace : .onPace
    }

    private static func elapsedPeriodFraction(
        budgetPeriod: SpendBudgetPeriod,
        periodStart: Date,
        referenceDate: Date,
        calendar: Calendar
    ) -> Double? {
        switch budgetPeriod {
        case .month:
            guard let dayRange = calendar.range(of: .day, in: .month, for: periodStart) else { return nil }
            let totalDays = max(1, dayRange.count)
            let currentDay = max(1, min(totalDays, calendar.component(.day, from: referenceDate)))
            return Double(currentDay) / Double(totalDays)
        case .day:
            let startOfDay = calendar.startOfDay(for: referenceDate)
            let elapsedSeconds = max(0, referenceDate.timeIntervalSince(startOfDay))
            return min(1.0, max(1.0 / 24.0, elapsedSeconds / 86400.0))
        }
    }
}

public extension QuotaDisplaySettings {
    var hasAnySpendCap: Bool {
        dailySpendCapUSD != nil || monthlySpendCapUSD != nil || !agentMonthlySpendCapsUSD.isEmpty
    }

    func monthlySpendCapUSD(forAgent rawKey: String) -> Double? {
        let key = SubscriptionAttribution.canonicalKey(for: rawKey)
        guard !key.isEmpty else { return nil }
        return SpendBudgetSanitizer.sanitizeCapUSD(agentMonthlySpendCapsUSD[key])
    }

    mutating func setDailySpendCapUSD(_ cap: Double?) {
        dailySpendCapUSD = SpendBudgetSanitizer.sanitizeCapUSD(cap)
    }

    mutating func setMonthlySpendCapUSD(_ cap: Double?) {
        monthlySpendCapUSD = SpendBudgetSanitizer.sanitizeCapUSD(cap)
    }

    mutating func setAgentMonthlySpendCapUSD(_ cap: Double?, forAgent rawKey: String) {
        let key = SubscriptionAttribution.canonicalKey(for: rawKey)
        guard !key.isEmpty else { return }
        if let sanitized = SpendBudgetSanitizer.sanitizeCapUSD(cap) {
            agentMonthlySpendCapsUSD[key] = sanitized
        } else {
            agentMonthlySpendCapsUSD.removeValue(forKey: key)
        }
    }
}
