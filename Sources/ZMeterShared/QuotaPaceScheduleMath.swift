import Foundation
import ZMeterCore

/// A single clipped active working-time interval within a quota window.
public struct QuotaWorkInterval: Equatable, Sendable {
    public let start: Date
    public let end: Date

    public init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }

    public var duration: TimeInterval {
        max(0, end.timeIntervalSince(start))
    }
}

/// Pure, stateless, DST-safe calendar math for work-schedule quota pacing.
public enum QuotaPaceScheduleMath {
    private static let maxIterationDays = 4000
    private static let maxAdvanceDays = 400

    /// Returns all active working intervals of `schedule` clipped to `[intervalStart, intervalEnd]`.
    public static func workingIntervals(
        from intervalStart: Date,
        to intervalEnd: Date,
        schedule: QuotaPaceSchedule,
        calendar: Calendar = .current
    ) -> [QuotaWorkInterval] {
        guard intervalEnd > intervalStart else { return [] }
        let clean = schedule.sanitized
        guard !clean.activeWeekdays.isEmpty, clean.dailyActiveMinutes > 0 else { return [] }

        let endDay = calendar.startOfDay(for: intervalEnd)
        var day = calendar.startOfDay(for: intervalStart)
        var intervals: [QuotaWorkInterval] = []
        var iterations = 0

        while day <= endDay, iterations < maxIterationDays {
            iterations += 1
            let weekday = calendar.component(.weekday, from: day)
            if clean.activeWeekdays.contains(weekday), let daily = dailyInterval(
                on: day,
                schedule: clean,
                calendar: calendar
            ) {
                let clippedStart = max(daily.start, intervalStart)
                let clippedEnd = min(daily.end, intervalEnd)
                if clippedEnd > clippedStart {
                    intervals.append(QuotaWorkInterval(start: clippedStart, end: clippedEnd))
                }
            }
            guard let nextDay = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = nextDay
        }
        return intervals
    }

    /// Integrates total active working seconds inside `[intervalStart, intervalEnd]` using local calendar days.
    public static func workingSeconds(
        from intervalStart: Date,
        to intervalEnd: Date,
        schedule: QuotaPaceSchedule,
        calendar: Calendar = .current
    ) -> TimeInterval {
        workingIntervals(
            from: intervalStart,
            to: intervalEnd,
            schedule: schedule,
            calendar: calendar
        ).reduce(0) { $0 + $1.duration }
    }

    /// Returns `true` when `date` falls within an active working window of `schedule` in `calendar`.
    public static func isWithinWorkingHours(
        _ date: Date,
        schedule: QuotaPaceSchedule,
        calendar: Calendar = .current
    ) -> Bool {
        let clean = schedule.sanitized
        let dayStart = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: dayStart)
        guard clean.activeWeekdays.contains(weekday), let daily = dailyInterval(
            on: dayStart,
            schedule: clean,
            calendar: calendar
        ) else { return false }
        return date >= daily.start && date < daily.end
    }

    /// Maps `workSeconds` of active working time forward from `start` across scheduled working intervals.
    public static func advanceWorkingTime(
        from start: Date,
        addingWorkSeconds workSeconds: TimeInterval,
        schedule: QuotaPaceSchedule,
        calendar: Calendar = .current
    ) -> Date {
        guard workSeconds.isFinite, workSeconds > 0 else { return start }
        let clean = schedule.sanitized
        guard !clean.activeWeekdays.isEmpty, clean.dailyActiveMinutes > 0 else {
            return start.addingTimeInterval(workSeconds)
        }

        var remaining = workSeconds
        var day = calendar.startOfDay(for: start)
        var iterations = 0

        while iterations < maxAdvanceDays {
            iterations += 1
            let weekday = calendar.component(.weekday, from: day)
            if clean.activeWeekdays.contains(weekday) {
                if let daily = dailyInterval(on: day, schedule: clean, calendar: calendar), daily.end > start {
                    let effectiveStart = max(daily.start, start)
                    if daily.end > effectiveStart {
                        let available = daily.end.timeIntervalSince(effectiveStart)
                        if remaining <= available {
                            return effectiveStart.addingTimeInterval(remaining)
                        }
                        remaining -= available
                    }
                }
            }
            guard let nextDay = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = nextDay
        }
        return day.addingTimeInterval(remaining)
    }

    private static func dailyInterval(
        on dayStart: Date,
        schedule: QuotaPaceSchedule,
        calendar: Calendar
    ) -> QuotaWorkInterval? {
        let start = resolveLocalTime(on: dayStart, minutesFromMidnight: schedule.startMinutes, calendar: calendar)
        let end = resolveLocalTime(on: dayStart, minutesFromMidnight: schedule.endMinutes, calendar: calendar)
        guard let start, let end, end > start else { return nil }
        return QuotaWorkInterval(start: start, end: end)
    }

    private static func resolveLocalTime(
        on dayStart: Date,
        minutesFromMidnight minutes: Int,
        calendar: Calendar
    ) -> Date? {
        if minutes <= 0 {
            return dayStart
        }
        if minutes >= QuotaPaceSchedule.minutesPerDay {
            return calendar.date(byAdding: .day, value: 1, to: dayStart)
        }
        let hour = minutes / 60
        let minute = minutes % 60
        let resolved = calendar.date(
            bySettingHour: hour,
            minute: minute,
            second: 0,
            of: dayStart,
            matchingPolicy: .nextTime,
            repeatedTimePolicy: .first,
            direction: .forward
        )
        if let resolved, let nextDay = calendar.date(byAdding: .day, value: 1, to: dayStart) {
            return min(resolved, nextDay)
        }
        return resolved
    }
}

extension QuotaPaceCalculator {
    struct ScheduleProjectionInput {
        let windowStart: Date
        let resetsAt: Date
        let totalWorkSeconds: TimeInterval
        let remainingFraction: Double
        let usedFraction: Double
        let timeUntilReset: TimeInterval
        let isExhausted: Bool
        let now: Date
        let schedule: QuotaPaceSchedule
        let calendar: Calendar
    }

    static func evaluateScheduled(_ input: ScheduleProjectionInput) -> QuotaPaceAssessment {
        let rawElapsed = QuotaPaceScheduleMath.workingSeconds(
            from: input.windowStart,
            to: input.now,
            schedule: input.schedule,
            calendar: input.calendar
        )
        let elapsedWork = min(input.totalWorkSeconds, max(0, rawElapsed))
        let elapsedFraction = min(max(elapsedWork / input.totalWorkSeconds, 0), 1)
        let isOutside = !QuotaPaceScheduleMath.isWithinWorkingHours(
            input.now,
            schedule: input.schedule,
            calendar: input.calendar
        )

        guard elapsedFraction >= minElapsedFraction, input.usedFraction > 1e-6 else {
            return QuotaPaceAssessment(
                elapsedFraction: elapsedFraction,
                remainingTimeFraction: 1.0 - elapsedFraction,
                remainingFraction: input.remainingFraction,
                usedFraction: input.usedFraction,
                timeUntilReset: input.timeUntilReset,
                paceRatio: nil,
                tier: nil,
                projectedDepletionInterval: nil,
                projectedDepletionDate: nil,
                shortfallBeforeReset: nil,
                isExhausted: input.isExhausted,
                lastsUntilReset: false,
                usesWorkSchedule: true,
                isOutsideWorkingHours: isOutside
            )
        }

        return buildScheduledProjection(
            input: input,
            elapsedWork: elapsedWork,
            elapsedFraction: elapsedFraction,
            isOutside: isOutside
        )
    }

    private static func buildScheduledProjection(
        input: ScheduleProjectionInput,
        elapsedWork: TimeInterval,
        elapsedFraction: Double,
        isOutside: Bool
    ) -> QuotaPaceAssessment {
        let remainingWork = max(0, input.totalWorkSeconds - elapsedWork)
        let paceRatio = input.usedFraction / elapsedFraction
        let tier = classifyTier(paceRatio: paceRatio, isExhausted: input.isExhausted)
        let projectedWork = input.isExhausted ? 0 : (input.remainingFraction * elapsedWork) / input.usedFraction
        let projectedDate = input.isExhausted
            ? input.now
            : QuotaPaceScheduleMath.advanceWorkingTime(
                from: input.now,
                addingWorkSeconds: projectedWork,
                schedule: input.schedule,
                calendar: input.calendar
            )
        let projectedInterval = input.isExhausted ? 0 : max(0, projectedDate.timeIntervalSince(input.now))
        let hasShortfall = input.isExhausted || (remainingWork - projectedWork) >= minReportableShortfall
        let shortfall: TimeInterval? = hasShortfall ? max(0, input.resetsAt.timeIntervalSince(projectedDate)) : nil

        return QuotaPaceAssessment(
            elapsedFraction: elapsedFraction,
            remainingTimeFraction: 1.0 - elapsedFraction,
            remainingFraction: input.remainingFraction,
            usedFraction: input.usedFraction,
            timeUntilReset: input.timeUntilReset,
            paceRatio: paceRatio,
            tier: tier,
            projectedDepletionInterval: projectedInterval,
            projectedDepletionDate: projectedDate,
            shortfallBeforeReset: shortfall,
            isExhausted: input.isExhausted,
            lastsUntilReset: !hasShortfall,
            usesWorkSchedule: true,
            isOutsideWorkingHours: isOutside
        )
    }

    static func classifyTier(paceRatio: Double, isExhausted: Bool) -> QuotaPaceTier {
        if isExhausted || paceRatio > runningHotRatio { return .runningHot }
        if paceRatio < roomToSpareRatio { return .roomToSpare }
        return .onTrack
    }
}
