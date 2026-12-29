import Foundation
import ZMeterCore
import ZMeterShared

extension PaceScheduleSettingsSection {
    struct SchedulePreview: Equatable, Sendable {
        let exampleLabel: String
        let scopeLabel: String
        let tier: QuotaPaceTier?
        let detailText: String
    }

    nonisolated static func headerAccessoryText(
        for schedule: QuotaPaceSchedule,
        chinese: Bool = prefersChinese
    ) -> String {
        schedule.isEnabled
            ? schedule.formattedWeeklyHours(chinese: chinese)
            : L("Off (schedule)", chinese: chinese)
    }

    nonisolated static func presetTitle(
        for preset: QuotaPaceSchedule,
        chinese: Bool = prefersChinese
    ) -> String {
        preset.compactSummary(chinese: chinese)
    }

    nonisolated static func lastActiveWeekdayHint(chinese: Bool = prefersChinese) -> String {
        L("At least one work day is required.", chinese: chinese)
    }

    nonisolated static func previewScopeTitle(
        for scope: QuotaPaceScheduleScope,
        chinese: Bool = prefersChinese
    ) -> String {
        switch scope {
        case .weeklyOnly:
            L("Weekly quota", chinese: chinese)
        case .allWindows:
            L("All windows", chinese: chinese)
        }
    }

    nonisolated static func makePreview(
        schedule: QuotaPaceSchedule,
        calendar: Calendar = .current,
        chinese: Bool = prefersChinese
    ) -> SchedulePreview {
        var effectiveSchedule = schedule.sanitized
        effectiveSchedule.isEnabled = true

        // Deterministic Monday 00:00 -> next Monday 00:00 sample weekly window (no DST transition).
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 6
        comps.day = 1
        comps.hour = 0
        comps.minute = 0
        comps.second = 0
        let windowStart = calendar.date(from: comps) ?? Date()
        let resetsAt = calendar.date(byAdding: .day, value: 7, to: windowStart)
            ?? windowStart.addingTimeInterval(QuotaWindowDuration.weekly)

        let firstInterval = QuotaPaceScheduleMath.workingIntervals(
            from: windowStart,
            to: resetsAt,
            schedule: effectiveSchedule,
            calendar: calendar
        ).first

        let evalDate: Date
        let evaluatedWeekday: Int
        if let firstInterval {
            evalDate = min(firstInterval.end, resetsAt.addingTimeInterval(-1))
            evaluatedWeekday = calendar.component(.weekday, from: firstInterval.start)
        } else {
            evalDate = calendar.date(byAdding: .hour, value: 17, to: windowStart)
                ?? windowStart.addingTimeInterval(17 * 3600)
            evaluatedWeekday = 2
        }

        let assessment = QuotaPaceCalculator.evaluate(
            window: QuotaPaceWindow(
                remainingPercent: 80,
                resetsAt: resetsAt,
                windowDuration: resetsAt.timeIntervalSince(windowStart)
            ),
            now: evalDate,
            schedule: effectiveSchedule,
            calendar: calendar
        )
        let elapsedPct = Int(((assessment?.elapsedFraction ?? 0) * 100.0).rounded())
        let weekdayName = QuotaPaceSchedule.weekdayName(for: evaluatedWeekday, chinese: chinese)
        let endTimeText = QuotaPaceSchedule.formatMinutes(effectiveSchedule.endMinutes)
        let detail = chinese
            ? "\(weekdayName) \(endTimeText) · 已用 20% · 工作时间已过 \(elapsedPct)%"
            : "\(weekdayName) \(endTimeText) · 20% used · \(elapsedPct)% work time elapsed"

        return SchedulePreview(
            exampleLabel: L("Example", chinese: chinese),
            scopeLabel: previewScopeTitle(for: effectiveSchedule.scope, chinese: chinese),
            tier: assessment?.tier,
            detailText: detail
        )
    }
}
