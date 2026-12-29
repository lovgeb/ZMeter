import Foundation

/// Builds and encodes versioned JSON usage exports from `MonthReport` and `YearReport` collections.
public enum ReportJSONEncoder {
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public static func monthlyExport(
        months: [MonthReport],
        subscriptions: [String: [AgentSubscription]] = [:],
        generatedAt: Date = Date(),
        calendar: Calendar = .current
    ) -> ReportJSONExport {
        buildExport(
            kind: .monthly,
            reports: months,
            subscriptions: subscriptions,
            generatedAt: generatedAt,
            calendar: calendar
        )
    }

    public static func yearlyExport(
        years: [YearReport],
        subscriptions: [String: [AgentSubscription]] = [:],
        generatedAt: Date = Date(),
        calendar: Calendar = .current
    ) -> ReportJSONExport {
        buildExport(
            kind: .yearly,
            reports: years,
            subscriptions: subscriptions,
            generatedAt: generatedAt,
            calendar: calendar
        )
    }

    public static func encodeMonthly(
        _ months: [MonthReport],
        subscriptions: [String: [AgentSubscription]] = [:],
        generatedAt: Date = Date(),
        calendar: Calendar = .current
    ) throws -> Data {
        let payload = monthlyExport(
            months: months,
            subscriptions: subscriptions,
            generatedAt: generatedAt,
            calendar: calendar
        )
        return try makeEncoder().encode(payload)
    }

    public static func encodeYearly(
        _ years: [YearReport],
        subscriptions: [String: [AgentSubscription]] = [:],
        generatedAt: Date = Date(),
        calendar: Calendar = .current
    ) throws -> Data {
        let payload = yearlyExport(
            years: years,
            subscriptions: subscriptions,
            generatedAt: generatedAt,
            calendar: calendar
        )
        return try makeEncoder().encode(payload)
    }

    private static func buildExport(
        kind: ReportJSONPeriodKind,
        reports: [some ReportData],
        subscriptions: [String: [AgentSubscription]],
        generatedAt: Date,
        calendar: Calendar
    ) -> ReportJSONExport {
        let entries = reports.map { report in
            let scopedSubs = scopedSubscriptions(
                for: report,
                from: subscriptions,
                at: generatedAt,
                calendar: calendar
            )
            let activeIDs = Set(report.agents.map(\.id))
            let extraAgents = scopedSubs.keys
                .filter { !activeIDs.contains($0) }
                .sorted { lhs, rhs in
                    let lhsName = AgentNaming.displayName(for: lhs)
                    let rhsName = AgentNaming.displayName(for: rhs)
                    return lhsName == rhsName ? lhs < rhs : lhsName < rhsName
                }
                .map { MonthlyAgentRow(id: $0) }
            let agentRows = (report.agents + extraAgents).map { row in
                ReportJSONAgentRow(row, subscriptions: scopedSubs[row.id] ?? [])
            }
            return ReportJSONPeriod(
                key: report.key,
                totals: ReportJSONTotals(report),
                previous: report.prev.map(ReportJSONPreviousPeriod.init),
                agents: agentRows,
                models: report.models.map(ReportJSONModelUsage.init),
                series: report.chart.map(ReportJSONSeriesPoint.init),
                subscriptions: scopedSubs
            )
        }
        return ReportJSONExport(
            kind: kind,
            generatedAt: generatedAt,
            totals: ReportJSONTotals.sum(reports),
            reports: entries
        )
    }

    private static func scopedSubscriptions(
        for report: some ReportData,
        from subscriptions: [String: [AgentSubscription]],
        at generatedAt: Date,
        calendar: Calendar
    ) -> [String: [AgentSubscription]] {
        let activeIDs = Set(report.agents.map(\.id))
        let includeAllConfigured = isRunningPeriod(for: report.key, at: generatedAt, calendar: calendar)
        let window = periodBounds(forReportKey: report.key, calendar: calendar)
        var result: [String: [AgentSubscription]] = [:]
        for (id, items) in subscriptions {
            let active = items.filter { sub in
                guard sub.isValid else { return false }
                if sub.startDate == nil, !includeAllConfigured, !activeIDs.contains(id) {
                    return false
                }
                if let window {
                    return sub.allocatedAmount(
                        in: window.start,
                        end: window.end,
                        period: window.period,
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

    private static func isRunningPeriod(
        for key: String,
        at generatedAt: Date,
        calendar: Calendar
    ) -> Bool {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        let now = calendar.dateComponents([.year, .month], from: generatedAt)
        if parts.count == 2,
           let start = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: 1)),
           let total = calendar.range(of: .day, in: .month, for: start)?.count
        {
            guard parts[0] == now.year, parts[1] == now.month else { return false }
            let elapsed = min(max(calendar.component(.day, from: generatedAt), 1), total)
            return elapsed < total
        }
        if parts.count == 1,
           let start = calendar.date(from: DateComponents(year: parts[0], month: 1, day: 1)),
           let total = calendar.range(of: .day, in: .year, for: start)?.count
        {
            guard parts[0] == now.year else { return false }
            let ordinal = calendar.ordinality(of: .day, in: .year, for: generatedAt) ?? total
            return min(max(ordinal, 1), total) < total
        }
        return false
    }

    private struct PeriodBounds {
        let start: Date
        let end: Date
        let period: TimePeriod
    }

    private static func periodBounds(
        forReportKey key: String,
        calendar: Calendar
    ) -> PeriodBounds? {
        let period: TimePeriod
        let year: Int
        let month: Int?
        if key.contains("-") {
            let parts = key.split(separator: "-")
            guard parts.count == 2, let parsedYear = Int(parts[0]), let parsedMonth = Int(parts[1]) else {
                return nil
            }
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
        return PeriodBounds(start: start, end: end, period: period)
    }
}
