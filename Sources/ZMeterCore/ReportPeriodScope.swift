import Foundation

/// Parsed calendar bounds for a weekly (`YYYY-Www`), monthly (`YYYY-MM`), or yearly (`YYYY`) report key.
public struct ReportPeriodBounds: Equatable, Sendable {
    public let period: TimePeriod
    public let start: Date
    public let end: Date
    public let spanDays: Int
    public let startKey: String
    public let endKey: String

    public init(
        period: TimePeriod,
        start: Date,
        end: Date,
        spanDays: Int,
        startKey: String,
        endKey: String
    ) {
        self.period = period
        self.start = start
        self.end = end
        self.spanDays = spanDays
        self.startKey = startKey
        self.endKey = endKey
    }

    public static func parse(
        forReportKey key: String,
        calendar: Calendar = .current
    ) -> ReportPeriodBounds? {
        if key.contains("-W") {
            return parseISOWeek(key: key, calendar: calendar)
        }
        let period: TimePeriod
        let year: Int
        let month: Int?
        if key.contains("-") {
            let parts = key.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 2, let parsedYear = Int(parts[0]), let parsedMonth = Int(parts[1]) else {
                return nil
            }
            if !(1 ... 12).contains(parsedMonth) { return nil }
            period = .month
            year = parsedYear
            month = parsedMonth
        } else {
            guard let parsedYear = Int(key) else { return nil }
            period = .year
            year = parsedYear
            month = nil
        }

        let unit: Calendar.Component = period == .month ? .month : .year
        let components = DateComponents(year: year, month: month ?? 1, day: 1)
        guard let start = calendar.date(from: components) else { return nil }
        let count = calendar.range(of: .day, in: unit, for: start)?.count ?? 0
        guard count > 0, let end = calendar.date(byAdding: .day, value: count - 1, to: start) else {
            return nil
        }

        let startKey = period == .month ? "\(key)-01" : "\(key)-01-01"
        let endKey = period == .month ? String(format: "%@-%02d", key, count) : "\(key)-12-31"
        return ReportPeriodBounds(
            period: period,
            start: start,
            end: end,
            spanDays: count,
            startKey: startKey,
            endKey: endKey
        )
    }

    private static func parseISOWeek(key: String, calendar: Calendar) -> ReportPeriodBounds? {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1].hasPrefix("W") else { return nil }
        let rawWeek = parts[1].dropFirst()
        guard let parsedYear = Int(parts[0]), let parsedWeek = Int(rawWeek), (1 ... 53).contains(parsedWeek) else {
            return nil
        }
        let iso = WeeklyBuilder.isoCalendar(from: calendar)
        var components = DateComponents()
        components.yearForWeekOfYear = parsedYear
        components.weekOfYear = parsedWeek
        components.weekday = 2 // ISO Monday
        guard let start = iso.date(from: components) else { return nil }
        if iso.component(.yearForWeekOfYear, from: start) != parsedYear { return nil }
        if iso.component(.weekOfYear, from: start) != parsedWeek { return nil }
        guard let end = iso.date(byAdding: .day, value: 6, to: start) else { return nil }
        return ReportPeriodBounds(
            period: .week,
            start: start,
            end: end,
            spanDays: 7,
            startKey: formatDayKey(start, calendar: iso),
            endKey: formatDayKey(end, calendar: iso)
        )
    }

    static func formatDayKey(_ date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    public func makePeriodSnapshot() -> PeriodSnapshot {
        PeriodSnapshot(
            period: period,
            granularity: .daily,
            startKey: startKey,
            endKey: endKey,
            calendarStartDate: start,
            calendarEndDate: end,
            spanDays: spanDays,
            activeDays: 0,
            bucket: Bucket(),
            previousTokens: 0,
            previousStartKey: "",
            previousEndKey: "",
            modelBars: [],
            agentBars: [],
            agentModelBars: [:],
            modelTotals: [],
            modelClients: [:],
            agentTotals: [],
            modelsByAgent: [:],
            subscriptionUsage: [:]
        )
    }
}

/// Elapsed vs total calendar days in a monthly or yearly report period.
public struct ReportPeriodSpan: Equatable, Sendable {
    public let elapsed: Int
    public let total: Int

    public var isRunning: Bool { elapsed < total }

    public init(elapsed: Int, total: Int) {
        self.elapsed = elapsed
        self.total = total
    }
}

/// Shared pace and running-period projection math used by report cards, exporters, and tests.
public struct ReportProjection: Equatable, Sendable {
    public let isMonth: Bool
    public let span: ReportPeriodSpan
    public let paceTokens: Int
    public let projectedTotal: Int?

    public init(
        isMonth: Bool,
        span: ReportPeriodSpan,
        paceTokens: Int,
        projectedTotal: Int?
    ) {
        self.isMonth = isMonth
        self.span = span
        self.paceTokens = paceTokens
        self.projectedTotal = projectedTotal
    }

    /// Days in the period a report key names ("2026-10" → 31, "2025" → 365, "2024" → 366).
    public static func periodLength(for key: String, calendar: Calendar = .current) -> Int? {
        ReportPeriodBounds.parse(forReportKey: key, calendar: calendar)?.spanDays
    }

    /// How far the period has lived: finished months/years are fully elapsed,
    /// the running one stops at `generatedAt`.
    public static func periodSpan(
        for key: String,
        at generatedAt: Date = Date(),
        calendar: Calendar = .current
    ) -> ReportPeriodSpan? {
        guard let bounds = ReportPeriodBounds.parse(forReportKey: key, calendar: calendar) else {
            return nil
        }
        return periodSpan(for: bounds, at: generatedAt, calendar: calendar)
    }

    public static func isRunningPeriod(
        for key: String,
        at generatedAt: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        periodSpan(for: key, at: generatedAt, calendar: calendar)?.isRunning ?? false
    }

    /// Computes exact daily (monthly report) or monthly-equivalent (yearly report) pace,
    /// and linear calendar-day end-of-period projection when the period is still running.
    public static func calculate(
        tokens: Int,
        key: String,
        at generatedAt: Date = Date(),
        calendar: Calendar = .current
    ) -> ReportProjection? {
        guard tokens > 0, let bounds = ReportPeriodBounds.parse(forReportKey: key, calendar: calendar) else {
            return nil
        }
        let span = periodSpan(for: bounds, at: generatedAt, calendar: calendar)
        let isDaily = bounds.period == .month || bounds.period == .week
        let divisor: Double = isDaily
            ? Double(span.elapsed)
            : Double(span.elapsed) / (Double(span.total) / 12.0)
        guard divisor > 0, let paceTokens = SafeNumerics.safeSaturatingRoundedInt(Double(tokens) / divisor) else {
            return nil
        }
        let projectedTotal: Int? = span.isRunning
            ? SafeNumerics.safeSaturatingRoundedInt(Double(tokens) * Double(span.total) / Double(span.elapsed))
            : nil
        return ReportProjection(
            isMonth: isDaily,
            span: span,
            paceTokens: paceTokens,
            projectedTotal: projectedTotal
        )
    }

    private static func periodSpan(
        for bounds: ReportPeriodBounds,
        at generatedAt: Date,
        calendar: Calendar
    ) -> ReportPeriodSpan {
        let total = bounds.spanDays
        if bounds.period == .week {
            let iso = WeeklyBuilder.isoCalendar(from: calendar)
            let startYear = iso.component(.yearForWeekOfYear, from: bounds.start)
            let startWeek = iso.component(.weekOfYear, from: bounds.start)
            let nowYear = iso.component(.yearForWeekOfYear, from: generatedAt)
            let nowWeek = iso.component(.weekOfYear, from: generatedAt)
            guard startYear == nowYear, startWeek == nowWeek else {
                return ReportPeriodSpan(elapsed: total, total: total)
            }
            let weekday = iso.component(.weekday, from: generatedAt)
            // ISO Monday = 2 → 1 ... Sunday = 1 → 7
            let elapsed = weekday == 1 ? 7 : weekday - 1
            return ReportPeriodSpan(elapsed: min(max(elapsed, 1), total), total: total)
        }
        let startComponents = calendar.dateComponents([.year, .month], from: bounds.start)
        let now = calendar.dateComponents([.year, .month], from: generatedAt)
        let running = bounds.period == .month
            ? startComponents.year == now.year && startComponents.month == now.month
            : startComponents.year == now.year
        guard running else { return ReportPeriodSpan(elapsed: total, total: total) }
        let elapsed = bounds.period == .month
            ? calendar.component(.day, from: generatedAt)
            : (calendar.ordinality(of: .day, in: .year, for: generatedAt) ?? total)
        return ReportPeriodSpan(elapsed: min(max(elapsed, 1), total), total: total)
    }
}

/// Active and zero-usage subscribed agent rows for a single report period.
public struct ReportAgentRowSet: Sendable {
    public let active: [MonthlyAgentRow]
    public let extraSubscribed: [MonthlyAgentRow]

    public var all: [MonthlyAgentRow] { active + extraSubscribed }

    public init(active: [MonthlyAgentRow], extraSubscribed: [MonthlyAgentRow]) {
        self.active = active
        self.extraSubscribed = extraSubscribed
    }
}

/// Shared subscription filtering and zero-usage agent row builder so PNG cards,
/// CSV exports, and JSON reports always produce identical agent lists and subscriptions.
public enum ReportSubscriptionScope {
    public static func filteredSubscriptions(
        for report: some ReportData,
        from subscriptions: [String: [AgentSubscription]],
        at generatedAt: Date = Date(),
        calendar: Calendar = .current
    ) -> [String: [AgentSubscription]] {
        let activeIDs = Set(report.agents.map(\.id))
        let includeAllConfigured = ReportProjection.isRunningPeriod(
            for: report.key,
            at: generatedAt,
            calendar: calendar
        )
        let bounds = ReportPeriodBounds.parse(forReportKey: report.key, calendar: calendar)
        var result: [String: [AgentSubscription]] = [:]
        for (id, items) in subscriptions {
            let active = items.filter { sub in
                guard sub.isValid else { return false }
                if sub.startDate == nil, !includeAllConfigured, !activeIDs.contains(id) {
                    return false
                }
                if let bounds {
                    return sub.allocatedAmount(
                        in: bounds.start,
                        end: bounds.end,
                        period: bounds.period,
                        calendar: calendar
                    ) != nil
                }
                return true
            }
            if !active.isEmpty {
                result[id] = active
            }
        }
        return result
    }

    public static func agentRows(
        for report: some ReportData,
        filteredSubscriptions subs: [String: [AgentSubscription]]
    ) -> ReportAgentRowSet {
        let activeIDs = Set(report.agents.map(\.id))
        let extraSubAgents: [MonthlyAgentRow] = subs.keys
            .filter { !activeIDs.contains($0) }
            .sorted { lhs, rhs in
                let lhsName = AgentNaming.displayName(for: lhs)
                let rhsName = AgentNaming.displayName(for: rhs)
                return lhsName == rhsName ? lhs < rhs : lhsName < rhsName
            }
            .map { MonthlyAgentRow(id: $0) }
        return ReportAgentRowSet(active: report.agents, extraSubscribed: extraSubAgents)
    }
}
