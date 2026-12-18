import Foundation

// MARK: - Month rollups

/// One agent's monthly rollup. Per-client message counts only exist for
/// readers that parse their own sources (AutoClaw, DevEco); tokscale's graph
/// carries messages per day across all clients, so other agents report nil
/// rather than a fabricated number.
public struct MonthlyAgentRow: Identifiable, Sendable {
    public let id: String
    public var tokens = 0
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    public var reasoning = 0
    public var messages: Int?
    public var activeDays = 0
    /// per-model split, largest first; AutoClaw rows carry real in/out splits
    /// since AutoClawModelUse tracks them per entry
    public var models: [ModelSegment] = []

    public init(
        id: String,
        tokens: Int = 0,
        input: Int = 0,
        output: Int = 0,
        cacheRead: Int = 0,
        cacheWrite: Int = 0,
        reasoning: Int = 0,
        messages: Int? = nil,
        activeDays: Int = 0,
        models: [ModelSegment] = []
    ) {
        self.id = id
        self.tokens = tokens
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.reasoning = reasoning
        self.messages = messages
        self.activeDays = activeDays
        self.models = models
    }
}

/// The previous period's headline totals, attached by the builders so the
/// report card can print period-over-period deltas without reaching back
/// into the snapshot.
public struct ReportPrev: Sendable {
    public let key: String // "2026-10" or "2025"
    public let tokens: Int
    public let messages: Int
    public let activeDays: Int

    public init(key: String, tokens: Int, messages: Int, activeDays: Int) {
        self.key = key
        self.tokens = tokens
        self.messages = messages
        self.activeDays = activeDays
    }
}

public extension ReportPrev {
    init(_ report: some ReportData) {
        self.init(
            key: report.key,
            tokens: report.tokens,
            messages: report.messages,
            activeDays: report.activeDays
        )
    }
}

/// One calendar month across all agents, built from the same contributions
/// the dashboard uses. Days carry per-agent segments so the report chart
/// can stack by agent with theme colors.
public struct MonthReport: Identifiable, Sendable {
    public let key: String // "2026-10"
    public var tokens = 0
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    public var reasoning = 0
    public var messages = 0
    public var agents: [MonthlyAgentRow] = []
    public var models: [ModelSegment] = [] // across agents, largest first
    public var days: [DayContribution] = [] // ascending
    /// the newest earlier month that has data; nil for the oldest
    public var prev: ReportPrev?
    /// agent ids in the year's rank — the card's palette order, so an agent
    /// wears the same color on its month and year cards; set at assembly
    public var colorOrder: [String] = []

    public init(
        key: String,
        tokens: Int = 0,
        input: Int = 0,
        output: Int = 0,
        cacheRead: Int = 0,
        cacheWrite: Int = 0,
        reasoning: Int = 0,
        messages: Int = 0,
        agents: [MonthlyAgentRow] = [],
        models: [ModelSegment] = [],
        days: [DayContribution] = [],
        prev: ReportPrev? = nil,
        colorOrder: [String] = []
    ) {
        self.key = key
        self.tokens = tokens
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.reasoning = reasoning
        self.messages = messages
        self.agents = agents
        self.models = models
        self.days = days
        self.prev = prev
        self.colorOrder = colorOrder
    }

    public var id: String { key }
    public var activeDays: Int { days.filter { $0.totalTokens > 0 }.count }

    public var title: String {
        guard prefersChinese else { return key }
        let parts = key.split(separator: "-")
        guard parts.count == 2, let month = Int(parts[1]) else { return key }
        return "\(parts[0])年\(month)月"
    }
}

/// One calendar year rolled up from finished MonthReports, so the yearly
/// card always agrees with the sum of its monthly cards.
public struct YearReport: Identifiable, Sendable {
    public let key: String // "2026"
    public var tokens = 0
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    public var reasoning = 0
    public var messages = 0
    public var activeDays = 0
    public var agents: [MonthlyAgentRow] = []
    public var models: [ModelSegment] = []
    /// per-month totals stacked by agent, ascending ("2026-03" …)
    public var chart: [DayContribution] = []
    /// the newest earlier year that has data; nil for the oldest
    public var prev: ReportPrev?

    public init(
        key: String,
        tokens: Int = 0,
        input: Int = 0,
        output: Int = 0,
        cacheRead: Int = 0,
        cacheWrite: Int = 0,
        reasoning: Int = 0,
        messages: Int = 0,
        activeDays: Int = 0,
        agents: [MonthlyAgentRow] = [],
        models: [ModelSegment] = [],
        chart: [DayContribution] = [],
        prev: ReportPrev? = nil
    ) {
        self.key = key
        self.tokens = tokens
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.reasoning = reasoning
        self.messages = messages
        self.activeDays = activeDays
        self.agents = agents
        self.models = models
        self.chart = chart
        self.prev = prev
    }

    public var id: String { key }
    public var title: String { prefersChinese ? "\(key)年" : key }
}

/// Everything the shareable report card renders, so monthly and yearly
/// exports share one view and one image/CSV pipeline.
public protocol ReportData {
    /// file-name segment ("2026-10", "2026")
    var key: String { get }
    var title: String { get }
    /// card header eyebrow ("ZMeter · …")
    var eyebrow: String { get }
    var tokens: Int { get }
    var input: Int { get }
    var output: Int { get }
    var cacheRead: Int { get }
    var cacheWrite: Int { get }
    var reasoning: Int { get }
    var messages: Int { get }
    var activeDays: Int { get }
    var agents: [MonthlyAgentRow] { get }
    var models: [ModelSegment] { get }
    var chart: [DayContribution] { get }
    var chartTitle: String { get }
    var prev: ReportPrev? { get }
    /// palette rank for agent colors (see MonthReport.colorOrder)
    var colorOrder: [String] { get }
}

extension MonthReport: ReportData {
    public var eyebrow: String { L("Monthly usage report") }
    public var chart: [DayContribution] { days }
    public var chartTitle: String { L("Daily tokens by agent") }
}

extension YearReport: ReportData {
    public var eyebrow: String { L("Yearly usage report") }
    public var chartTitle: String { L("Monthly tokens by agent") }
    public var colorOrder: [String] { agents.map(\.id) }
}

// MARK: - Builder

/// Per-month accumulation state fed by SnapshotBuilder while it walks the
/// contributions; finalized into [MonthReport] once AutoClaw is folded in.
public struct MonthlyModelAcc {
    public var tokens = 0
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    public var reasoning = 0
    public var days: Set<String> = []

    public init(
        tokens: Int = 0,
        input: Int = 0,
        output: Int = 0,
        cacheRead: Int = 0,
        cacheWrite: Int = 0,
        reasoning: Int = 0,
        days: Set<String> = []
    ) {
        self.tokens = tokens
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.reasoning = reasoning
        self.days = days
    }
}

public struct MonthlyAgentAcc {
    public var tokens = 0
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    public var reasoning = 0
    public var messages = 0
    public var hasMessages = false
    public var dayTokens: [String: Int] = [:]
    public var models: [String: MonthlyModelAcc] = [:]

    public init() {}
}

protocol TokenCountable {
    var tokens: Int { get }
    var input: Int { get }
    var output: Int { get }
    var cacheRead: Int { get }
    var cacheWrite: Int { get }
    var reasoning: Int { get }
}

extension ModelSegment: TokenCountable {}
extension MonthlyAgentRow: TokenCountable {}
extension MonthReport: TokenCountable {}
extension MonthlyModelAcc: TokenCountable {}
extension MonthlyAgentAcc: TokenCountable {}

extension MonthlyModelAcc {
    mutating func add(_ item: some TokenCountable) {
        tokens = tokens.addingSaturating(item.tokens)
        input = input.addingSaturating(item.input)
        output = output.addingSaturating(item.output)
        cacheRead = cacheRead.addingSaturating(item.cacheRead)
        cacheWrite = cacheWrite.addingSaturating(item.cacheWrite)
        reasoning = reasoning.addingSaturating(item.reasoning)
    }

    mutating func merge(_ other: MonthlyModelAcc) {
        add(other)
        days.formUnion(other.days)
    }

    func segment(model: String) -> ModelSegment {
        ModelSegment(
            model: model,
            tokens: tokens,
            input: input,
            output: output,
            cacheRead: cacheRead,
            cacheWrite: cacheWrite,
            reasoning: reasoning
        )
    }
}

struct ReportAgentAccumulator {
    var totals = MonthlyModelAcc()
    var messages = 0
    var hasMessages = false
    var activeDays = 0
    var models: [String: MonthlyModelAcc] = [:]

    init() {}

    init(_ acc: MonthlyAgentAcc) {
        totals.add(acc)
        messages = acc.messages
        hasMessages = acc.hasMessages
        activeDays = acc.dayTokens.count
        models = acc.models
    }

    mutating func add(_ row: MonthlyAgentRow) {
        totals.add(row)
        if let msgs = row.messages {
            messages = messages.addingSaturating(msgs)
            hasMessages = true
        }
        activeDays = activeDays.addingSaturating(row.activeDays)
        for seg in row.models {
            models[seg.model, default: MonthlyModelAcc()].add(seg)
        }
    }
}

struct ReportChartEntry {
    let date: String
    let agentTokens: [(id: String, tokens: Int)]
    let totalTokens: Int
}

enum ReportAggregation {
    static func sortByTokensThenKey<Value>(
        _ dict: [String: Value],
        tokens: (Value) -> Int
    ) -> [(key: String, value: Value)] {
        dict.sorted {
            let lhsTokens = tokens($0.value)
            let rhsTokens = tokens($1.value)
            if lhsTokens != rhsTokens { return lhsTokens > rhsTokens }
            return $0.key < $1.key
        }
    }

    static func finalizeModels(_ models: [String: MonthlyModelAcc]) -> [ModelSegment] {
        sortByTokensThenKey(models, tokens: \.tokens).map { $0.value.segment(model: $0.key) }
    }

    static func finalizeAgents(_ agents: [String: ReportAgentAccumulator]) -> [MonthlyAgentRow] {
        sortByTokensThenKey(agents, tokens: \.totals.tokens).map { id, acc in
            MonthlyAgentRow(
                id: id,
                tokens: acc.totals.tokens,
                input: acc.totals.input,
                output: acc.totals.output,
                cacheRead: acc.totals.cacheRead,
                cacheWrite: acc.totals.cacheWrite,
                reasoning: acc.totals.reasoning,
                messages: acc.hasMessages ? acc.messages : nil,
                activeDays: acc.activeDays,
                models: finalizeModels(acc.models)
            )
        }
    }

    static func sumTotals(_ rows: [some TokenCountable]) -> MonthlyModelAcc {
        var totals = MonthlyModelAcc()
        for row in rows {
            totals.add(row)
        }
        return totals
    }

    static func buildChart(
        entries: [ReportChartEntry],
        rankedBy agents: [MonthlyAgentRow]
    ) -> [DayContribution] {
        let rank = Dictionary(uniqueKeysWithValues: agents.enumerated().map { ($1.id, $0) })
        return entries.map { entry in
            let segments = entry.agentTokens
                .sorted { (rank[$0.id] ?? .max) < (rank[$1.id] ?? .max) }
                .map { item in
                    ModelSegment(
                        model: item.id, tokens: item.tokens,
                        input: 0, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0
                    )
                }
            return DayContribution(date: entry.date, segments: segments, totalTokens: entry.totalTokens)
        }
    }

    static func linkPredecessors<Report: ReportData>(
        _ reports: inout [Report],
        prev keyPath: WritableKeyPath<Report, ReportPrev?>
    ) {
        for idx in reports.indices.dropLast() {
            reports[idx][keyPath: keyPath] = ReportPrev(reports[idx + 1])
        }
    }
}

public enum MonthlyBuilder {
    public static func finalize(
        _ monthAgents: [String: [String: MonthlyAgentAcc]],
        monthMessages: [String: Int]
    ) -> [MonthReport] {
        var reports: [MonthReport] = monthAgents.keys.sorted(by: >).map { key in
            let byAgent = monthAgents[key] ?? [:]
            var agentAccs: [String: ReportAgentAccumulator] = [:]
            var modelTotals: [String: MonthlyModelAcc] = [:]
            var dayTokens: [String: [String: Int]] = [:]

            for (id, acc) in byAgent {
                agentAccs[id] = ReportAgentAccumulator(acc)
                for (model, macc) in acc.models {
                    modelTotals[model, default: MonthlyModelAcc()].merge(macc)
                }
                for (day, tokens) in acc.dayTokens where tokens > 0 {
                    dayTokens[day, default: [:]][id] = tokens
                }
            }

            let agents = ReportAggregation.finalizeAgents(agentAccs)
            let models = ReportAggregation.finalizeModels(modelTotals)
            let chartEntries = dayTokens.keys.sorted().map { date in
                let items = (dayTokens[date] ?? [:]).map { (id: $0.key, tokens: $0.value) }
                return ReportChartEntry(
                    date: date,
                    agentTokens: items,
                    totalTokens: SafeNumerics.sumSaturating(items.map(\.tokens))
                )
            }
            let totals = ReportAggregation.sumTotals(agents)

            return MonthReport(
                key: key,
                tokens: totals.tokens,
                input: totals.input,
                output: totals.output,
                cacheRead: totals.cacheRead,
                cacheWrite: totals.cacheWrite,
                reasoning: totals.reasoning,
                messages: monthMessages[key] ?? 0,
                agents: agents,
                models: models,
                days: ReportAggregation.buildChart(entries: chartEntries, rankedBy: agents)
            )
        }
        ReportAggregation.linkPredecessors(&reports, prev: \.prev)
        return reports
    }
}

/// Rolls finished months into years — tokens/message sums land on the
/// monthly cards' totals by construction, and a day never spans two months,
/// so activeDays sums exactly.
public enum YearlyBuilder {
    public static func finalize(from months: [MonthReport]) -> [YearReport] {
        let groups = Dictionary(grouping: months) { String($0.key.prefix(4)) }
        var years: [YearReport] = groups.keys.sorted(by: >).map { year in
            let yearMonths = (groups[year] ?? []).sorted { $0.key < $1.key }
            var totals = MonthlyModelAcc()
            var messages = 0
            var activeDays = 0
            var agentAccs: [String: ReportAgentAccumulator] = [:]
            var modelTotals: [String: MonthlyModelAcc] = [:]

            for month in yearMonths {
                totals.add(month)
                messages = messages.addingSaturating(month.messages)
                activeDays = activeDays.addingSaturating(month.activeDays)
                for seg in month.models {
                    modelTotals[seg.model, default: MonthlyModelAcc()].add(seg)
                }
                for agent in month.agents {
                    agentAccs[agent.id, default: ReportAgentAccumulator()].add(agent)
                }
            }

            let agents = ReportAggregation.finalizeAgents(agentAccs)
            let models = ReportAggregation.finalizeModels(modelTotals)
            let chartEntries = yearMonths.map { month in
                ReportChartEntry(
                    date: month.key,
                    agentTokens: month.agents.map { (id: $0.id, tokens: $0.tokens) },
                    totalTokens: month.tokens
                )
            }

            return YearReport(
                key: year,
                tokens: totals.tokens,
                input: totals.input,
                output: totals.output,
                cacheRead: totals.cacheRead,
                cacheWrite: totals.cacheWrite,
                reasoning: totals.reasoning,
                messages: messages,
                activeDays: activeDays,
                agents: agents,
                models: models,
                chart: ReportAggregation.buildChart(entries: chartEntries, rankedBy: agents)
            )
        }
        ReportAggregation.linkPredecessors(&years, prev: \.prev)
        return years
    }
}
