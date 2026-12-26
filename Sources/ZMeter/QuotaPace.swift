import Foundation
import ZMeterCore

extension QuotaPaceTier {
    func label(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .runningHot: L("Running hot", chinese: chinese)
        case .onTrack: L("On track", chinese: chinese)
        case .roomToSpare: L("Room to spare", chinese: chinese)
        }
    }
}

/// Compact localized formatting for pace forecasts and durations.
enum QuotaPaceFormatter {
    static func compactDuration(_ interval: TimeInterval) -> String {
        guard interval.isFinite, interval > 0 else { return "<1m" }
        let minutes = SafeNumerics.safeSaturatingRoundedInt(interval / 60.0)
        guard let totalMinutes = minutes, totalMinutes >= 1 else { return "<1m" }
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
    /// e.g. `"Running hot · Runs out in 38m (34m before reset)"` or `"On track · Lasts until reset · Work hours"`.
    static func summaryFragment(
        for assessment: QuotaPaceAssessment,
        chinese: Bool = prefersChinese
    ) -> String? {
        guard let tier = assessment.tier else { return nil }
        var parts = [tier.label(chinese: chinese)]
        if let forecast = forecastLine(for: assessment, chinese: chinese) {
            parts.append(forecast)
        }
        if assessment.usesWorkSchedule {
            let hint = assessment.isOutsideWorkingHours
                ? L("Work hours (off-hours)", chinese: chinese)
                : L("Work hours", chinese: chinese)
            parts.append(hint)
        }
        return parts.joined(separator: " · ")
    }
}
