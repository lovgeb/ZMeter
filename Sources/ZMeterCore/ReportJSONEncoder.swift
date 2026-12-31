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
            let scopedSubs = ReportSubscriptionScope.filteredSubscriptions(
                for: report,
                from: subscriptions,
                at: generatedAt,
                calendar: calendar
            )
            let rows = ReportSubscriptionScope.agentRows(
                for: report,
                filteredSubscriptions: scopedSubs
            )
            let agentRows = rows.all.map { row in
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
}
