import Foundation

/// Pace classification for an active quota window based on window-average burn rate.
public enum QuotaPaceTier: String, Equatable, Sendable {
    case runningHot
    case onTrack
    case roomToSpare

    /// Higher urgency sorts first when selecting a provider-level badge.
    public var urgencyRank: Int {
        switch self {
        case .runningHot: 2
        case .onTrack: 1
        case .roomToSpare: 0
        }
    }
}

/// Stateless evaluation of a single quota window at a point in time.
public struct QuotaPaceAssessment: Equatable, Sendable {
    public let elapsedFraction: Double
    public let remainingTimeFraction: Double
    public let remainingFraction: Double
    public let usedFraction: Double
    public let timeUntilReset: TimeInterval
    public let paceRatio: Double?
    public let tier: QuotaPaceTier?
    public let projectedDepletionInterval: TimeInterval?
    public let projectedDepletionDate: Date?
    public let shortfallBeforeReset: TimeInterval?
    public let isExhausted: Bool
    public let lastsUntilReset: Bool

    public init(
        elapsedFraction: Double,
        remainingTimeFraction: Double,
        remainingFraction: Double,
        usedFraction: Double,
        timeUntilReset: TimeInterval,
        paceRatio: Double?,
        tier: QuotaPaceTier?,
        projectedDepletionInterval: TimeInterval?,
        projectedDepletionDate: Date?,
        shortfallBeforeReset: TimeInterval?,
        isExhausted: Bool,
        lastsUntilReset: Bool
    ) {
        self.elapsedFraction = elapsedFraction
        self.remainingTimeFraction = remainingTimeFraction
        self.remainingFraction = remainingFraction
        self.usedFraction = usedFraction
        self.timeUntilReset = timeUntilReset
        self.paceRatio = paceRatio
        self.tier = tier
        self.projectedDepletionInterval = projectedDepletionInterval
        self.projectedDepletionDate = projectedDepletionDate
        self.shortfallBeforeReset = shortfallBeforeReset
        self.isExhausted = isExhausted
        self.lastsUntilReset = lastsUntilReset
    }

    public var hasElapsedMarker: Bool {
        elapsedFraction >= QuotaPaceCalculator.minElapsedFraction && elapsedFraction <= 0.995
    }

    public var hasProjection: Bool {
        tier != nil
    }
}

/// Stateless calculator deriving window-average pace and projected depletion time.
public enum QuotaPaceCalculator {
    public static let minElapsedFraction: Double = 0.03
    public static let runningHotRatio: Double = 1.05
    public static let roomToSpareRatio: Double = 0.80
    public static let minReportableShortfall: TimeInterval = 60

    public static func evaluate(
        remainingPercent: Double?,
        resetsAt: Date?,
        windowDuration: TimeInterval?,
        now: Date = Date()
    ) -> QuotaPaceAssessment? {
        guard let remainingPercent, remainingPercent.isFinite, let resetsAt, let windowDuration,
              windowDuration.isFinite,
              windowDuration > 0 else { return nil }

        let timeUntilReset = resetsAt.timeIntervalSince(now)
        guard timeUntilReset > 0 else { return nil }

        let elapsed = max(0, min(windowDuration, windowDuration - timeUntilReset))
        let elapsedFraction = min(max(elapsed / windowDuration, 0), 1)
        let remainingFraction = min(max(remainingPercent / 100.0, 0), 1)
        let usedFraction = 1.0 - remainingFraction
        let isExhausted = remainingFraction <= 1e-6

        guard elapsedFraction >= minElapsedFraction, usedFraction > 1e-6 else {
            return QuotaPaceAssessment(
                elapsedFraction: elapsedFraction,
                remainingTimeFraction: 1.0 - elapsedFraction,
                remainingFraction: remainingFraction,
                usedFraction: usedFraction,
                timeUntilReset: timeUntilReset,
                paceRatio: nil,
                tier: nil,
                projectedDepletionInterval: nil,
                projectedDepletionDate: nil,
                shortfallBeforeReset: nil,
                isExhausted: isExhausted,
                lastsUntilReset: false
            )
        }

        let input = ProjectionInput(
            elapsed: elapsed,
            elapsedFraction: elapsedFraction,
            remainingFraction: remainingFraction,
            usedFraction: usedFraction,
            timeUntilReset: timeUntilReset,
            isExhausted: isExhausted,
            now: now
        )
        return computeProjection(input)
    }

    private struct ProjectionInput {
        let elapsed: TimeInterval
        let elapsedFraction: Double
        let remainingFraction: Double
        let usedFraction: Double
        let timeUntilReset: TimeInterval
        let isExhausted: Bool
        let now: Date
    }

    private static func computeProjection(_ input: ProjectionInput) -> QuotaPaceAssessment {
        let paceRatio = input.usedFraction / input.elapsedFraction
        let tier: QuotaPaceTier = if input.isExhausted || paceRatio > runningHotRatio {
            .runningHot
        } else if paceRatio < roomToSpareRatio {
            .roomToSpare
        } else {
            .onTrack
        }

        let projectedDepletionInterval = input.isExhausted ? 0 : (input.remainingFraction * input.elapsed) / input
            .usedFraction
        let projectedDepletionDate = input.now.addingTimeInterval(projectedDepletionInterval)
        let rawShortfall = input.timeUntilReset - projectedDepletionInterval
        let hasMeaningfulShortfall = input.isExhausted || rawShortfall >= minReportableShortfall
        let shortfallBeforeReset: TimeInterval? = hasMeaningfulShortfall ? max(0, rawShortfall) : nil

        return QuotaPaceAssessment(
            elapsedFraction: input.elapsedFraction,
            remainingTimeFraction: 1.0 - input.elapsedFraction,
            remainingFraction: input.remainingFraction,
            usedFraction: input.usedFraction,
            timeUntilReset: input.timeUntilReset,
            paceRatio: paceRatio,
            tier: tier,
            projectedDepletionInterval: projectedDepletionInterval,
            projectedDepletionDate: projectedDepletionDate,
            shortfallBeforeReset: shortfallBeforeReset,
            isExhausted: input.isExhausted,
            lastsUntilReset: !hasMeaningfulShortfall
        )
    }

    public static func evaluate(metric: QuotaMetricItem, now: Date = Date()) -> QuotaPaceAssessment? {
        evaluate(
            remainingPercent: metric.remainingPercent,
            resetsAt: metric.resetsAt,
            windowDuration: metric.windowDuration,
            now: now
        )
    }

    public static func evaluateSession(for quota: ProviderQuota, now: Date = Date()) -> QuotaPaceAssessment? {
        evaluate(
            remainingPercent: quota.sessionRemainingPercent,
            resetsAt: quota.sessionResetsAt,
            windowDuration: quota.sessionWindowDuration,
            now: now
        )
    }

    public static func evaluateWeekly(for quota: ProviderQuota, now: Date = Date()) -> QuotaPaceAssessment? {
        evaluate(
            remainingPercent: quota.weeklyRemainingPercent,
            resetsAt: quota.weeklyResetsAt,
            windowDuration: quota.weeklyWindowDuration,
            now: now
        )
    }

    public static func dominantTier(for quota: ProviderQuota, now: Date = Date()) -> QuotaPaceTier? {
        let tiers = quota.metrics.compactMap { evaluate(metric: $0, now: now)?.tier }
        return tiers.max { $0.urgencyRank < $1.urgencyRank }
    }
}
