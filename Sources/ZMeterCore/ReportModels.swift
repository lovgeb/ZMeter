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
    public let key: String          // "2026-10" or "2025"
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
    public let key: String          // "2026-10"
    public var tokens = 0
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    public var reasoning = 0
    public var messages = 0
    public var agents: [MonthlyAgentRow] = []
    public var models: [ModelSegment] = []   // across agents, largest first
    public var days: [DayContribution] = []  // ascending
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
    public let key: String          // "2026"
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

public enum MonthlyBuilder {
    public static func finalize(
        _ monthAgents: [String: [String: MonthlyAgentAcc]],
        monthMessages: [String: Int]
    ) -> [MonthReport] {
        var reports: [MonthReport] = monthAgents.keys.sorted(by: >).map { key in
            let byAgent = monthAgents[key] ?? [:]
            var modelTotals: [String: MonthlyModelAcc] = [:]

            let agents = byAgent
                .sorted {
                    if $0.value.tokens != $1.value.tokens { return $0.value.tokens > $1.value.tokens }
                    return $0.key < $1.key
                }
                .map { id, acc -> MonthlyAgentRow in
                    let models = acc.models
                        .sorted {
                            if $0.value.tokens != $1.value.tokens { return $0.value.tokens > $1.value.tokens }
                            return $0.key < $1.key
                        }
                        .map { model, macc -> ModelSegment in
                            var total = modelTotals[model] ?? MonthlyModelAcc()
                            total.tokens = total.tokens.addingSaturating(macc.tokens)
                            total.input = total.input.addingSaturating(macc.input)
                            total.output = total.output.addingSaturating(macc.output)
                            total.cacheRead = total.cacheRead.addingSaturating(macc.cacheRead)
                            total.cacheWrite = total.cacheWrite.addingSaturating(macc.cacheWrite)
                            total.reasoning = total.reasoning.addingSaturating(macc.reasoning)
                            total.days.formUnion(macc.days)
                            modelTotals[model] = total
                            return ModelSegment(
                                model: model,
                                tokens: macc.tokens,
                                input: macc.input,
                                output: macc.output,
                                cacheRead: macc.cacheRead,
                                cacheWrite: macc.cacheWrite,
                                reasoning: macc.reasoning
                            )
                        }
                    return MonthlyAgentRow(
                        id: id,
                        tokens: acc.tokens,
                        input: acc.input,
                        output: acc.output,
                        cacheRead: acc.cacheRead,
                        cacheWrite: acc.cacheWrite,
                        reasoning: acc.reasoning,
                        messages: acc.hasMessages ? acc.messages : nil,
                        activeDays: acc.dayTokens.count,
                        models: models
                    )
                }

            let models = modelTotals
                .sorted {
                    if $0.value.tokens != $1.value.tokens { return $0.value.tokens > $1.value.tokens }
                    return $0.key < $1.key
                }
                .map { model, macc -> ModelSegment in
                    ModelSegment(
                        model: model,
                        tokens: macc.tokens,
                        input: macc.input,
                        output: macc.output,
                        cacheRead: macc.cacheRead,
                        cacheWrite: macc.cacheWrite,
                        reasoning: macc.reasoning
                    )
                }

            let rank = Dictionary(uniqueKeysWithValues: agents.enumerated().map { ($1.id, $0) })
            var dayTokens: [String: [String: Int]] = [:]
            for (id, acc) in byAgent {
                for (day, tokens) in acc.dayTokens where tokens > 0 {
                    dayTokens[day, default: [:]][id] = tokens
                }
            }
            let days = dayTokens.keys.sorted().map { date -> DayContribution in
                let byClient = dayTokens[date] ?? [:]
                let segments = byClient
                    .sorted { (rank[$0.key] ?? .max) < (rank[$1.key] ?? .max) }
                    .map { id, tokens in
                        ModelSegment(
                            model: id,
                            tokens: tokens,
                            input: 0,
                            output: 0,
                            cacheRead: 0,
                            cacheWrite: 0,
                            reasoning: 0
                        )
                    }
                return DayContribution(
                    date: date,
                    segments: segments,
                    totalTokens: SafeNumerics.sumSaturating(segments.map(\.tokens))
                )
            }

            return MonthReport(
                key: key,
                tokens: SafeNumerics.sumSaturating(agents.map(\.tokens)),
                input: SafeNumerics.sumSaturating(agents.map(\.input)),
                output: SafeNumerics.sumSaturating(agents.map(\.output)),
                cacheRead: SafeNumerics.sumSaturating(agents.map(\.cacheRead)),
                cacheWrite: SafeNumerics.sumSaturating(agents.map(\.cacheWrite)),
                reasoning: SafeNumerics.sumSaturating(agents.map(\.reasoning)),
                messages: monthMessages[key] ?? 0,
                agents: agents,
                models: models,
                days: days
            )
        }
        for idx in reports.indices.dropLast() {
            reports[idx].prev = ReportPrev(reports[idx + 1])
        }
        return reports
    }
}

/// Rolls finished months into years — tokens/message sums land on the
/// monthly cards' totals by construction, and a day never spans two months,
/// so activeDays sums exactly.
public enum YearlyBuilder {
    private struct YearAgentAcc {
        var tokens = 0
        var input = 0
        var output = 0
        var cacheRead = 0
        var cacheWrite = 0
        var reasoning = 0
        var messages = 0
        var hasMessages = false
        var models: [String: MonthlyModelAcc] = [:]
    }

    public static func finalize(from months: [MonthReport]) -> [YearReport] {
        let groups = Dictionary(grouping: months) { String($0.key.prefix(4)) }
        var years: [YearReport] = groups.keys.sorted(by: >).map { year -> YearReport in
            let ms = (groups[year] ?? []).sorted { $0.key < $1.key }
            var report = YearReport(key: year)
            var agents: [String: YearAgentAcc] = [:]
            var modelTotals: [String: MonthlyModelAcc] = [:]
            var agentDays: [String: Int] = [:]

            for month in ms {
                report.tokens = report.tokens.addingSaturating(month.tokens)
                report.input = report.input.addingSaturating(month.input)
                report.output = report.output.addingSaturating(month.output)
                report.cacheRead = report.cacheRead.addingSaturating(month.cacheRead)
                report.cacheWrite = report.cacheWrite.addingSaturating(month.cacheWrite)
                report.reasoning = report.reasoning.addingSaturating(month.reasoning)
                report.messages = report.messages.addingSaturating(month.messages)
                report.activeDays = report.activeDays.addingSaturating(month.activeDays)
                for seg in month.models {
                    var total = modelTotals[seg.model] ?? MonthlyModelAcc()
                    total.tokens = total.tokens.addingSaturating(seg.tokens)
                    total.input = total.input.addingSaturating(seg.input)
                    total.output = total.output.addingSaturating(seg.output)
                    total.cacheRead = total.cacheRead.addingSaturating(seg.cacheRead)
                    total.cacheWrite = total.cacheWrite.addingSaturating(seg.cacheWrite)
                    total.reasoning = total.reasoning.addingSaturating(seg.reasoning)
                    modelTotals[seg.model] = total
                }
                for agent in month.agents {
                    agentDays[agent.id] = (agentDays[agent.id] ?? 0).addingSaturating(agent.activeDays)
                    var acc = agents[agent.id] ?? YearAgentAcc()
                    acc.tokens = acc.tokens.addingSaturating(agent.tokens)
                    acc.input = acc.input.addingSaturating(agent.input)
                    acc.output = acc.output.addingSaturating(agent.output)
                    acc.cacheRead = acc.cacheRead.addingSaturating(agent.cacheRead)
                    acc.cacheWrite = acc.cacheWrite.addingSaturating(agent.cacheWrite)
                    acc.reasoning = acc.reasoning.addingSaturating(agent.reasoning)
                    if let msgs = agent.messages {
                        acc.messages = acc.messages.addingSaturating(msgs)
                        acc.hasMessages = true
                    }
                    for seg in agent.models {
                        var macc = acc.models[seg.model] ?? MonthlyModelAcc()
                        macc.tokens = macc.tokens.addingSaturating(seg.tokens)
                        macc.input = macc.input.addingSaturating(seg.input)
                        macc.output = macc.output.addingSaturating(seg.output)
                        macc.cacheRead = macc.cacheRead.addingSaturating(seg.cacheRead)
                        macc.cacheWrite = macc.cacheWrite.addingSaturating(seg.cacheWrite)
                        macc.reasoning = macc.reasoning.addingSaturating(seg.reasoning)
                        acc.models[seg.model] = macc
                    }
                    agents[agent.id] = acc
                }
                let segments = month.agents
                    .sorted {
                        if $0.tokens != $1.tokens { return $0.tokens > $1.tokens }
                        return $0.id < $1.id
                    }
                    .map { agent in
                        ModelSegment(
                            model: agent.id,
                            tokens: agent.tokens,
                            input: 0,
                            output: 0,
                            cacheRead: 0,
                            cacheWrite: 0,
                            reasoning: 0
                        )
                    }
                report.chart.append(DayContribution(
                    date: month.key,
                    segments: segments,
                    totalTokens: month.tokens
                ))
            }

            report.agents = agents
                .sorted {
                    if $0.value.tokens != $1.value.tokens { return $0.value.tokens > $1.value.tokens }
                    return $0.key < $1.key
                }
                .map { id, acc in
                    MonthlyAgentRow(
                        id: id,
                        tokens: acc.tokens,
                        input: acc.input,
                        output: acc.output,
                        cacheRead: acc.cacheRead,
                        cacheWrite: acc.cacheWrite,
                        reasoning: acc.reasoning,
                        messages: acc.hasMessages ? acc.messages : nil,
                        activeDays: agentDays[id] ?? 0,
                        models: acc.models
                            .sorted {
                                if $0.value.tokens != $1.value.tokens { return $0.value.tokens > $1.value.tokens }
                                return $0.key < $1.key
                            }
                            .map { model, macc in
                                ModelSegment(
                                    model: model,
                                    tokens: macc.tokens,
                                    input: macc.input,
                                    output: macc.output,
                                    cacheRead: macc.cacheRead,
                                    cacheWrite: macc.cacheWrite,
                                    reasoning: macc.reasoning
                                )
                            }
                    )
                }
            report.models = modelTotals
                .sorted {
                    if $0.value.tokens != $1.value.tokens { return $0.value.tokens > $1.value.tokens }
                    return $0.key < $1.key
                }
                .map { model, macc in
                    ModelSegment(
                        model: model,
                        tokens: macc.tokens,
                        input: macc.input,
                        output: macc.output,
                        cacheRead: macc.cacheRead,
                        cacheWrite: macc.cacheWrite,
                        reasoning: macc.reasoning
                    )
                }
            let rank = Dictionary(uniqueKeysWithValues: report.agents.enumerated().map { ($1.id, $0) })
            report.chart = report.chart.map { month in
                DayContribution(
                    date: month.date,
                    segments: month.segments.sorted { (rank[$0.model] ?? .max) < (rank[$1.model] ?? .max) },
                    totalTokens: month.totalTokens
                )
            }
            return report
        }
        for idx in years.indices.dropLast() {
            years[idx].prev = ReportPrev(years[idx + 1])
        }
        return years
    }
}
