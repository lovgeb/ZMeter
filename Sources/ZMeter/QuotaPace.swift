import Foundation
import ZMeterCore

/// Pace classification for an active quota window based on window-average burn rate.
enum QuotaPaceTier: String, Equatable, Sendable {
    case runningHot
    case onTrack
    case roomToSpare

    /// Higher urgency sorts first when selecting a provider-level badge.
    var urgencyRank: Int {
        switch self {
        case .runningHot: return 2
        case .onTrack: return 1
        case .roomToSpare: return 0
        }
    }

    func label(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .runningHot: return L("Running hot", chinese: chinese)
        case .onTrack: return L("On track", chinese: chinese)
        case .roomToSpare: return L("Room to spare", chinese: chinese)
        }
    }
}

/// Stateless evaluation of a single quota window at a point in time.
struct QuotaPaceAssessment: Equatable, Sendable {
    /// Elapsed fraction of the window in `[0, 1]`.
    let elapsedFraction: Double
    /// Remaining fraction of the window in `[0, 1]`.
    let remainingTimeFraction: Double
    /// Remaining quota fraction in `[0, 1]`.
    let remainingFraction: Double
    /// Used quota fraction in `[0, 1]`.
    let usedFraction: Double
    /// Seconds remaining until the window resets (`> 0`).
    let timeUntilReset: TimeInterval
    /// Window-average burn pace ratio (`usedFraction / elapsedFraction`).
    /// `nil` when suppressed (`elapsedFraction < 0.03` or `usedFraction <= 0`).
    let paceRatio: Double?
    /// Pace tier classification; `nil` when pace projection is suppressed.
    let tier: QuotaPaceTier?
    /// Projected seconds from `now` until quota reaches 0%; `nil` when suppressed.
    let projectedDepletionInterval: TimeInterval?
    /// Projected timestamp when quota reaches 0%; `nil` when suppressed.
    let projectedDepletionDate: Date?
    /// Positive seconds before `resetsAt` when quota is projected to run out (`>= 60s`).
    let shortfallBeforeReset: TimeInterval?
    /// `true` when remaining quota is effectively 0%.
    let isExhausted: Bool
    /// `true` when a valid pace projection is expected to last until `resetsAt`.
    let lastsUntilReset: Bool

    /// Whether the elapsed-time marker should be displayed on progress bars.
    var hasElapsedMarker: Bool {
        elapsedFraction >= QuotaPaceCalculator.minElapsedFraction && elapsedFraction <= 0.995
    }

    /// Whether a non-volatile pace tier / forecast is available.
    var hasProjection: Bool {
        tier != nil
    }
}

/// Stateless calculator deriving window-average pace and projected depletion time
/// from `remainingPercent`, `resetsAt`, `windowDuration`, and the current clock.
enum QuotaPaceCalculator {
    /// Suppress volatile depletion projections in the first 3% of a window.
    static let minElapsedFraction: Double = 0.03
    /// Ratios above this threshold are classified as `runningHot`.
    static let runningHotRatio: Double = 1.05
    /// Ratios below this threshold are classified as `roomToSpare`.
    static let roomToSpareRatio: Double = 0.80
    /// Minimum shortfall (in seconds) before reset to report an early depletion warning.
    static let minReportableShortfall: TimeInterval = 60

    static func evaluate(
        remainingPercent: Double?,
        resetsAt: Date?,
        windowDuration: TimeInterval?,
        now: Date = Date()
    ) -> QuotaPaceAssessment? {
        guard let remainingPercent, remainingPercent.isFinite,
              let resetsAt,
              let windowDuration, windowDuration.isFinite, windowDuration > 0 else {
            return nil
        }

        let timeUntilReset = resetsAt.timeIntervalSince(now)
        guard timeUntilReset > 0 else {
            return nil
        }

        let elapsed = max(0, min(windowDuration, windowDuration - timeUntilReset))
        let elapsedFraction = min(max(elapsed / windowDuration, 0), 1)
        let remainingTimeFraction = 1.0 - elapsedFraction

        let remainingFraction = min(max(remainingPercent / 100.0, 0), 1)
        let usedFraction = 1.0 - remainingFraction
        let isExhausted = remainingFraction <= 1e-6

        // Guard against division by zero and noisy early-window spikes.
        guard elapsedFraction >= minElapsedFraction, usedFraction > 1e-6 else {
            return QuotaPaceAssessment(
                elapsedFraction: elapsedFraction,
                remainingTimeFraction: remainingTimeFraction,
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

        let paceRatio = usedFraction / elapsedFraction
        let tier: QuotaPaceTier
        if isExhausted || paceRatio > runningHotRatio {
            tier = .runningHot
        } else if paceRatio < roomToSpareRatio {
            tier = .roomToSpare
        } else {
            tier = .onTrack
        }

        let projectedDepletionInterval: TimeInterval
        if isExhausted {
            projectedDepletionInterval = 0
        } else {
            projectedDepletionInterval = (remainingFraction * elapsed) / usedFraction
        }
        let projectedDepletionDate = now.addingTimeInterval(projectedDepletionInterval)
        let rawShortfall = timeUntilReset - projectedDepletionInterval
        let hasMeaningfulShortfall = isExhausted || rawShortfall >= minReportableShortfall
        let shortfallBeforeReset: TimeInterval? = hasMeaningfulShortfall ? max(0, rawShortfall) : nil
        let lastsUntilReset = !hasMeaningfulShortfall

        return QuotaPaceAssessment(
            elapsedFraction: elapsedFraction,
            remainingTimeFraction: remainingTimeFraction,
            remainingFraction: remainingFraction,
            usedFraction: usedFraction,
            timeUntilReset: timeUntilReset,
            paceRatio: paceRatio,
            tier: tier,
            projectedDepletionInterval: projectedDepletionInterval,
            projectedDepletionDate: projectedDepletionDate,
            shortfallBeforeReset: shortfallBeforeReset,
            isExhausted: isExhausted,
            lastsUntilReset: lastsUntilReset
        )
    }

    static func evaluate(metric: QuotaMetricItem, now: Date = Date()) -> QuotaPaceAssessment? {
        evaluate(
            remainingPercent: metric.remainingPercent,
            resetsAt: metric.resetsAt,
            windowDuration: metric.windowDuration,
            now: now
        )
    }

    static func evaluateSession(for quota: ProviderQuota, now: Date = Date()) -> QuotaPaceAssessment? {
        evaluate(
            remainingPercent: quota.sessionRemainingPercent,
            resetsAt: quota.sessionResetsAt,
            windowDuration: quota.sessionWindowDuration,
            now: now
        )
    }

    static func evaluateWeekly(for quota: ProviderQuota, now: Date = Date()) -> QuotaPaceAssessment? {
        evaluate(
            remainingPercent: quota.weeklyRemainingPercent,
            resetsAt: quota.weeklyResetsAt,
            windowDuration: quota.weeklyWindowDuration,
            now: now
        )
    }

    /// Returns the most urgent pace tier across a provider's assessed metrics, if any.
    static func dominantTier(for quota: ProviderQuota, now: Date = Date()) -> QuotaPaceTier? {
        let tiers = quota.metrics.compactMap { evaluate(metric: $0, now: now)?.tier }
        return tiers.max { $0.urgencyRank < $1.urgencyRank }
    }
}

/// Compact localized formatting for pace forecasts and durations.
enum QuotaPaceFormatter {
    static func compactDuration(_ interval: TimeInterval) -> String {
        guard interval.isFinite, interval > 0 else { return "<1m" }
        let totalMinutes = Int((interval / 60.0).rounded())
        if totalMinutes < 1 {
            return "<1m"
        }
        if totalMinutes < 60 {
            return "\(totalMinutes)m"
        }
        let totalHours = totalMinutes / 60
        let remMinutes = totalMinutes % 60
        if totalHours < 24 {
            return remMinutes > 0 ? "\(totalHours)h \(remMinutes)m" : "\(totalHours)h"
        }
        let days = totalHours / 24
        let remHours = totalHours % 24
        return remHours > 0 ? "\(days)d \(remHours)h" : "\(days)d"
    }

    /// Single-line depletion forecast text, e.g.:
    /// - EN: `"Runs out in 38m (34m before reset)"` / `"Lasts until reset"` / `"Depleted"`
    /// - ZH: `"预计 38m 后耗尽（早于重置 34m）"` / `"可持续至重置"` / `"已用尽"`
    static func forecastLine(
        for assessment: QuotaPaceAssessment,
        chinese: Bool = prefersChinese
    ) -> String? {
        guard assessment.hasProjection else { return nil }
        if assessment.isExhausted {
            return L("Depleted", chinese: chinese)
        }
        if assessment.lastsUntilReset {
            return L("Lasts until reset", chinese: chinese)
        }
        guard let depletion = assessment.projectedDepletionInterval else { return nil }
        let runOut = compactDuration(depletion)
        if let shortfall = assessment.shortfallBeforeReset, shortfall >= QuotaPaceCalculator.minReportableShortfall {
            let before = compactDuration(shortfall)
            return chinese
                ? "预计 \(runOut) 后耗尽（早于重置 \(before)）"
                : "Runs out in \(runOut) (\(before) before reset)"
        }
        return chinese ? "预计 \(runOut) 后耗尽" : "Runs out in \(runOut)"
    }

    /// Compact fragment suitable for tooltips and accessibility labels:
    /// e.g. `"Running hot · Runs out in 38m (34m before reset)"` or `"On track · Lasts until reset"`.
    static func summaryFragment(
        for assessment: QuotaPaceAssessment,
        chinese: Bool = prefersChinese
    ) -> String? {
        guard let tier = assessment.tier else { return nil }
        let badge = tier.label(chinese: chinese)
        if let forecast = forecastLine(for: assessment, chinese: chinese) {
            return "\(badge) · \(forecast)"
        }
        return badge
    }
}
