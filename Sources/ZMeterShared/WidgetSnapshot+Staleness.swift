import Foundation

public extension WidgetSnapshot {
    static let defaultMaxAge: TimeInterval = 30 * 60

    var freshnessReferenceDate: Date {
        if let lastSuccessfulQuotaFetch, lastSuccessfulQuotaFetch < generatedAt {
            return lastSuccessfulQuotaFetch
        }
        return generatedAt
    }

    func ageSeconds(relativeTo now: Date = Date()) -> TimeInterval {
        max(0, now.timeIntervalSince(generatedAt))
    }

    func hasCrossedLocalMidnight(
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        let generatedDay = calendar.startOfDay(for: generatedAt)
        let currentDay = calendar.startOfDay(for: now)
        return currentDay > generatedDay
    }

    func isStale(
        maxAge: TimeInterval = WidgetSnapshot.defaultMaxAge,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        isQuotaStale
            || ageSeconds(relativeTo: now) >= max(0, maxAge)
            || hasCrossedLocalMidnight(now: now, calendar: calendar)
    }

    /// Returns the earliest future date when this snapshot transitions to stale
    /// due to max-age expiry or local-midnight rollover, or `nil` if already stale.
    func stalenessBoundaryDate(
        maxAge: TimeInterval = WidgetSnapshot.defaultMaxAge,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Date? {
        guard !isStale(maxAge: maxAge, now: now, calendar: calendar) else {
            return nil
        }
        let ageExpiry = generatedAt.addingTimeInterval(max(0, maxAge))
        let generatedDay = calendar.startOfDay(for: generatedAt)
        let nextMidnight = calendar.date(byAdding: .day, value: 1, to: generatedDay)
        let boundary = nextMidnight.map { min(ageExpiry, $0) } ?? ageExpiry
        return boundary > now ? boundary : nil
    }
}

/// Computes WidgetKit timeline entry dates and refresh policies from a `WidgetSnapshot`.
public enum WidgetTimelinePlanner {
    public static let defaultRefreshInterval: TimeInterval = 15 * 60

    public static func entryDates(
        for snapshot: WidgetSnapshot?,
        now: Date = Date(),
        maxAge: TimeInterval = WidgetSnapshot.defaultMaxAge,
        calendar: Calendar = .current
    ) -> [Date] {
        guard let boundary = snapshot?.stalenessBoundaryDate(
            maxAge: maxAge,
            now: now,
            calendar: calendar
        ) else {
            return [now]
        }
        return [now, boundary]
    }

    public static func nextRefreshDate(
        for snapshot: WidgetSnapshot?,
        now: Date = Date()
    ) -> Date {
        let defaultNext = now.addingTimeInterval(defaultRefreshInterval)
        guard let snapshot else { return defaultNext }
        let displayed = snapshot.statusBarQuotaMode.displayedQuotas
        guard let nextReset = WidgetResetFormatter.nextResetDate(in: displayed, after: now) else {
            return defaultNext
        }
        let resetRefresh = nextReset.addingTimeInterval(5)
        return min(defaultNext, max(now.addingTimeInterval(60), resetRefresh))
    }
}
