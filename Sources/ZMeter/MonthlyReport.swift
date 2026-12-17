import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Month rollups

/// One agent's monthly rollup. Per-client message counts only exist for
/// readers that parse their own sources (AutoClaw, DevEco); tokscale's graph
/// carries messages per day across all clients, so other agents report nil
/// rather than a fabricated number.
struct MonthlyAgentRow: Identifiable {
    let id: String
    var tokens = 0
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0
    var reasoning = 0
    var messages: Int?
    var activeDays = 0
    /// per-model split, largest first; AutoClaw rows carry real in/out splits
    /// since AutoClawModelUse tracks them per entry
    var models: [ModelSegment] = []
}

/// The previous period's headline totals, attached by the builders so the
/// report card can print period-over-period deltas without reaching back
/// into the snapshot.
struct ReportPrev {
    let key: String          // "2026-10" or "2025"
    let tokens: Int
    let messages: Int
    let activeDays: Int
}

extension ReportPrev {
    init(_ report: some ReportData) {
        self.init(key: report.key, tokens: report.tokens,
                  messages: report.messages, activeDays: report.activeDays)
    }
}

/// One calendar month across all agents, built from the same contributions
/// the dashboard uses. Days carry per-agent segments so the report chart
/// can stack by agent with theme colors.
struct MonthReport: Identifiable {
    let key: String          // "2026-10"
    var tokens = 0
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0
    var reasoning = 0
    var messages = 0
    var agents: [MonthlyAgentRow] = []
    var models: [ModelSegment] = []   // across agents, largest first
    var days: [DayContribution] = []  // ascending
    /// the newest earlier month that has data; nil for the oldest
    var prev: ReportPrev?
    /// agent ids in the year's rank — the card's palette order, so an agent
    /// wears the same color on its month and year cards; set at assembly
    var colorOrder: [String] = []

    var id: String { key }
    var activeDays: Int { days.filter { $0.totalTokens > 0 }.count }

    var title: String {
        guard prefersChinese else { return key }
        let parts = key.split(separator: "-")
        guard parts.count == 2, let month = Int(parts[1]) else { return key }
        return "\(parts[0])年\(month)月"
    }
}

/// One calendar year rolled up from finished MonthReports, so the yearly
/// card always agrees with the sum of its monthly cards.
struct YearReport: Identifiable {
    let key: String          // "2026"
    var tokens = 0
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0
    var reasoning = 0
    var messages = 0
    var activeDays = 0
    var agents: [MonthlyAgentRow] = []
    var models: [ModelSegment] = []
    /// per-month totals stacked by agent, ascending ("2026-03" …)
    var chart: [DayContribution] = []
    /// the newest earlier year that has data; nil for the oldest
    var prev: ReportPrev?

    var id: String { key }
    var title: String { prefersChinese ? "\(key)年" : key }
}

/// Everything the shareable report card renders, so monthly and yearly
/// exports share one view and one image/CSV pipeline.
protocol ReportData {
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
    var eyebrow: String { L("Monthly usage report") }
    var chart: [DayContribution] { days }
    var chartTitle: String { L("Daily tokens by agent") }
}

extension YearReport: ReportData {
    var eyebrow: String { L("Yearly usage report") }
    var chartTitle: String { L("Monthly tokens by agent") }
    var colorOrder: [String] { agents.map(\.id) }
}

// MARK: - Builder

/// Per-month accumulation state fed by SnapshotBuilder while it walks the
/// contributions; finalized into [MonthReport] once AutoClaw is folded in.
struct MonthlyModelAcc {
    var tokens = 0
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0
    var reasoning = 0
    var days: Set<String> = []
}

struct MonthlyAgentAcc {
    var tokens = 0
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0
    var reasoning = 0
    var messages = 0
    var hasMessages = false
    var dayTokens: [String: Int] = [:]
    var models: [String: MonthlyModelAcc] = [:]
}

enum MonthlyBuilder {
    static func finalize(_ monthAgents: [String: [String: MonthlyAgentAcc]],
                         monthMessages: [String: Int]) -> [MonthReport] {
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

            // every bar stacks in the month's agent rank, so a client keeps
            // its slot from day to day instead of jumping with that day's volume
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
                        ModelSegment(model: id, tokens: tokens,
                                     input: 0, output: 0, cacheRead: 0,
                                     cacheWrite: 0, reasoning: 0)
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
        // newest first, so each month's predecessor is the next element
        for i in reports.indices.dropLast() {
            reports[i].prev = ReportPrev(reports[i + 1])
        }
        return reports
    }
}

/// Rolls finished months into years — tokens/message sums land on the
/// monthly cards' totals by construction, and a day never spans two months,
/// so activeDays sums exactly.
enum YearlyBuilder {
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

    static func finalize(from months: [MonthReport]) -> [YearReport] {
        let groups = Dictionary(grouping: months) { String($0.key.prefix(4)) }
        var years: [YearReport] = groups.keys.sorted(by: >).map { year -> YearReport in
            let ms = (groups[year] ?? []).sorted { $0.key < $1.key }
            var report = YearReport(key: year)
            var agents: [String: YearAgentAcc] = [:]
            var modelTotals: [String: MonthlyModelAcc] = [:]
            // per-agent active days, summed over months — a day never spans
            // two months, so the sum is exact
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
                    // partial-message sources stay honest: a year only
                    // reports counts if at least one month really knows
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
                        ModelSegment(model: agent.id, tokens: agent.tokens,
                                     input: 0, output: 0, cacheRead: 0,
                                     cacheWrite: 0, reasoning: 0)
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
                                ModelSegment(model: model, tokens: macc.tokens,
                                             input: macc.input, output: macc.output,
                                             cacheRead: macc.cacheRead, cacheWrite: macc.cacheWrite,
                                             reasoning: macc.reasoning)
                            }
                    )
                }
            report.models = modelTotals
                .sorted {
                    if $0.value.tokens != $1.value.tokens { return $0.value.tokens > $1.value.tokens }
                    return $0.key < $1.key
                }
                .map { model, macc in
                    ModelSegment(model: model, tokens: macc.tokens,
                                 input: macc.input, output: macc.output,
                                 cacheRead: macc.cacheRead, cacheWrite: macc.cacheWrite,
                                 reasoning: macc.reasoning)
                }
            // stack every month in the year's agent rank, matching the
            // monthly cards' fixed order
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
        for i in years.indices.dropLast() {
            years[i].prev = ReportPrev(years[i + 1])
        }
        return years
    }
}

// MARK: - Shared Projection & Subscription Helpers

/// Elapsed vs total calendar days in a monthly or yearly report period.
struct ReportPeriodSpan: Equatable {
    let elapsed: Int
    let total: Int

    var isRunning: Bool { elapsed < total }
}

/// Shared pace and running-period projection math used by report cards and tests.
struct ReportProjection: Equatable {
    let isMonth: Bool
    let span: ReportPeriodSpan
    let paceTokens: Int
    let projectedTotal: Int?

    /// Days in the period a report key names ("2026-10" → 31, "2025" → 365, "2024" → 366).
    static func periodLength(for key: String, calendar: Calendar = .current) -> Int? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        if parts.count == 2,
           let start = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: 1)) {
            return calendar.range(of: .day, in: .month, for: start)?.count
        }
        if parts.count == 1,
           let start = calendar.date(from: DateComponents(year: parts[0], month: 1, day: 1)) {
            return calendar.range(of: .day, in: .year, for: start)?.count
        }
        return nil
    }

    /// How far the period has lived: finished months/years are fully elapsed,
    /// the running one stops at `generatedAt`.
    static func periodSpan(
        for key: String,
        at generatedAt: Date = Date(),
        calendar: Calendar = .current
    ) -> ReportPeriodSpan? {
        guard let total = periodLength(for: key, calendar: calendar) else { return nil }
        let parts = key.split(separator: "-").compactMap { Int($0) }
        let now = calendar.dateComponents([.year, .month], from: generatedAt)
        let running = parts.count == 2
            ? parts[0] == now.year && parts[1] == now.month
            : parts.first == now.year
        guard running else { return ReportPeriodSpan(elapsed: total, total: total) }
        let elapsed = parts.count == 2
            ? calendar.component(.day, from: generatedAt)
            : (calendar.ordinality(of: .day, in: .year, for: generatedAt) ?? total)
        return ReportPeriodSpan(elapsed: min(max(elapsed, 1), total), total: total)
    }

    static func isRunningPeriod(
        for key: String,
        at generatedAt: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        periodSpan(for: key, at: generatedAt, calendar: calendar)?.isRunning ?? false
    }

    /// Computes exact daily (monthly report) or monthly-equivalent (yearly report) pace,
    /// and linear calendar-day end-of-period projection when the period is still running.
    static func calculate(
        tokens: Int,
        key: String,
        at generatedAt: Date = Date(),
        calendar: Calendar = .current
    ) -> ReportProjection? {
        guard tokens > 0, let span = periodSpan(for: key, at: generatedAt, calendar: calendar) else {
            return nil
        }
        let isMonth = key.contains("-")
        let divisor: Double = isMonth
            ? Double(span.elapsed)
            : Double(span.elapsed) / (Double(span.total) / 12.0)
        guard divisor > 0,
              let paceTokens = SafeNumerics.safeSaturatingRoundedInt(Double(tokens) / divisor) else {
            return nil
        }
        let projectedTotal: Int? = span.isRunning
            ? SafeNumerics.safeSaturatingRoundedInt(Double(tokens) * Double(span.total) / Double(span.elapsed))
            : nil
        return ReportProjection(
            isMonth: isMonth,
            span: span,
            paceTokens: paceTokens,
            projectedTotal: projectedTotal
        )
    }

    func formattedLine(chinese: Bool = prefersChinese) -> String {
        var text: String
        if isMonth {
            text = chinese
                ? "日均 \(Fmt.tokens(paceTokens))"
                : "\(Fmt.tokens(paceTokens))/day"
        } else {
            text = chinese
                ? "月均 \(Fmt.tokens(paceTokens))"
                : "\(Fmt.tokens(paceTokens))/mo"
        }
        if let projection = projectedTotal {
            text += chinese
                ? (isMonth ? " · 按当前节奏月底约 \(Fmt.tokens(projection))"
                           : " · 按当前节奏全年约 \(Fmt.tokens(projection))")
                : (isMonth ? " · ≈\(Fmt.tokens(projection)) by month end"
                           : " · ≈\(Fmt.tokens(projection)) for the year")
        }
        return text
    }
}

/// Active and zero-usage subscribed agent rows for a single report period.
struct ReportAgentRowSet {
    let active: [MonthlyAgentRow]
    let extraSubscribed: [MonthlyAgentRow]

    var all: [MonthlyAgentRow] { active + extraSubscribed }
}

/// Shared subscription filtering and zero-usage agent row builder so PNG cards
/// and CSV exports always report identical agent lists and subscriptions.
enum ReportSubscriptionScope {
    static func filteredSubscriptions(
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
        let window = ReportExporter.periodWindow(forReportKey: report.key, calendar: calendar)
        var result: [String: [AgentSubscription]] = [:]
        for (id, items) in subscriptions {
            let active = items.filter { sub in
                guard sub.isValid else { return false }
                if sub.startDate == nil && !includeAllConfigured && !activeIDs.contains(id) {
                    return false
                }
                if let window {
                    return sub.allocatedAmount(for: window, calendar: calendar) != nil
                }
                return true
            }
            if !active.isEmpty {
                result[id] = active
            }
        }
        return result
    }

    static func agentRows(
        for report: some ReportData,
        filteredSubscriptions subs: [String: [AgentSubscription]]
    ) -> ReportAgentRowSet {
        let activeIDs = Set(report.agents.map(\.id))
        let extraSubAgents: [MonthlyAgentRow] = subs.keys
            .filter { !activeIDs.contains($0) }
            .sorted { AgentStyle.displayName(for: $0) < AgentStyle.displayName(for: $1) }
            .map { MonthlyAgentRow(id: $0) }
        return ReportAgentRowSet(active: report.agents, extraSubscribed: extraSubAgents)
    }
}

/// The shareable report card (monthly and yearly). Rendered through
/// ImageRenderer in a fixed light scheme so the exported PNG looks identical
/// regardless of the system theme.
struct ReportCardView<D: ReportData>: View {
    let data: D
    let generatedAt: Date
    var subscriptions: [String: [AgentSubscription]] = [:]

    private var ink: Color { ExportCardStyle.ink }
    private var sub: Color { ExportCardStyle.sub }
    private var hairline: Color { ExportCardStyle.hairline }
    private var headerRule: Color { ExportCardStyle.headerRule }
    private var cardBorder: Color { ExportCardStyle.cardBorder }
    // brand accent for the report eyebrow; same blue as ModelColor rank #1
    private let accent = ModelColor.palette[0]
    private let positiveColor = Color(red: 0.08, green: 0.54, blue: 0.27)
    private let declineFg = Color(white: 0.34)
    private let declineBg = Color(white: 0.93)
    private let shareFill = Color(red: 0.36, green: 0.45, blue: 0.58)
    private let shareTrack = Color(red: 0.91, green: 0.93, blue: 0.96)
    private let enShortMonths = ["Jan", "Feb", "Mar", "Apr", "May", "Jun",
                                 "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// Brand-true per-agent colors shared with Dashboard By Agent view.
    private var agentColors: [String: Color] {
        Dictionary(
            uniqueKeysWithValues: data.agents.map {
                let color: Color = $0.id == "zcode"
                    ? Color(red: 0.20, green: 0.23, blue: 0.29)
                    : AgentStyle.color(for: $0.id)
                return ($0.id, color)
            }
        )
    }

    private struct DeltaInfo {
        let text: String
        let isPositive: Bool
        let isNeutral: Bool
    }

    var body: some View {
        let colors = agentColors
        let subs = reportSubscriptions
        VStack(alignment: .leading, spacing: 13) {
            header
            statRow(subs: subs)
            if !data.chart.isEmpty {
                chart(colors: colors)
            }
            if !data.agents.isEmpty {
                agentTable(subs: subs)
            }
            if !data.models.isEmpty {
                modelTable
            }
            footer(hasSubs: !subs.isEmpty, hasRentalIncome: subs.values.joined().contains(where: \.isIncome))
        }
        .exportCardCanvas(width: 640, padding: 26)
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 5) {
                    Circle()
                        .fill(accent)
                        .frame(width: 6, height: 6)
                    Text(prefersChinese ? "ZMeter · " + data.eyebrow : "ZMETER · " + data.eyebrow.uppercased())
                        .font(.system(size: 9.5, weight: .bold))
                        .tracking(prefersChinese ? 0 : 1.0)
                        .foregroundStyle(accent)
                }
                Text(data.title)
                    .font(.system(size: 27, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(ink)
            }
            Spacer()
            Text(L("generated at") + " " + ExportCardStyle.formattedStamp(from: generatedAt))
                .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                .foregroundStyle(sub)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.90), in: Capsule())
                .overlay { Capsule().strokeBorder(cardBorder, lineWidth: 0.6) }
        }
    }

    private var reportPeriodWindow: PeriodSnapshot? {
        ReportExporter.periodWindow(forReportKey: data.key)
    }

    private var reportSubscriptions: [String: [AgentSubscription]] {
        ReportSubscriptionScope.filteredSubscriptions(
            for: data,
            from: subscriptions,
            at: generatedAt
        )
    }

    private func statRow(subs: [String: [AgentSubscription]]) -> some View {
        let isMonth = data.key.contains("-")
        let window = reportPeriodWindow
        let hasDatedOrSubMonthCycle = subs.values.joined().contains {
            $0.startDate != nil || $0.cycle == .daily || $0.cycle == .weekly
        }
        let subTotal: String? = {
            guard !subs.isEmpty else { return nil }
            if hasDatedOrSubMonthCycle, let window {
                return SubscriptionFmt.periodTotal(subs, in: window)
            }
            return isMonth ? SubscriptionFmt.monthlyTotal(subs) : SubscriptionFmt.yearlyTotal(subs)
        }()
        let isSubIncome: Bool = {
            if let window {
                return SubscriptionFmt.isNetIncome(subs, in: window)
            }
            return SubscriptionFmt.isNetIncome(subs)
        }()
        let effectiveOther = TokenCompositionBar.effectiveOther(
            total: data.tokens,
            input: data.input,
            output: data.output,
            cacheRead: data.cacheRead,
            reasoning: data.reasoning
        )
        let totalDouble = Double(max(data.tokens, 1))

        return VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("total tokens"))
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(sub)
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Text(Fmt.tokens(data.tokens))
                                .font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(ink)
                                .lineLimit(1)
                            if let delta = deltaInfo(data.tokens, data.prev?.tokens) {
                                deltaBadge(delta)
                            }
                        }
                    }
                    .layoutPriority(2)

                    if let subTotal {
                        kpiDivider
                        stat(
                            subTotal,
                            L("subscriptions (kpi)"),
                            delta: isSubIncome
                                ? DeltaInfo(text: L("Net income"), isPositive: true, isNeutral: false)
                                : nil,
                            valueColor: isSubIncome ? positiveColor : nil
                        )
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    }

                    kpiDivider
                    stat(
                        DashboardView.countString(data.messages),
                        L("msgs (partial)"),
                        delta: deltaInfo(data.messages, data.prev?.messages)
                    )
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    kpiDivider
                    stat(
                        activeDaysText,
                        L("active days"),
                        delta: activeDaysDelta.map { DeltaInfo(text: $0, isPositive: false, isNeutral: true) }
                    )
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
                .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 7) {
                    TokenCompositionBar(
                        input: data.input,
                        output: data.output,
                        cacheRead: data.cacheRead,
                        reasoning: data.reasoning,
                        other: effectiveOther,
                        height: 5.5
                    )

                    HStack(alignment: .center, spacing: 12) {
                        tokenKindLegendItem(
                            color: ModelColor.cacheRead,
                            label: L("cache"),
                            tokens: data.cacheRead,
                            total: totalDouble
                        )
                        tokenKindLegendItem(
                            color: ModelColor.input,
                            label: L("in"),
                            tokens: data.input,
                            total: totalDouble
                        )
                        if data.reasoning > 0 {
                            tokenKindLegendItem(
                                color: ModelColor.reasoning,
                                label: L("reason (legend)"),
                                tokens: data.reasoning,
                                total: totalDouble
                            )
                        }
                        tokenKindLegendItem(
                            color: ModelColor.output,
                            label: L("out"),
                            tokens: data.output,
                            total: totalDouble
                        )
                        if effectiveOther > 0 {
                            tokenKindLegendItem(
                                color: Color.secondary.opacity(0.45),
                                label: L("other (legend)"),
                                tokens: effectiveOther,
                                total: totalDouble
                            )
                        }
                        Spacer(minLength: 0)
                    }
                }

                if let derived = derivedLine {
                    VStack(alignment: .leading, spacing: 6) {
                        Rectangle().fill(hairline).frame(height: 0.7)
                        HStack(spacing: 5) {
                            Image(systemName: "speedometer")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(accent.opacity(0.85))
                            Text(derived)
                                .font(.system(size: 9, weight: .medium).monospacedDigit())
                                .foregroundStyle(sub)
                        }
                    }
                }
            }
            .exportCardSurface(elevated: true)
    }

    private var kpiDivider: some View {
        Rectangle()
            .fill(hairline)
            .frame(width: 0.75)
            .padding(.vertical, 2)
    }

    private func tokenKindLegendItem(color: Color, label: String, tokens: Int, total: Double) -> some View {
        HStack(alignment: .center, spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(sub)
                .lineLimit(1)
            Text(Fmt.tokens(tokens))
                .font(.system(size: 9.5, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(ink)
                .lineLimit(1)
            if data.tokens > 0 {
                Text("(\(shareText(tokens, of: total)))")
                    .font(.system(size: 8.5).monospacedDigit())
                    .foregroundStyle(sub.opacity(0.85))
                    .lineLimit(1)
            }
        }
        .minimumScaleFactor(0.85)
    }

    private func deltaBadge(_ info: DeltaInfo) -> some View {
        let fg: Color = info.isNeutral ? sub : (info.isPositive ? positiveColor : declineFg)
        let bg: Color = info.isNeutral
            ? Color(white: 0.94)
            : (info.isPositive ? positiveColor.opacity(0.10) : declineBg)
        return Text(info.text)
            .font(.system(size: 8.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(fg)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(bg, in: Capsule())
    }

    private func stat(_ value: String, _ label: String,
                      delta: DeltaInfo? = nil, valueColor: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3.5) {
            Text(label)
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(sub)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 16.5, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(valueColor ?? ink)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            if let delta {
                deltaBadge(delta)
            }
        }
    }

    // MARK: period-over-period

    private func deltaInfo(_ current: Int, _ previous: Int?) -> DeltaInfo? {
        deltaInfo(Double(current), previous.map { Double($0) })
    }

    /// "vs 10月 +23%" for a finished period. A running one compares daily
    /// pace instead ("日均 vs 10月 +23%") — nine days against a full month
    /// would always read as a collapse. nil without a positive baseline.
    private func deltaInfo(_ current: Double, _ previous: Double?) -> DeltaInfo? {
        guard let previous, previous > 0, let prev = data.prev else { return nil }
        var now = current
        var base = previous
        var paced = false
        if let span = periodSpan, span.elapsed < span.total,
           let prevDays = ReportProjection.periodLength(for: prev.key) {
            now = current / Double(span.elapsed)
            base = previous / Double(prevDays)
            paced = true
        }
        let pct = (now - base) / base * 100
        guard pct.isFinite else { return nil }
        let magnitude: String
        if abs(pct) < 1 {
            magnitude = "<1"
        } else if let rounded = SafeNumerics.safeSaturatingRoundedInt(abs(pct)) {
            magnitude = "\(rounded)"
        } else {
            return nil
        }
        let isNeutral = abs(now - base) < 1e-9
        let change = isNeutral ? "0%" : "\(pct >= 0 ? "+" : "−")\(magnitude)%"
        let label = paced ? (prefersChinese ? "日均 " : "daily ") + prevLabel : prevLabel
        return DeltaInfo(text: "\(label) \(change)", isPositive: pct > 0, isNeutral: isNeutral)
    }

    /// the baseline's own active-day ratio ("vs 10月 31/31") — a percentage
    /// change in active days against a partial month says nothing useful
    private var activeDaysDelta: String? {
        guard let prev = data.prev, let days = ReportProjection.periodLength(for: prev.key) else { return nil }
        return "\(prevLabel) \(prev.activeDays)/\(days)"
    }

    /// the baseline period's short name: "vs 10月" / "vs Oct" / "vs 2025"
    private var prevLabel: String {
        guard let key = data.prev?.key else { return "" }
        let parts = key.split(separator: "-").compactMap { Int($0) }
        if parts.count == 2 {
            let month = parts[1]
            return prefersChinese ? "vs \(month)月" : "vs \(enShortMonths[month - 1])"
        }
        return "vs \(key)"
    }

    // MARK: period span

    /// how far the period has lived: finished months/years are fully
    /// elapsed, the running one stops at today
    private var periodSpan: ReportPeriodSpan? {
        ReportProjection.periodSpan(for: data.key, at: generatedAt)
    }

    private var activeDaysText: String {
        guard let span = periodSpan else { return "\(data.activeDays)" }
        return "\(data.activeDays)/\(span.elapsed)"
    }

    /// one quiet line of derived context — per-day (or per-month) token pace;
    /// while the period is still running, add where the pace lands by its end
    private var derivedLine: String? {
        ReportProjection.calculate(tokens: data.tokens, key: data.key, at: generatedAt)?.formattedLine()
    }

    private func chart(colors: [String: Color]) -> some View {
        let days = paddedChart
        let peakTokens = days.map(\.totalTokens).max() ?? 0
        return VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center) {
                    sectionLabel(data.chartTitle)
                    Spacer()
                    if let peak = peakLabel {
                        Text(peak)
                            .font(.system(size: 8.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(sub)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(shareTrack, in: Capsule())
                    }
                }
                VStack(spacing: 4) {
                    ZStack(alignment: .topTrailing) {
                        VStack(spacing: 0) {
                            Rectangle().fill(hairline).frame(height: 0.6)
                            Spacer()
                            Path { path in
                                path.move(to: CGPoint(x: 0, y: 0))
                                path.addLine(to: CGPoint(x: 600, y: 0))
                            }
                            .stroke(hairline, style: StrokeStyle(lineWidth: 0.6, dash: [2, 3]))
                            .frame(height: 1)
                            Spacer()
                        }
                        .frame(height: 96)

                        StackedBars(days: days, displayName: { AgentStyle.displayName(for: $0) },
                                    usesThemeColors: true, modelColors: colors)
                            .frame(height: 96)

                        if peakTokens > 0 {
                            Text(Fmt.tokens(peakTokens))
                                .font(.system(size: 7.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(sub.opacity(0.75))
                                .padding(.top, 2)
                                .padding(.trailing, 2)
                        }
                    }
                    Rectangle()
                        .fill(headerRule)
                        .frame(height: 0.7)
                    chartAxis(days)
                }
                Rectangle()
                    .fill(hairline)
                    .frame(height: 0.6)
                    .padding(.top, 1)
                agentLegend(colors: colors)
            }
            .exportCardSurface()
    }

    /// calendar-complete bars: inactive days keep their slot as honest gaps
    /// instead of compressing the timeline
    private var paddedChart: [DayContribution] {
        guard !data.chart.isEmpty else { return [] }
        let existing = Dictionary(data.chart.map { ($0.date, $0) },
                                  uniquingKeysWith: { first, _ in first })
        let calendar = Calendar.current
        let parts = data.key.split(separator: "-").compactMap { Int($0) }
        var keys: [String] = []
        if parts.count == 2, let total = ReportProjection.periodLength(for: data.key) {
            let span = max(periodSpan?.elapsed ?? total, maxExistingDay(Set(existing.keys)))
            for day in 1...span {
                keys.append(String(format: "%04d-%02d-%02d", parts[0], parts[1], day))
            }
        } else if parts.count == 1, let year = parts.first {
            let now = calendar.dateComponents([.year, .month], from: generatedAt)
            let span = max(year == now.year ? (now.month ?? 12) : 12, existing.keys.count)
            for month in 1...span {
                keys.append(String(format: "%04d-%02d", year, month))
            }
        } else {
            return data.chart
        }
        return keys.map { existing[$0] ?? DayContribution(date: $0, segments: [],
                                                          totalTokens: 0) }
    }

    /// largest day number seen in the data, so a stray key never falls off
    /// the padded axis
    private func maxExistingDay(_ keys: Set<String>) -> Int {
        keys.compactMap { Int($0.split(separator: "-").last ?? Substring()) }.max() ?? 0
    }

    /// one caption per bar slot — 31 slim digits or 12 month names all fit
    private func chartAxis(_ days: [DayContribution]) -> some View {
        HStack(spacing: 2) {
            ForEach(days) { day in
                Text(axisLabel(for: day.date))
                    .font(.system(size: 8).monospacedDigit())
                    .foregroundStyle(sub.opacity(0.82))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }

    private var peakLabel: String? {
        guard let day = data.chart.max(by: { $0.totalTokens < $1.totalTokens }),
              day.totalTokens > 0 else { return nil }
        return "\(L("peak")) \(shortDate(day.date)) · \(Fmt.tokens(day.totalTokens))"
    }

    /// "4" from a day key; "10月"/"Oct" from a month key
    private func axisLabel(for date: String) -> String {
        let parts = date.split(separator: "-").compactMap { Int($0) }
        if parts.count == 3, let day = parts.last {
            return "\(day)"
        }
        if parts.count == 2, let month = parts.last {
            return prefersChinese ? "\(month)月" : enShortMonths[month - 1]
        }
        return date
    }

    /// "11/4" from a day key; falls through to the month label
    private func shortDate(_ date: String) -> String {
        let parts = date.split(separator: "-").compactMap { Int($0) }
        if parts.count == 3 {
            return "\(parts[1])/\(parts[2])"
        }
        return axisLabel(for: date)
    }

    /// "<1%" rather than a truncated "0%" for small-but-real agents
    private func shareText(_ tokens: Int, of total: Double) -> String {
        let pct = Double(tokens) / total * 100
        return tokens > 0 && pct < 1 ? "<1%" : "\(Int(pct.rounded()))%"
    }

    private func agentLegend(colors: [String: Color]) -> some View {
        let total = Double(max(data.tokens, 1))
        return LazyVGrid(
            // two columns like the dashboard legends — full agent names
            // always fit, no truncation; the wide gutter keeps a left-column
            // value from reading as the label of the right column's dot
            columns: [
                GridItem(.flexible(), spacing: 28, alignment: .leading),
                GridItem(.flexible(), alignment: .leading),
            ],
            alignment: .leading,
            spacing: 4
        ) {
            ForEach(data.agents) { agent in
                HStack(spacing: 5) {
                    Circle()
                        .fill(colors[agent.id] ?? AgentStyle.color(for: agent.id))
                        .frame(width: 7, height: 7)
                        .overlay {
                            Circle().strokeBorder(
                                AgentStyle.isLight(agent.id) ? Color.black.opacity(0.25) : Color.clear,
                                lineWidth: 0.5
                            )
                        }
                    Text(AgentStyle.displayName(for: agent.id))
                        .font(.system(size: 10))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Text("\(Fmt.tokens(agent.tokens)) · \(shareText(agent.tokens, of: total))")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(sub)
                }
            }
        }
    }

    private func agentTable(subs: [String: [AgentSubscription]]) -> some View {
        let isMonth = data.key.contains("-")
        let hasSubs = !subs.isEmpty
        let tokenWidth: CGFloat = hasSubs ? 74 : 88
        let msgsWidth: CGFloat = hasSubs ? 64 : 76
        let daysWidth: CGFloat = hasSubs ? 72 : 82
        let subWidth: CGFloat = 134

        let rowSet = ReportSubscriptionScope.agentRows(for: data, filteredSubscriptions: subs)
        let extraSubAgents = rowSet.extraSubscribed
        let allRows = rowSet.all

        let countText: String = {
            if extraSubAgents.isEmpty {
                return "\(allRows.count) \(prefersChinese ? "个 Agent" : (allRows.count == 1 ? "agent" : "agents"))"
            }
            return prefersChinese
                ? "\(data.agents.count) 个活跃 · 共 \(allRows.count) 项"
                : "\(data.agents.count) active · \(allRows.count) total"
        }()

        return VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    sectionLabel(L("Agent detail"))
                    Spacer()
                    Text(countText)
                        .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(sub)
                }
                HStack(spacing: 10) {
                    Text(L("Agent"))
                        .font(.system(size: 8.5, weight: .semibold))
                        .tracking(prefersChinese ? 0 : 0.4)
                        .foregroundStyle(sub)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    tableHead(L("Tokens"), tokenWidth)
                    tableHead(L("msgs"), msgsWidth)
                    tableHead(L("active days"), daysWidth)
                    if hasSubs {
                        tableHead(L("Subscription"), subWidth)
                    }
                }
                .padding(.bottom, 4)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(headerRule).frame(height: 0.8)
                }
                VStack(spacing: 0) {
                    ForEach(Array(allRows.enumerated()), id: \.element.id) { index, agent in
                        let isZeroSubOnly = agent.tokens == 0
                        HStack(alignment: .center, spacing: 10) {
                            HStack(spacing: 7) {
                                AgentIconView(clientID: agent.id, size: 18, ringColor: Color.black.opacity(0.14))
                                Text(AgentStyle.displayName(for: agent.id))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(isZeroSubOnly ? sub : ink)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            cell(isZeroSubOnly ? "—" : Fmt.tokens(agent.tokens), tokenWidth, color: isZeroSubOnly ? sub : nil)
                            cell(agent.messages.map(DashboardView.countString) ?? "—", msgsWidth, color: sub, weight: .regular)
                            cell(isZeroSubOnly ? "—" : "\(agent.activeDays)", daysWidth, color: sub, weight: .regular)
                            if hasSubs {
                                agentSubscriptionCell(subs[agent.id] ?? [], isMonth: isMonth, width: subWidth)
                            }
                        }
                        .padding(.vertical, 6)
                        .overlay(alignment: .bottom) {
                            if index < allRows.count - 1 {
                                Rectangle().fill(hairline).frame(height: 0.6)
                            }
                        }
                    }
                }
                if let unattributed = unattributedMessages {
                    Text(prefersChinese
                         ? "另有 \(DashboardView.countString(unattributed)) 条消息来自不区分 Agent 的来源"
                         : "+\(DashboardView.countString(unattributed)) msgs from sources that don't split by agent")
                        .font(.system(size: 8.5))
                        .foregroundStyle(sub)
                        .padding(.top, 2)
                }
            }
            .exportCardSurface()
    }

    @ViewBuilder
    private func agentSubscriptionCell(
        _ agentSubs: [AgentSubscription],
        isMonth: Bool,
        width: CGFloat
    ) -> some View {
        let window = reportPeriodWindow
        let hasDatedOrSubMonth = agentSubs.contains {
            $0.startDate != nil || $0.cycle == .daily || $0.cycle == .weekly
        }
        if agentSubs.isEmpty {
            cell("—", width, color: sub, weight: .regular)
        } else if agentSubs.count > 1 {
            let allocated: [AllocatedSubscription] = window.map { win in
                agentSubs.compactMap { sub in
                    sub.allocatedAmount(for: win).map { AllocatedSubscription(subscription: sub, allocatedAmount: $0) }
                }
            } ?? []
            let net: String? = (hasDatedOrSubMonth && !allocated.isEmpty)
                ? SubscriptionFmt.periodTotal(for: allocated)
                : (isMonth ? SubscriptionFmt.monthlyTotal(for: agentSubs) : SubscriptionFmt.yearlyTotal(for: agentSubs))
            let isIncome = !allocated.isEmpty
                ? SubscriptionFmt.isNetIncome(for: allocated)
                : SubscriptionFmt.isNetIncome(for: agentSubs)
            let breakdown = SubscriptionFmt.combinedSummary(agentSubs)
            VStack(alignment: .trailing, spacing: 1) {
                Text(net ?? breakdown)
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(isIncome ? positiveColor : ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                Text(breakdown)
                    .font(.system(size: 8).monospacedDigit())
                    .foregroundStyle(sub.opacity(0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }
            .frame(width: width, alignment: .trailing)
        } else if let single = agentSubs.first {
            let alloc = window.flatMap { single.allocatedAmount(for: $0) }
            let matchesPeriod = alloc.map { abs($0 - single.amount) < 0.01 }
                ?? (single.startDate == nil
                    && ((isMonth && single.cycle == .monthly) || (!isMonth && single.cycle == .yearly)))
            if matchesPeriod {
                cell(
                    single.formatted,
                    width,
                    color: single.isIncome ? positiveColor : ink,
                    weight: .semibold
                )
            } else {
                let normalized: String = {
                    if let alloc, hasDatedOrSubMonth {
                        return SubscriptionFmt.amount(alloc, currency: single.currency)
                    }
                    return isMonth ? single.formattedMonthly : single.formattedYearly
                }()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(normalized)
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(single.isIncome ? positiveColor : ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                    Text(single.formatted)
                        .font(.system(size: 8).monospacedDigit())
                        .foregroundStyle(sub.opacity(0.85))
                        .lineLimit(1)
                }
                .frame(width: width, alignment: .trailing)
            }
        }
    }

    /// messages the headline counts but no agent row can claim — tokscale
    /// only reports per-day totals across clients — so the column reconciles
    private var unattributedMessages: Int? {
        let attributed = SafeNumerics.sumSaturating(data.agents.compactMap(\.messages))
        let rest = data.messages.subtractingClampedToZero(attributed)
        return rest > 0 ? rest : nil
    }

    private var modelTable: some View {
        let ranked = data.models.sorted {
            if $0.tokens != $1.tokens { return $0.tokens > $1.tokens }
            return $0.model < $1.model
        }
        let visible = Array(ranked.prefix(12))
        let rest = ranked.dropFirst(12)
        let total = Double(max(data.tokens, 1))
        let ownerIDs = mainAgentIDByModel
        return VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    sectionLabel(L("Model detail"))
                    Spacer()
                    Text("\(ranked.count) \(prefersChinese ? "个模型" : (ranked.count == 1 ? "model" : "models"))")
                        .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(sub)
                }
                HStack(spacing: 10) {
                    Text(L("Model"))
                        .font(.system(size: 8.5, weight: .semibold))
                        .tracking(prefersChinese ? 0 : 0.4)
                        .foregroundStyle(sub)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    tableHead(L("token share"), 146)
                    tableHead(L("top agent"), 114, alignment: .leading)
                    tableHead(L("Tokens"), 74)
                }
                .padding(.bottom, 4)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(headerRule).frame(height: 0.8)
                }
                VStack(spacing: 0) {
                    ForEach(Array(visible.enumerated()), id: \.element.id) { index, segment in
                        HStack(alignment: .center, spacing: 10) {
                            Text(segment.model)
                                .font(.system(size: 10.5, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            HStack(alignment: .center, spacing: 6) {
                                shareBar(segment, total: total)
                                    .frame(height: 6)
                                Text(shareText(segment.tokens, of: total))
                                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(sub)
                                    .frame(width: 30, alignment: .trailing)
                            }
                            .frame(width: 146, alignment: .trailing)
                            HStack(alignment: .center, spacing: 5) {
                                if let ownerID = ownerIDs[segment.model] {
                                    AgentIconView(clientID: ownerID, size: 12, ringColor: Color.black.opacity(0.14))
                                    Text(AgentStyle.displayName(for: ownerID))
                                        .font(.system(size: 9))
                                        .foregroundStyle(sub)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            }
                            .frame(width: 114, alignment: .leading)
                            cell(Fmt.tokens(segment.tokens), 74)
                        }
                        .padding(.vertical, 5)
                        .overlay(alignment: .bottom) {
                            if index < visible.count - 1 {
                                Rectangle().fill(hairline).frame(height: 0.6)
                            }
                        }
                    }
                }
                if !rest.isEmpty {
                    let restTokens = Fmt.tokens(SafeNumerics.sumSaturating(rest.map(\.tokens)))
                    let restLabel = prefersChinese
                        ? "其余 \(rest.count) 个模型合计 \(restTokens)"
                        : "\(rest.count) more \(rest.count == 1 ? "model" : "models") · \(restTokens)"
                    Text(restLabel)
                        .font(.system(size: 8.5))
                        .foregroundStyle(sub)
                        .padding(.top, 2)
                }
            }
            .exportCardSurface()
    }

    /// single neutral tint — model rows must not borrow the agent palette,
    /// or blue would mean Oh My Pi in the chart and gemini-3.8-flash here
    private func shareBar(_ segment: ModelSegment, total: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(shareTrack)
                Capsule()
                    .fill(shareFill)
                    .frame(width: max(3, geo.size.width * CGFloat(Double(segment.tokens) / total)))
            }
        }
    }

    /// heaviest user of each model — the agent×model cross the CSV already
    /// carries, surfaced inline
    private var mainAgentIDByModel: [String: String] {
        var best: [String: (agent: String, tokens: Int)] = [:]
        for agent in data.agents {
            for segment in agent.models {
                if segment.tokens > (best[segment.model]?.tokens ?? 0) {
                    best[segment.model] = (agent: agent.id, tokens: segment.tokens)
                }
            }
        }
        return best.mapValues(\.agent)
    }

    private func tableHead(_ label: String, _ width: CGFloat, alignment: HorizontalAlignment = .trailing) -> some View {
        Text(label)
            .font(.system(size: 8.5, weight: .semibold))
            .tracking(prefersChinese ? 0 : 0.4)
            .foregroundStyle(sub)
            .frame(width: width, alignment: alignment == .leading ? .leading : .trailing)
    }

    private func cell(_ text: String, _ width: CGFloat, color: Color? = nil,
                      weight: Font.Weight = .semibold) -> some View {
        Text(text)
            .font(.system(size: 11, weight: weight).monospacedDigit())
            .foregroundStyle(color ?? ink)
            .multilineTextAlignment(.trailing)
            .frame(width: width, alignment: .trailing)
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .bold))
            .tracking(prefersChinese ? 0 : 0.9)
            .foregroundStyle(sub)
    }

    private func footer(hasSubs: Bool, hasRentalIncome: Bool = false) -> some View {
        let zhSubNote = hasRentalIncome
            ? "订阅价格为用户自行设定的各 Agent 订阅费用（负数表示出租收益）。"
            : "订阅价格为用户自行设定的各 Agent 订阅费用。"
        let enSubNote = hasRentalIncome
            ? "subscription prices are user-configured per agent (negative = rental income). "
            : "subscription prices are user-configured per agent. "
        let zhText = hasSubs
            ? "按总 token 排序；\(zhSubNote)数据来自本机 tokscale 与 ZMeter 读取器；调用次数仅统计支持的来源。"
            : "按总 token 排序。数据来自本机 tokscale 与 ZMeter 读取器；调用次数仅统计支持的来源。"
        let enText = hasSubs
            ? "Sorted by total tokens; \(enSubNote)Data from local tokscale and ZMeter readers; message counts only where the source provides them."
            : "Sorted by total tokens. Data from local tokscale and ZMeter readers; message counts only where the source provides them."
        return Text(prefersChinese ? zhText : enText)
            .font(.system(size: 8.5))
            .foregroundStyle(sub)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Exporter

@MainActor
enum ReportExporter {
    #if DEBUG
    private static var debugExported = false

    /// ZMETER_EXPORT_TEST=1: on the first built snapshot, write the newest
    /// month's and year's PNG plus both CSVs to a private per-user temporary
    /// directory with no save panels — verification hook.
    static func debugExportIfRequested(snapshot: UsageSnapshot?,
                                       subscriptions: [String: [AgentSubscription]] = [:]) {
        guard ProcessInfo.processInfo.environment["ZMETER_EXPORT_TEST"] == "1",
              !debugExported,
              let snapshot, !snapshot.months.isEmpty else { return }
        debugExported = true
        _ = writeDebugExport(snapshot: snapshot, subscriptions: subscriptions)
    }

    @discardableResult
    static func writeDebugExport(
        snapshot: UsageSnapshot,
        subscriptions: [String: [AgentSubscription]] = [:],
        directory: URL? = nil,
        renderMonthPNG: ((MonthReport) -> Data?)? = nil,
        renderYearPNG: ((YearReport) -> Data?)? = nil
    ) -> URL? {
        let fileManager = FileManager.default
        let dir = directory ?? fileManager.temporaryDirectory.appendingPathComponent(
            "zmeter-export-\(UUID().uuidString)",
            isDirectory: true
        )
        do {
            try fileManager.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            print("[ZMeter] debug export directory creation failed: \(error.localizedDescription)")
            return nil
        }

        let monthRenderer = renderMonthPNG ?? { imageData(for: $0, subscriptions: subscriptions) }
        let yearRenderer = renderYearPNG ?? { imageData(for: $0, subscriptions: subscriptions) }

        do {
            if let month = snapshot.months.first, let png = monthRenderer(month) {
                try png.write(to: dir.appending(component: "ZMeter-\(month.key).png"), options: .atomic)
            }
            if let year = snapshot.years.first, let png = yearRenderer(year) {
                try png.write(to: dir.appending(component: "ZMeter-\(year.key).png"), options: .atomic)
            }
            try csvData(for: snapshot.months, subscriptions: subscriptions)
                .write(to: dir.appending(component: "ZMeter-monthly.csv"), options: .atomic)
            try yearCSVData(for: snapshot.years, subscriptions: subscriptions)
                .write(to: dir.appending(component: "ZMeter-yearly.csv"), options: .atomic)
            print("[ZMeter] debug export written to \(dir.path(percentEncoded: false))")
            return dir
        } catch {
            print("[ZMeter] debug export write failed: \(error.localizedDescription)")
            return nil
        }
    }
    #endif

    private static let errorLogPrefix = "[ZMeter] export failed:"

    @discardableResult
    static func saveImage(_ data: some ReportData, subscriptions: [String: [AgentSubscription]] = [:]) -> URL? {
        saveImage(
            data,
            subscriptions: subscriptions,
            chooseURL: { ExportPipeline.savePanel(name: "ZMeter-\(data.key).png", type: .png) },
            renderPNG: { renderPNGData(for: data, subscriptions: subscriptions) },
            writeData: { try $0.write(to: $1) },
            onError: { ExportPipeline.presentError($0, logPrefix: errorLogPrefix) }
        )
    }

    @discardableResult
    static func saveImage(
        _ data: some ReportData,
        subscriptions: [String: [AgentSubscription]] = [:],
        chooseURL: () -> URL?,
        renderPNG: () -> Result<Data, ReportExportError>,
        writeData: (Data, URL) throws -> Void = { try $0.write(to: $1) },
        onError: (Error) -> Void
    ) -> URL? {
        ExportPipeline.saveImage(
            chooseURL: chooseURL,
            renderPNG: renderPNG,
            writeData: writeData,
            onError: onError
        )
    }

    @discardableResult
    static func saveCSV(_ months: [MonthReport], subscriptions: [String: [AgentSubscription]] = [:]) -> URL? {
        ExportPipeline.save(
            name: "ZMeter-monthly-\(months.first?.key ?? "export").csv",
            type: .commaSeparatedText,
            logPrefix: errorLogPrefix
        ) {
            csvData(for: months, subscriptions: subscriptions)
        }
    }

    @discardableResult
    static func saveYearCSV(_ years: [YearReport], subscriptions: [String: [AgentSubscription]] = [:]) -> URL? {
        ExportPipeline.save(
            name: "ZMeter-yearly-\(years.first?.key ?? "export").csv",
            type: .commaSeparatedText,
            logPrefix: errorLogPrefix
        ) {
            yearCSVData(for: years, subscriptions: subscriptions)
        }
    }

    private static func renderPNGData(
        for data: some ReportData,
        subscriptions: [String: [AgentSubscription]] = [:]
    ) -> Result<Data, ReportExportError> {
        let clientIDs = Array(Set(data.agents.map(\.id)).union(subscriptions.keys))
        AgentIcon.prewarmSync(clientIDs: clientIDs)
        return ExportPipeline.renderPNGResult(
            ReportCardView(data: data, generatedAt: Date(), subscriptions: subscriptions)
        )
    }

    #if DEBUG
    private static func imageData(for data: some ReportData,
                                  subscriptions: [String: [AgentSubscription]] = [:]) -> Data? {
        try? renderPNGData(for: data, subscriptions: subscriptions).get()
    }
    #endif

    // MARK: CSV

    /// One UTF-8-BOM CRLF file per cadence so Excel/Numbers open it cleanly.
    static func csvData(for months: [MonthReport],
                        subscriptions: [String: [AgentSubscription]] = [:],
                        generatedAt: Date = Date(),
                        calendar: Calendar = .current,
                        chinese: Bool = prefersChinese) -> Data {
        let lines = reportCSVLines(
            months,
            periodHeader: (en: "Month", zh: "月份"),
            summarySection: (en: "MONTHLY TOTALS", zh: "月度汇总"),
            subscriptions: subscriptions,
            generatedAt: generatedAt,
            calendar: calendar,
            chinese: chinese
        )
        return CSVEncoding.encode(lines: lines)
    }

    static func yearCSVData(for years: [YearReport],
                            subscriptions: [String: [AgentSubscription]] = [:],
                            generatedAt: Date = Date(),
                            calendar: Calendar = .current,
                            chinese: Bool = prefersChinese) -> Data {
        let lines = reportCSVLines(
            years,
            periodHeader: (en: "Year", zh: "年份"),
            summarySection: (en: "YEARLY TOTALS", zh: "年度汇总"),
            subscriptions: subscriptions,
            generatedAt: generatedAt,
            calendar: calendar,
            chinese: chinese
        )
        return CSVEncoding.encode(lines: lines)
    }

    nonisolated static func csvRow(_ fields: [String]) -> String {
        CSVEncoding.row(fields)
    }

    nonisolated static func csvRow(_ cells: [CSVCell]) -> String {
        CSVEncoding.row(cells)
    }

    nonisolated static func periodWindow(forReportKey key: String, calendar: Calendar = .current) -> PeriodSnapshot? {
        if key.contains("-") {
            let parts = key.split(separator: "-")
            guard parts.count == 2,
                  let year = Int(parts[0]),
                  let month = Int(parts[1]),
                  let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
                  let count = calendar.range(of: .day, in: .month, for: start)?.count,
                  let end = calendar.date(byAdding: .day, value: count - 1, to: start) else {
                return nil
            }
            return PeriodSnapshot(
                period: .month,
                granularity: .daily,
                startKey: key + "-01",
                endKey: String(format: "%@-%02d", key, count),
                calendarStartDate: start,
                calendarEndDate: end,
                spanDays: count,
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
                subscriptionUsage: [:],
                trackedSubscriptionTokens: 0
            )
        }
        guard let year = Int(key),
              let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let count = calendar.range(of: .day, in: .year, for: start)?.count,
              let end = calendar.date(byAdding: .day, value: count - 1, to: start) else {
            return nil
        }
        return PeriodSnapshot(
            period: .year,
            granularity: .daily,
            startKey: "\(key)-01-01",
            endKey: "\(key)-12-31",
            calendarStartDate: start,
            calendarEndDate: end,
            spanDays: count,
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
            subscriptionUsage: [:],
            trackedSubscriptionTokens: 0
        )
    }

    /// Three sections — period totals, period × agent, period × agent × model.
    private static func reportCSVLines<D: ReportData>(
        _ reports: [D],
        periodHeader: (en: String, zh: String),
        summarySection: (en: String, zh: String),
        subscriptions: [String: [AgentSubscription]],
        generatedAt: Date,
        calendar: Calendar,
        chinese: Bool
    ) -> [String] {
        let zh = chinese
        let periodCol = zh ? periodHeader.zh : periodHeader.en
        let subsByReport = reports.map {
            ReportSubscriptionScope.filteredSubscriptions(
                for: $0,
                from: subscriptions,
                at: generatedAt,
                calendar: calendar
            )
        }
        let hasSubs = subsByReport.contains { !$0.isEmpty }
        var lines: [String] = []

        lines.append(zh ? summarySection.zh : summarySection.en)
        lines.append(csvRow(zh
            ? [periodCol, "总Token", "输入", "输出", "缓存读", "缓存写", "推理", "调用次数", "活跃天数"]
            : [
                periodCol, "Total tokens", "Input", "Output",
                "Cache read", "Cache write", "Reasoning", "Messages", "Active days"
            ]))
        for report in reports {
            lines.append(csvRow([
                .text(report.key), .numeric("\(report.tokens)"), .numeric("\(report.input)"),
                .numeric("\(report.output)"), .numeric("\(report.cacheRead)"), .numeric("\(report.cacheWrite)"),
                .numeric("\(report.reasoning)"), .numeric("\(report.messages)"), .numeric("\(report.activeDays)")
            ]))
        }

        lines.append("")
        lines.append(zh ? "按Agent汇总" : "PER-AGENT TOTALS")
        var agentHeader = zh
            ? [periodCol, "Agent", "总Token", "输入", "输出", "缓存读", "缓存写", "推理", "调用次数", "活跃天数"]
            : [
                periodCol, "Agent", "Total tokens", "Input", "Output",
                "Cache read", "Cache write", "Reasoning", "Messages", "Active days"
            ]
        if hasSubs { agentHeader.append(zh ? "订阅" : "Subscription") }
        lines.append(csvRow(agentHeader))
        for (report, reportSubs) in zip(reports, subsByReport) {
            let rows = ReportSubscriptionScope.agentRows(
                for: report,
                filteredSubscriptions: reportSubs
            ).all
            for agent in rows {
                var row: [CSVCell] = [
                    .text(report.key), .text(AgentStyle.displayName(for: agent.id)),
                    .numeric("\(agent.tokens)"), .numeric("\(agent.input)"), .numeric("\(agent.output)"),
                    .numeric("\(agent.cacheRead)"), .numeric("\(agent.cacheWrite)"), .numeric("\(agent.reasoning)"),
                    agent.messages.map { .numeric(String($0)) } ?? .text(""), .numeric("\(agent.activeDays)")
                ]
                if hasSubs {
                    let activeSubs = reportSubs[agent.id] ?? []
                    row.append(.text(SubscriptionFmt.combinedSummary(activeSubs)))
                }
                lines.append(csvRow(row))
            }
        }

        lines.append("")
        lines.append(zh ? "Agent×模型明细" : "AGENT×MODEL DETAIL")
        lines.append(csvRow(zh
            ? [periodCol, "Agent", "模型", "输入", "输出", "缓存读", "缓存写", "推理", "总Token"]
            : [periodCol, "Agent", "Model", "Input", "Output", "Cache read", "Cache write", "Reasoning", "Total tokens"]))
        for report in reports {
            for agent in report.agents {
                for model in agent.models {
                    lines.append(csvRow([
                        .text(report.key), .text(AgentStyle.displayName(for: agent.id)), .text(model.model),
                        .numeric("\(model.input)"), .numeric("\(model.output)"), .numeric("\(model.cacheRead)"),
                        .numeric("\(model.cacheWrite)"), .numeric("\(model.reasoning)"), .numeric("\(model.tokens)")
                    ]))
                }
            }
        }
        return lines
    }
}
