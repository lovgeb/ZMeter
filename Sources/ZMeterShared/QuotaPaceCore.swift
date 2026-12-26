import Foundation
import ZMeterCore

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
    public let usesWorkSchedule: Bool
    public let isOutsideWorkingHours: Bool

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
        lastsUntilReset: Bool,
        usesWorkSchedule: Bool = false,
        isOutsideWorkingHours: Bool = false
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
        self.usesWorkSchedule = usesWorkSchedule
        self.isOutsideWorkingHours = isOutsideWorkingHours
    }

    public var hasElapsedMarker: Bool {
        elapsedFraction >= QuotaPaceCalculator.minElapsedFraction && elapsedFraction <= 0.995
    }

    public var hasProjection: Bool {
        tier != nil
    }
}

/// Input parameters describing a single quota window for pace evaluation.
public struct QuotaPaceWindow: Equatable, Sendable {
    public let remainingPercent: Double?
    public let resetsAt: Date?
    public let windowDuration: TimeInterval?

    public init(
        remainingPercent: Double?,
        resetsAt: Date?,
        windowDuration: TimeInterval?
    ) {
        self.remainingPercent = remainingPercent
        self.resetsAt = resetsAt
        self.windowDuration = windowDuration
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
        now: Date = Date(),
        schedule: QuotaPaceSchedule? = nil
    ) -> QuotaPaceAssessment? {
        evaluate(
            window: QuotaPaceWindow(
                remainingPercent: remainingPercent,
                resetsAt: resetsAt,
                windowDuration: windowDuration
            ),
            now: now,
            schedule: schedule,
            calendar: .current
        )
    }

    public static func evaluate(
        window: QuotaPaceWindow,
        now: Date = Date(),
        schedule: QuotaPaceSchedule? = nil,
        calendar: Calendar = .current
    ) -> QuotaPaceAssessment? {
        guard let remainingPercent = window.remainingPercent, remainingPercent.isFinite,
              let resetsAt = window.resetsAt,
              let windowDuration = window.windowDuration, windowDuration.isFinite,
              windowDuration > 0 else { return nil }

        let timeUntilReset = resetsAt.timeIntervalSince(now)
        guard timeUntilReset > 0 else { return nil }

        let remainingFraction = min(max(remainingPercent / 100.0, 0), 1)
        let usedFraction = 1.0 - remainingFraction
        let isExhausted = remainingFraction <= 1e-6

        if let schedule, schedule.applies(toWindowDuration: windowDuration) {
            let windowStart = resetsAt.addingTimeInterval(-windowDuration)
            let totalWork = QuotaPaceScheduleMath.workingSeconds(
                from: windowStart, to: resetsAt, schedule: schedule, calendar: calendar
            )
            if totalWork > 0 {
                return evaluateScheduled(ScheduleProjectionInput(
                    windowStart: windowStart,
                    resetsAt: resetsAt,
                    totalWorkSeconds: totalWork,
                    remainingFraction: remainingFraction,
                    usedFraction: usedFraction,
                    timeUntilReset: timeUntilReset,
                    isExhausted: isExhausted,
                    now: now,
                    schedule: schedule,
                    calendar: calendar
                ))
            }
        }

        let elapsed = max(0, min(windowDuration, windowDuration - timeUntilReset))
        let elapsedFraction = min(max(elapsed / windowDuration, 0), 1)
        guard elapsedFraction >= minElapsedFraction, usedFraction > 1e-6 else {
            return unprojectedAssessment(
                elapsedFraction: elapsedFraction,
                remainingFraction: remainingFraction,
                usedFraction: usedFraction,
                timeUntilReset: timeUntilReset,
                isExhausted: isExhausted
            )
        }

        return computeProjection(ProjectionInput(
            elapsed: elapsed,
            elapsedFraction: elapsedFraction,
            remainingFraction: remainingFraction,
            usedFraction: usedFraction,
            timeUntilReset: timeUntilReset,
            isExhausted: isExhausted,
            now: now
        ))
    }

    private static func unprojectedAssessment(
        elapsedFraction: Double,
        remainingFraction: Double,
        usedFraction: Double,
        timeUntilReset: TimeInterval,
        isExhausted: Bool
    ) -> QuotaPaceAssessment {
        QuotaPaceAssessment(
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

    public static func evaluate(
        metric: QuotaMetricItem,
        now: Date = Date(),
        schedule: QuotaPaceSchedule? = nil,
        calendar: Calendar = .current
    ) -> QuotaPaceAssessment? {
        evaluate(
            window: QuotaPaceWindow(
                remainingPercent: metric.remainingPercent,
                resetsAt: metric.resetsAt,
                windowDuration: metric.windowDuration
            ),
            now: now,
            schedule: schedule,
            calendar: calendar
        )
    }

    public static func evaluateSession(
        for quota: ProviderQuota,
        now: Date = Date(),
        schedule: QuotaPaceSchedule? = nil,
        calendar: Calendar = .current
    ) -> QuotaPaceAssessment? {
        evaluate(
            window: QuotaPaceWindow(
                remainingPercent: quota.sessionRemainingPercent,
                resetsAt: quota.sessionResetsAt,
                windowDuration: quota.sessionWindowDuration
            ),
            now: now,
            schedule: schedule,
            calendar: calendar
        )
    }

    public static func evaluateWeekly(
        for quota: ProviderQuota,
        now: Date = Date(),
        schedule: QuotaPaceSchedule? = nil,
        calendar: Calendar = .current
    ) -> QuotaPaceAssessment? {
        evaluate(
            window: QuotaPaceWindow(
                remainingPercent: quota.weeklyRemainingPercent,
                resetsAt: quota.weeklyResetsAt,
                windowDuration: quota.weeklyWindowDuration
            ),
            now: now,
            schedule: schedule,
            calendar: calendar
        )
    }

    public static func dominantTier(
        for quota: ProviderQuota,
        now: Date = Date(),
        schedule: QuotaPaceSchedule? = nil,
        calendar: Calendar = .current
    ) -> QuotaPaceTier? {
        let tiers = quota.metrics.compactMap {
            evaluate(metric: $0, now: now, schedule: schedule, calendar: calendar)?.tier
        }
        return tiers.max { $0.urgencyRank < $1.urgencyRank }
    }
}
