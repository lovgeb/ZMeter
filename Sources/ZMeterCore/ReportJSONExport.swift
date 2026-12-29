import Foundation

/// Cadence of an exported usage report JSON file.
public enum ReportJSONPeriodKind: String, Codable, Equatable, Sendable {
    case monthly
    case yearly
}

/// Aggregated token, message, and active-day totals for a report or entire export.
public struct ReportJSONTotals: Codable, Equatable, Sendable {
    public let tokens: Int
    public let input: Int
    public let output: Int
    public let cacheRead: Int
    public let cacheWrite: Int
    public let reasoning: Int
    public let messages: Int
    public let activeDays: Int

    public init(
        tokens: Int = 0,
        input: Int = 0,
        output: Int = 0,
        cacheRead: Int = 0,
        cacheWrite: Int = 0,
        reasoning: Int = 0,
        messages: Int = 0,
        activeDays: Int = 0
    ) {
        self.tokens = tokens
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.reasoning = reasoning
        self.messages = messages
        self.activeDays = activeDays
    }

    public init(_ report: some ReportData) {
        self.init(
            tokens: report.tokens,
            input: report.input,
            output: report.output,
            cacheRead: report.cacheRead,
            cacheWrite: report.cacheWrite,
            reasoning: report.reasoning,
            messages: report.messages,
            activeDays: report.activeDays
        )
    }

    static func sum(_ reports: [some ReportData]) -> ReportJSONTotals {
        var tokens = 0
        var input = 0
        var output = 0
        var cacheRead = 0
        var cacheWrite = 0
        var reasoning = 0
        var messages = 0
        var activeDays = 0
        for report in reports {
            tokens = tokens.addingSaturating(report.tokens)
            input = input.addingSaturating(report.input)
            output = output.addingSaturating(report.output)
            cacheRead = cacheRead.addingSaturating(report.cacheRead)
            cacheWrite = cacheWrite.addingSaturating(report.cacheWrite)
            reasoning = reasoning.addingSaturating(report.reasoning)
            messages = messages.addingSaturating(report.messages)
            activeDays = activeDays.addingSaturating(report.activeDays)
        }
        return ReportJSONTotals(
            tokens: tokens,
            input: input,
            output: output,
            cacheRead: cacheRead,
            cacheWrite: cacheWrite,
            reasoning: reasoning,
            messages: messages,
            activeDays: activeDays
        )
    }
}

/// Previous period summary attached to a report when an earlier period exists.
public struct ReportJSONPreviousPeriod: Codable, Equatable, Sendable {
    public let key: String
    public let tokens: Int
    public let messages: Int
    public let activeDays: Int

    public init(_ prev: ReportPrev) {
        key = prev.key
        tokens = prev.tokens
        messages = prev.messages
        activeDays = prev.activeDays
    }
}

/// Per-model token breakdown in an exported usage report.
public struct ReportJSONModelUsage: Codable, Equatable, Sendable {
    public let model: String
    public let tokens: Int
    public let input: Int
    public let output: Int
    public let cacheRead: Int
    public let cacheWrite: Int
    public let reasoning: Int

    public init(_ segment: ModelSegment) {
        model = segment.model
        tokens = segment.tokens
        input = segment.input
        output = segment.output
        cacheRead = segment.cacheRead
        cacheWrite = segment.cacheWrite
        reasoning = segment.reasoning
    }
}

/// Per-agent usage and scoped subscription row in an exported usage report.
public struct ReportJSONAgentRow: Codable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let tokens: Int
    public let input: Int
    public let output: Int
    public let cacheRead: Int
    public let cacheWrite: Int
    public let reasoning: Int
    public let messages: Int?
    public let activeDays: Int
    public let models: [ReportJSONModelUsage]
    public let subscriptions: [AgentSubscription]

    public init(
        _ row: MonthlyAgentRow,
        subscriptions: [AgentSubscription] = []
    ) {
        id = row.id
        displayName = AgentNaming.displayName(for: row.id)
        tokens = row.tokens
        input = row.input
        output = row.output
        cacheRead = row.cacheRead
        cacheWrite = row.cacheWrite
        reasoning = row.reasoning
        messages = row.messages
        activeDays = row.activeDays
        models = row.models.map(ReportJSONModelUsage.init)
        self.subscriptions = subscriptions
    }
}

/// One agent's token slice inside a time-series point.
public struct ReportJSONSeriesAgent: Codable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let tokens: Int

    public init(_ segment: ModelSegment) {
        id = segment.model
        displayName = AgentNaming.displayName(for: segment.model)
        tokens = segment.tokens
    }
}

/// One day (monthly report) or one month (yearly report) in the report series.
public struct ReportJSONSeriesPoint: Codable, Equatable, Sendable {
    public let date: String
    public let totalTokens: Int
    public let agents: [ReportJSONSeriesAgent]

    public init(_ day: DayContribution) {
        date = day.date
        totalTokens = day.totalTokens
        agents = day.segments.map(ReportJSONSeriesAgent.init)
    }
}

/// One monthly or yearly report entry inside `ReportJSONExport`.
public struct ReportJSONPeriod: Codable, Equatable, Sendable {
    public let key: String
    public let totals: ReportJSONTotals
    public let previous: ReportJSONPreviousPeriod?
    public let agents: [ReportJSONAgentRow]
    public let models: [ReportJSONModelUsage]
    public let series: [ReportJSONSeriesPoint]
    public let subscriptions: [String: [AgentSubscription]]

    public init(
        key: String,
        totals: ReportJSONTotals,
        previous: ReportJSONPreviousPeriod?,
        agents: [ReportJSONAgentRow],
        models: [ReportJSONModelUsage],
        series: [ReportJSONSeriesPoint],
        subscriptions: [String: [AgentSubscription]]
    ) {
        self.key = key
        self.totals = totals
        self.previous = previous
        self.agents = agents
        self.models = models
        self.series = series
        self.subscriptions = subscriptions
    }
}

/// Versioned, script-friendly JSON usage export payload for monthly or yearly reports.
public struct ReportJSONExport: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let kind: ReportJSONPeriodKind
    public let generatedAt: Date
    public let totals: ReportJSONTotals
    public let reports: [ReportJSONPeriod]

    public init(
        schemaVersion: Int = ReportJSONExport.currentSchemaVersion,
        kind: ReportJSONPeriodKind,
        generatedAt: Date,
        totals: ReportJSONTotals,
        reports: [ReportJSONPeriod]
    ) {
        self.schemaVersion = schemaVersion
        self.kind = kind
        self.generatedAt = generatedAt
        self.totals = totals
        self.reports = reports
    }
}
