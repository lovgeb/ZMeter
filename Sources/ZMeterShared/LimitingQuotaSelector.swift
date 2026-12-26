import Foundation
import ZMeterCore

/// Quota window kind selected for menu bar display.
public enum QuotaWindowKind: String, Codable, Equatable, Hashable, Sendable {
    case session
    case weekly

    /// Deterministic ordering for tie-breaking (session before weekly).
    var tieBreakOrder: Int {
        switch self {
        case .session: 0
        case .weekly: 1
        }
    }
}

/// Winning provider and quota window chosen by `LimitingQuotaSelector`.
public struct LimitingQuotaSelection: Equatable, Sendable {
    public enum UrgencyTier: Int, Comparable, Equatable, Sendable {
        case remainingPercent = 0
        case predictedShortfall = 1
        case exhausted = 2

        public static func < (lhs: UrgencyTier, rhs: UrgencyTier) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    public let providerKey: String
    public let providerName: String
    public let window: QuotaWindowKind
    public let tier: UrgencyTier
    public let remainingPercent: Double
    public let resetsAt: Date?
    public let projectedDepletionDate: Date?
    public let projectedDepletionInterval: TimeInterval?
    public let assessment: QuotaPaceAssessment?

    public init(
        providerKey: String,
        providerName: String,
        window: QuotaWindowKind,
        tier: UrgencyTier,
        remainingPercent: Double,
        resetsAt: Date?,
        projectedDepletionDate: Date?,
        projectedDepletionInterval: TimeInterval?,
        assessment: QuotaPaceAssessment?
    ) {
        self.providerKey = providerKey
        self.providerName = providerName
        self.window = window
        self.tier = tier
        self.remainingPercent = remainingPercent
        self.resetsAt = resetsAt
        self.projectedDepletionDate = projectedDepletionDate
        self.projectedDepletionInterval = projectedDepletionInterval
        self.assessment = assessment
    }
}

/// Pace-weighted limiting quota selector with deterministic hysteresis.
public enum LimitingQuotaSelector {
    /// Minimum wall-clock depletion lead required for a challenger in the
    /// `.predictedShortfall` tier to unseat the incumbent selection.
    public static let depletionHysteresisInterval: TimeInterval = 10 * 60

    /// Minimum remaining-percentage gap required for a challenger in the
    /// `.remainingPercent` tier to unseat the incumbent selection.
    public static let remainingPercentHysteresisMargin: Double = 3.0

    private static let exhaustedPercentThreshold: Double = 1e-4

    /// Evaluates all visible window-quota providers and selects the most
    /// constrained `(provider, window)` pair, applying hysteresis relative to
    /// `previous` when the incumbent remains eligible.
    public static func select(
        from quotas: [ProviderQuota],
        hiddenProviderKeys: [String] = [],
        previous: LimitingQuotaSelection? = nil,
        now: Date = Date(),
        paceSchedule: QuotaPaceSchedule? = nil
    ) -> LimitingQuotaSelection? {
        let hiddenSet = Set(
            hiddenProviderKeys
                .map { QuotaParser.canonicalKey(for: $0) }
                .filter { !$0.isEmpty }
        )
        let eligible = uniqueEligibleWindowQuotas(from: quotas, hiddenSet: hiddenSet)
        let candidates = eligible.flatMap { buildCandidates(for: $0, now: now, paceSchedule: paceSchedule) }
        guard let challenger = candidates.min(by: isHigherPriority) else {
            return nil
        }

        guard let previous,
              let incumbent = candidates.first(where: {
                  $0.providerKey == previous.providerKey && $0.window == previous.window
              }) else { return challenger }

        if challenger.providerKey == incumbent.providerKey, challenger.window == incumbent.window {
            return incumbent
        }

        return shouldUnseat(incumbent: incumbent, with: challenger) ? challenger : incumbent
    }

    private static func uniqueEligibleWindowQuotas(
        from quotas: [ProviderQuota],
        hiddenSet: Set<String>
    ) -> [ProviderQuota] {
        var result: [ProviderQuota] = []
        var seen = Set<String>()
        for quota in quotas where quota.hasWindowQuota && !hiddenSet.contains(quota.canonicalKey) {
            if seen.insert(quota.canonicalKey).inserted {
                result.append(quota)
            }
        }
        return result
    }

    private static func buildCandidates(
        for quota: ProviderQuota,
        now: Date,
        paceSchedule: QuotaPaceSchedule?
    ) -> [LimitingQuotaSelection] {
        var result: [LimitingQuotaSelection] = []
        if let session = makeCandidate(
            quota: quota,
            window: .session,
            remainingPercent: quota.sessionRemainingPercent,
            resetsAt: quota.sessionResetsAt,
            assessment: QuotaPaceCalculator.evaluateSession(for: quota, now: now, schedule: paceSchedule)
        ) {
            result.append(session)
        }
        if let weekly = makeCandidate(
            quota: quota,
            window: .weekly,
            remainingPercent: quota.weeklyRemainingPercent,
            resetsAt: quota.weeklyResetsAt,
            assessment: QuotaPaceCalculator.evaluateWeekly(for: quota, now: now, schedule: paceSchedule)
        ) {
            result.append(weekly)
        }
        return result
    }

    private static func makeCandidate(
        quota: ProviderQuota,
        window: QuotaWindowKind,
        remainingPercent: Double?,
        resetsAt: Date?,
        assessment: QuotaPaceAssessment?
    ) -> LimitingQuotaSelection? {
        guard let remainingPercent, remainingPercent.isFinite else { return nil }
        let clamped = min(max(remainingPercent, 0), 100)
        let isExhausted = assessment?.isExhausted == true || clamped <= exhaustedPercentThreshold
        let hasShortfall = assessment?.hasProjection == true
            && assessment?.shortfallBeforeReset != nil
            && assessment?.projectedDepletionDate != nil
        let tier: LimitingQuotaSelection.UrgencyTier = if isExhausted {
            .exhausted
        } else if hasShortfall {
            .predictedShortfall
        } else {
            .remainingPercent
        }

        return LimitingQuotaSelection(
            providerKey: quota.canonicalKey,
            providerName: quota.provider,
            window: window,
            tier: tier,
            remainingPercent: clamped,
            resetsAt: resetsAt,
            projectedDepletionDate: tier == .predictedShortfall ? assessment?.projectedDepletionDate : nil,
            projectedDepletionInterval: tier == .predictedShortfall ? assessment?.projectedDepletionInterval : nil,
            assessment: assessment
        )
    }

    private static func isHigherPriority(
        _ lhs: LimitingQuotaSelection,
        than rhs: LimitingQuotaSelection
    ) -> Bool {
        if lhs.tier != rhs.tier {
            return lhs.tier > rhs.tier
        }

        switch lhs.tier {
        case .exhausted:
            return tieBreak(lhs, rhs)
        case .predictedShortfall:
            let lhsDate = lhs.projectedDepletionDate
            let rhsDate = rhs.projectedDepletionDate
            if let lhsDate, let rhsDate, lhsDate != rhsDate {
                return lhsDate < rhsDate
            }
            if lhs.remainingPercent != rhs.remainingPercent {
                return lhs.remainingPercent < rhs.remainingPercent
            }
            return tieBreak(lhs, rhs)
        case .remainingPercent:
            if lhs.remainingPercent != rhs.remainingPercent {
                return lhs.remainingPercent < rhs.remainingPercent
            }
            return tieBreak(lhs, rhs)
        }
    }

    private static func tieBreak(
        _ lhs: LimitingQuotaSelection,
        _ rhs: LimitingQuotaSelection
    ) -> Bool {
        if lhs.providerKey != rhs.providerKey {
            return lhs.providerKey < rhs.providerKey
        }
        return lhs.window.tieBreakOrder < rhs.window.tieBreakOrder
    }

    private static func shouldUnseat(
        incumbent: LimitingQuotaSelection,
        with challenger: LimitingQuotaSelection
    ) -> Bool {
        if challenger.tier != incumbent.tier {
            return challenger.tier > incumbent.tier
        }

        switch challenger.tier {
        case .exhausted:
            return false
        case .predictedShortfall:
            guard let incDate = incumbent.projectedDepletionDate,
                  let chalDate = challenger.projectedDepletionDate else { return false }
            return incDate.timeIntervalSince(chalDate) >= depletionHysteresisInterval
        case .remainingPercent:
            return incumbent.remainingPercent - challenger.remainingPercent >= remainingPercentHysteresisMargin
        }
    }
}
