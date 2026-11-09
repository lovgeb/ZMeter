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
    var cost = 0.0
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
    let cost: Double
    let messages: Int
    let activeDays: Int
}

extension ReportPrev {
    init(_ report: some ReportData) {
        self.init(key: report.key, tokens: report.tokens, cost: report.cost,
                  messages: report.messages, activeDays: report.activeDays)
    }
}

/// One calendar month across all agents, built from the same contributions
/// and sanitized costs the dashboard uses. Days carry per-agent segments so
/// the report chart can stack by agent with theme colors.
struct MonthReport: Identifiable {
    let key: String          // "2026-10"
    var tokens = 0
    var input = 0
    var output = 0
    var cacheRead = 0
    var cost = 0.0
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
    var cost = 0.0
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
    var cost: Double { get }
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
    var cost = 0.0
    var days: Set<String> = []
}

struct MonthlyAgentAcc {
    var tokens = 0
    var input = 0
    var output = 0
    var cacheRead = 0
    var cost = 0.0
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
                            total.tokens += macc.tokens
                            total.input += macc.input
                            total.output += macc.output
                            total.cacheRead += macc.cacheRead
                            total.cacheWrite += macc.cacheWrite
                            total.cost += macc.cost
                            total.days.formUnion(macc.days)
                            modelTotals[model] = total
                            return ModelSegment(
                                model: model,
                                tokens: macc.tokens,
                                cost: macc.cost,
                                input: macc.input,
                                output: macc.output,
                                cacheRead: macc.cacheRead,
                                cacheWrite: macc.cacheWrite,
                                reasoning: 0
                            )
                        }
                    return MonthlyAgentRow(
                        id: id,
                        tokens: acc.tokens,
                        input: acc.input,
                        output: acc.output,
                        cacheRead: acc.cacheRead,
                        cost: acc.cost,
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
                        cost: macc.cost,
                        input: macc.input,
                        output: macc.output,
                        cacheRead: macc.cacheRead,
                        cacheWrite: macc.cacheWrite,
                        reasoning: 0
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
                        ModelSegment(model: id, tokens: tokens, cost: 0,
                                     input: 0, output: 0, cacheRead: 0,
                                     cacheWrite: 0, reasoning: 0)
                    }
                return DayContribution(
                    date: date,
                    segments: segments,
                    totalTokens: segments.reduce(0) { $0 + $1.tokens },
                    totalCost: 0
                )
            }

            return MonthReport(
                key: key,
                tokens: agents.reduce(0) { $0 + $1.tokens },
                input: agents.reduce(0) { $0 + $1.input },
                output: agents.reduce(0) { $0 + $1.output },
                cacheRead: agents.reduce(0) { $0 + $1.cacheRead },
                cost: agents.reduce(0) { $0 + $1.cost },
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

/// Rolls finished months into years — tokens/cost/message sums land on the
/// monthly cards' totals by construction, and a day never spans two months,
/// so activeDays sums exactly.
enum YearlyBuilder {
    private struct YearAgentAcc {
        var tokens = 0
        var input = 0
        var output = 0
        var cacheRead = 0
        var cost = 0.0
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
                report.tokens += month.tokens
                report.input += month.input
                report.output += month.output
                report.cacheRead += month.cacheRead
                report.cost += month.cost
                report.messages += month.messages
                report.activeDays += month.activeDays
                for seg in month.models {
                    var total = modelTotals[seg.model] ?? MonthlyModelAcc()
                    total.tokens += seg.tokens
                    total.input += seg.input
                    total.output += seg.output
                    total.cacheRead += seg.cacheRead
                    total.cacheWrite += seg.cacheWrite
                    total.cost += seg.cost
                    modelTotals[seg.model] = total
                }
                for agent in month.agents {
                    agentDays[agent.id, default: 0] += agent.activeDays
                    var acc = agents[agent.id] ?? YearAgentAcc()
                    acc.tokens += agent.tokens
                    acc.input += agent.input
                    acc.output += agent.output
                    acc.cacheRead += agent.cacheRead
                    acc.cost += agent.cost
                    // partial-message sources stay honest: a year only
                    // reports counts if at least one month really knows
                    if let msgs = agent.messages {
                        acc.messages += msgs
                        acc.hasMessages = true
                    }
                    for seg in agent.models {
                        var macc = acc.models[seg.model] ?? MonthlyModelAcc()
                        macc.tokens += seg.tokens
                        macc.input += seg.input
                        macc.output += seg.output
                        macc.cacheRead += seg.cacheRead
                        macc.cacheWrite += seg.cacheWrite
                        macc.cost += seg.cost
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
                        ModelSegment(model: agent.id, tokens: agent.tokens, cost: agent.cost,
                                     input: 0, output: 0, cacheRead: 0,
                                     cacheWrite: 0, reasoning: 0)
                    }
                report.chart.append(DayContribution(
                    date: month.key,
                    segments: segments,
                    totalTokens: month.tokens,
                    totalCost: month.cost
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
                        cost: acc.cost,
                        messages: acc.hasMessages ? acc.messages : nil,
                        activeDays: agentDays[id] ?? 0,
                        models: acc.models
                            .sorted {
                                if $0.value.tokens != $1.value.tokens { return $0.value.tokens > $1.value.tokens }
                                return $0.key < $1.key
                            }
                            .map { model, macc in
                                ModelSegment(model: model, tokens: macc.tokens, cost: macc.cost,
                                             input: macc.input, output: macc.output,
                                             cacheRead: macc.cacheRead, cacheWrite: macc.cacheWrite,
                                             reasoning: 0)
                            }
                    )
                }
            report.models = modelTotals
                .sorted {
                    if $0.value.tokens != $1.value.tokens { return $0.value.tokens > $1.value.tokens }
                    return $0.key < $1.key
                }
                .map { model, macc in
                    ModelSegment(model: model, tokens: macc.tokens, cost: macc.cost,
                                 input: macc.input, output: macc.output,
                                 cacheRead: macc.cacheRead, cacheWrite: macc.cacheWrite,
                                 reasoning: 0)
                }
            // stack every month in the year's agent rank, matching the
            // monthly cards' fixed order
            let rank = Dictionary(uniqueKeysWithValues: report.agents.enumerated().map { ($1.id, $0) })
            report.chart = report.chart.map { month in
                DayContribution(
                    date: month.date,
                    segments: month.segments.sorted { (rank[$0.model] ?? .max) < (rank[$1.model] ?? .max) },
                    totalTokens: month.totalTokens,
                    totalCost: month.totalCost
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

/// Days in the period a report key names ("2026-10" → 31, "2025" → 365).
private func periodLength(_ key: String) -> Int? {
    let parts = key.split(separator: "-").compactMap { Int($0) }
    let calendar = Calendar.current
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

/// Non-generic home for the card's shared formatter — generic types can't
/// hold static stored properties.
private enum ReportStamps {
    static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = prefersChinese ? "yyyy年M月d日 HH:mm" : "MMM d, HH:mm"
        return formatter
    }()
}

/// The shareable report card (monthly and yearly). Rendered through
/// ImageRenderer in a fixed light scheme so the exported PNG looks identical
/// regardless of the system theme.
struct ReportCardView<D: ReportData>: View {
    let data: D
    let generatedAt: Date

    private let ink = Color(white: 0.13)
    private let sub = Color(white: 0.46)
    private let hairline = Color(white: 0.87)
    // literal stand-in for the dashboard's Color.secondary.opacity(0.07) —
    // semantic colors could resolve dark if the system theme changes
    private let panel = Color(white: 0.96)
    // brand accent for the report eyebrow; same blue as ModelColor rank #1
    private let accent = ModelColor.palette[0]
    private let enShortMonths = ["Jan", "Feb", "Mar", "Apr", "May", "Jun",
                                 "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// Rank-assigned palette colors — the report tints agents by usage rank
    /// instead of agent brand colors, whose gray/black/white entries read
    /// dull across a large canvas. The rank is the year's (colorOrder), so
    /// an agent keeps its color between month and year cards.
    private var agentColors: [String: Color] {
        ModelColor.assign(data.colorOrder + data.agents.map(\.id))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            statRow
            chart
            agentTable
            modelTable
            footer
        }
        .padding(26)
        .frame(width: 640, alignment: .topLeading)
        .background(Color.white)
        .foregroundStyle(ink)
        .environment(\.colorScheme, .light)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text("ZMeter · " + data.eyebrow)
                    .font(.system(size: 10, weight: .bold))
                    .tracking(1.2)
                    .foregroundColor(accent)
                Text(data.title)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
            }
            Spacer()
            Text(L("generated at") + " " + ReportStamps.formatter.string(from: generatedAt))
                .font(.system(size: 9))
                .foregroundColor(sub)
        }
    }

    private var statRow: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 24) {
                stat(Fmt.tokens(data.tokens), L("total tokens"),
                     delta: deltaLine(data.tokens, data.prev?.tokens),
                     subText: tokenSub, kindBarShown: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                stat(Fmt.cost(data.cost), L("total cost (ref)"),
                     delta: deltaLine(data.cost, data.prev?.cost))
                stat("\(data.messages)", L("msgs (partial)"),
                     delta: deltaLine(data.messages, data.prev?.messages))
                stat(activeDaysText, L("active days"), delta: activeDaysDelta)
            }
            if let derived = derivedLine {
                VStack(alignment: .leading, spacing: 5) {
                    Rectangle().fill(hairline).frame(height: 0.5)
                    Text(derived)
                        .font(.system(size: 8.5))
                        .foregroundColor(sub.opacity(0.9))
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private var tokenSub: String {
        var text = "\(L("in")) \(Fmt.tokens(data.input)) · \(L("out")) \(Fmt.tokens(data.output)) · \(L("cache")) \(Fmt.tokens(data.cacheRead))"
        if data.cacheRead > 0 {
            // the cache share reframes the headline — 96% cache means the
            // raw total is mostly replayed context, not fresh input
            let pct = Int((Double(data.cacheRead) / Double(max(data.tokens, 1)) * 100).rounded())
            text += " · \(pct)%"
        }
        return text
    }

    /// input/output/cache strip under the headline total — reuses the
    /// dashboard's token-kind colors so the semantics carry over
    private var kindBar: some View {
        let total = Double(max(data.input + data.output + data.cacheRead, 1))
        let parts: [(Int, Color)] = [
            (data.input, ModelColor.input),
            (data.output, ModelColor.output),
            (data.cacheRead, ModelColor.cacheRead),
        ]
        return GeometryReader { geo in
            HStack(spacing: 1) {
                ForEach(parts.indices, id: \.self) { index in
                    Capsule()
                        .fill(parts[index].1)
                        .frame(width: max(2, geo.size.width * Double(parts[index].0) / total))
                }
            }
        }
        .frame(width: 160, height: 3)
    }

    private func stat(_ value: String, _ label: String,
                      delta: String? = nil, subText: String? = nil,
                      kindBarShown: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .lineLimit(1)
            Text(label)
                .font(.system(size: 9))
                .foregroundColor(sub)
            if let delta {
                Text(delta)
                    .font(.system(size: 8.5).monospacedDigit())
                    .foregroundColor(sub.opacity(0.9))
            }
            if let subText {
                Text(subText)
                    .font(.system(size: 8.5))
                    .foregroundColor(sub.opacity(0.85))
                    .lineLimit(1)
            }
            if kindBarShown {
                kindBar
                    .padding(.top, 2)
            }
        }
    }

    // MARK: period-over-period

    private func deltaLine(_ current: Int, _ previous: Int?) -> String? {
        deltaLine(Double(current), previous.map { Double($0) })
    }

    /// "vs 10月 +23%" for a finished period. A running one compares daily
    /// pace instead ("日均 vs 10月 +23%") — nine days against a full month
    /// would always read as a collapse. nil without a positive baseline.
    private func deltaLine(_ current: Double, _ previous: Double?) -> String? {
        guard let previous, previous > 0, let prev = data.prev else { return nil }
        var now = current
        var base = previous
        var paced = false
        if let span = periodSpan, span.elapsed < span.total,
           let prevDays = periodLength(prev.key) {
            now = current / Double(span.elapsed)
            base = previous / Double(prevDays)
            paced = true
        }
        let pct = (now - base) / base * 100
        let magnitude = abs(pct) < 1 ? "<1" : "\(Int(abs(pct).rounded()))"
        let change = "\(pct >= 0 ? "+" : "−")\(magnitude)%"
        let label = paced ? (prefersChinese ? "日均 " : "daily ") + prevLabel : prevLabel
        return "\(label) \(change)"
    }

    /// the baseline's own active-day ratio ("vs 10月 31/31") — a percentage
    /// change in active days against a partial month says nothing useful
    private var activeDaysDelta: String? {
        guard let prev = data.prev, let days = periodLength(prev.key) else { return nil }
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

    private struct PeriodSpan {
        let elapsed: Int
        let total: Int
    }

    /// how far the period has lived: finished months/years are fully
    /// elapsed, the running one stops at today
    private var periodSpan: PeriodSpan? {
        guard let total = periodLength(data.key) else { return nil }
        let calendar = Calendar.current
        let parts = data.key.split(separator: "-").compactMap { Int($0) }
        let now = calendar.dateComponents([.year, .month], from: generatedAt)
        let running = parts.count == 2
            ? parts[0] == now.year && parts[1] == now.month
            : parts.first == now.year
        guard running else { return PeriodSpan(elapsed: total, total: total) }
        let elapsed = parts.count == 2
            ? calendar.component(.day, from: generatedAt)
            : (calendar.ordinality(of: .day, in: .year, for: generatedAt) ?? total)
        return PeriodSpan(elapsed: min(max(elapsed, 1), total), total: total)
    }

    private var activeDaysText: String {
        guard let span = periodSpan else { return "\(data.activeDays)" }
        return "\(data.activeDays)/\(span.elapsed)"
    }

    /// one quiet line of derived context — per-day (or per-month) pace and
    /// blended price; while the period is still running, add where the
    /// pace lands by its end
    private var derivedLine: String? {
        guard data.tokens > 0, let span = periodSpan else { return nil }
        let isMonth = data.key.contains("-")
        let divisor = isMonth ? Double(span.elapsed) : Double(max(span.elapsed / 30, 1))
        let paceTokens = Int((Double(data.tokens) / divisor).rounded())
        let paceCost = data.cost / divisor
        let unit = String(format: "$%.2f/M", data.cost * 1_000_000 / Double(data.tokens))
        var text: String
        if isMonth {
            text = prefersChinese
                ? "日均 \(Fmt.tokens(paceTokens)) · \(Fmt.cost(paceCost))/天 · 混合单价 \(unit)"
                : "\(Fmt.tokens(paceTokens))/day · \(Fmt.cost(paceCost))/day · blended \(unit)"
        } else {
            text = prefersChinese
                ? "月均 \(Fmt.tokens(paceTokens)) · \(Fmt.cost(paceCost))/月 · 混合单价 \(unit)"
                : "\(Fmt.tokens(paceTokens))/mo · \(Fmt.cost(paceCost))/mo · blended \(unit)"
        }
        if span.elapsed < span.total {
            let projection = data.cost / divisor * (isMonth ? Double(span.total) : 12)
            text += prefersChinese
                ? (isMonth ? " · 按当前节奏月底约 \(Fmt.cost(projection))"
                           : " · 按当前节奏全年约 \(Fmt.cost(projection))")
                : (isMonth ? " · ≈\(Fmt.cost(projection)) by month end"
                           : " · ≈\(Fmt.cost(projection)) for the year")
        }
        return text
    }

    private var chart: some View {
        let days = paddedChart
        // StackedBars floors every slice at 1.5pt with 1pt gaps, so the
        // tallest bar overshoots its frame by up to 2.5pt per slice —
        // reserve that headroom so it never runs into the header row
        let peakSlices = days.max { $0.totalTokens < $1.totalTokens }?.segments.count ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                sectionLabel(data.chartTitle)
                Spacer()
                if let peak = peakLabel {
                    Text(peak)
                        .font(.system(size: 8.5).monospacedDigit())
                        .foregroundColor(sub.opacity(0.85))
                }
            }
            StackedBars(days: days, displayName: { AgentStyle.displayName(for: $0) },
                        usesThemeColors: false, modelColors: agentColors)
                .frame(height: 92)
                .padding(.top, CGFloat(peakSlices) * 2.5)
            chartAxis
            agentLegend
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panel, in: RoundedRectangle(cornerRadius: 12))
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
        if parts.count == 2, let total = periodLength(data.key) {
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
                                                          totalTokens: 0, totalCost: 0) }
    }

    /// largest day number seen in the data, so a stray key never falls off
    /// the padded axis
    private func maxExistingDay(_ keys: Set<String>) -> Int {
        keys.compactMap { Int($0.split(separator: "-").last ?? Substring()) }.max() ?? 0
    }

    /// one caption per bar slot — 31 slim digits or 12 month names all fit
    private var chartAxis: some View {
        HStack(spacing: 2) {
            ForEach(paddedChart) { day in
                Text(axisLabel(for: day.date))
                    .font(.system(size: 7.5).monospacedDigit())
                    .foregroundColor(sub.opacity(0.7))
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

    private var agentLegend: some View {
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
                        .fill(agentColors[agent.id] ?? AgentStyle.color(for: agent.id))
                        .frame(width: 7, height: 7)
                    Text(AgentStyle.displayName(for: agent.id))
                        .font(.system(size: 10))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Text("\(Fmt.tokens(agent.tokens)) · \(shareText(agent.tokens, of: total))")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundColor(sub)
                }
            }
        }
    }

    private var agentTable: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionLabel(L("Agent detail"))
            HStack {
                tableHead(L("Agent"), 180, alignment: .leading)
                Spacer()
                tableHead("Token", 92)
                tableHead(L("msgs"), 64)
                tableHead(L("active days"), 64)
                tableHead(L("total cost"), 72)
            }
            ForEach(data.agents) { agent in
                HStack(alignment: .center) {
                    HStack(spacing: 7) {
                        // hairline ring: pale marks (DevEco, Antigravity) need
                        // a boundary on the light panel; dark discs read crisper
                        AgentIconView(clientID: agent.id, size: 18)
                            .overlay(Circle().strokeBorder(Color(white: 0.85), lineWidth: 0.5))
                        Text(AgentStyle.displayName(for: agent.id))
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .frame(width: 180, alignment: .leading)
                    Spacer()
                    cell(Fmt.tokens(agent.tokens), 92)
                    cell(agent.messages.map(String.init) ?? "—", 64, weight: .regular)
                    cell("\(agent.activeDays)", 64, weight: .regular)
                    cell(Fmt.cost(agent.cost), 72, color: sub)
                }
                .padding(.vertical, 5)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(hairline).frame(height: 0.5)
                }
            }
            if let unattributed = unattributedMessages {
                Text(prefersChinese
                     ? "另有 \(unattributed) 条消息来自不区分 Agent 的来源"
                     : "+\(unattributed) msgs from sources that don't split by agent")
                    .font(.system(size: 9))
                    .foregroundColor(sub)
            }
            if let pairs = topCostPairs {
                costPairsStrip(pairs)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panel, in: RoundedRectangle(cornerRadius: 12))
    }

    /// messages the headline counts but no agent row can claim — tokscale
    /// only reports per-day totals across clients — so the column reconciles
    private var unattributedMessages: Int? {
        let attributed = data.agents.reduce(0) { $0 + ($1.messages ?? 0) }
        let rest = data.messages - attributed
        return rest > 0 ? rest : nil
    }

    /// the priciest agent×model combos — the agent table says who spends,
    /// these lines say on what; hidden entirely when nothing was billable
    private var topCostPairs: [(agent: String, model: String, tokens: Int, cost: Double)]? {
        var pairs: [(agent: String, model: String, tokens: Int, cost: Double)] = []
        for agent in data.agents {
            for model in agent.models {
                pairs.append((agent: agent.id, model: model.model,
                              tokens: model.tokens, cost: model.cost))
            }
        }
        pairs.sort { $0.cost > $1.cost }
        let top = Array(pairs.prefix(3))
        guard top.contains(where: { $0.cost >= 0.005 }) else { return nil }
        return top
    }

    private func costPairsStrip(_ pairs: [(agent: String, model: String, tokens: Int, cost: Double)]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L("Top cost pairs"))
                .font(.system(size: 8.5, weight: .semibold))
                .tracking(0.4)
                .foregroundColor(sub)
            ForEach(pairs.indices, id: \.self) { index in
                let pair = pairs[index]
                HStack(spacing: 8) {
                    AgentIconView(clientID: pair.agent, size: 11)
                        .overlay(Circle().strokeBorder(Color(white: 0.85), lineWidth: 0.5))
                    Text("\(AgentStyle.displayName(for: pair.agent)) · \(pair.model)")
                        .font(.system(size: 9.5))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text("\(Fmt.tokens(pair.tokens)) · \(Fmt.cost(pair.cost))")
                        .font(.system(size: 9.5).monospacedDigit())
                        .foregroundColor(sub)
                }
            }
        }
        .padding(.top, 7)
    }

    private var modelTable: some View {
        // money order: ranked by cost so the table opens on "where the bill
        // went"; the token column and bar keep the underlying scale visible
        let ranked = data.models.sorted {
            // bucket sub-cent costs to zero exactly like Fmt.cost displays
            // them, so a $0.0001 stray never outranks a 656M plan-covered row
            let lhs = $0.cost < 0.005 ? 0 : $0.cost
            let rhs = $1.cost < 0.005 ? 0 : $1.cost
            if lhs != rhs { return lhs > rhs }
            if $0.tokens != $1.tokens { return $0.tokens > $1.tokens }
            return $0.model < $1.model
        }
        let visible = Array(ranked.prefix(12))
        let rest = ranked.dropFirst(12)
        let total = Double(max(data.tokens, 1))
        let owners = mainAgentByModel
        return VStack(alignment: .leading, spacing: 6) {
            sectionLabel(L("Model detail"))
            HStack {
                tableHead(L("Model"), 168, alignment: .leading)
                Spacer()
                tableHead(L("token share"), 118)
                tableHead(L("top agent"), 78)
                tableHead("Token", 84)
                tableHead(L("total cost"), 72)
            }
            ForEach(visible) { segment in
                HStack(alignment: .center) {
                    Text(segment.model)
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(width: 168, alignment: .leading)
                    Spacer()
                    shareBar(segment, total: total)
                        .frame(width: 118, height: 6)
                    Text(owners[segment.model] ?? "")
                        .font(.system(size: 8.5))
                        .foregroundColor(sub.opacity(0.9))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(width: 78, alignment: .trailing)
                    cell(Fmt.tokens(segment.tokens), 84)
                    cell(Fmt.cost(segment.cost), 72, color: sub)
                }
                .padding(.vertical, 4)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(hairline).frame(height: 0.5)
                }
            }
            if !rest.isEmpty {
                Text(prefersChinese
                     ? "其余 \(rest.count) 个模型合计 \(Fmt.tokens(rest.reduce(0) { $0 + $1.tokens })) · \(Fmt.cost(rest.reduce(0) { $0 + $1.cost }))"
                     : "\(rest.count) more models · \(Fmt.tokens(rest.reduce(0) { $0 + $1.tokens })) · \(Fmt.cost(rest.reduce(0) { $0 + $1.cost }))")
                    .font(.system(size: 9))
                    .foregroundColor(sub)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panel, in: RoundedRectangle(cornerRadius: 12))
    }

    /// single neutral tint — model rows must not borrow the agent palette,
    /// or blue would mean Oh My Pi in the chart and gemini-3.8-flash here
    private func shareBar(_ segment: ModelSegment, total: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(white: 0.89))
                Capsule()
                    .fill(Color(white: 0.55))
                    .frame(width: max(3, geo.size.width * CGFloat(Double(segment.tokens) / total)))
            }
        }
    }

    /// heaviest user of each model — the agent×model cross the CSV already
    /// carries, surfaced inline
    private var mainAgentByModel: [String: String] {
        var best: [String: (agent: String, tokens: Int)] = [:]
        for agent in data.agents {
            for segment in agent.models {
                if segment.tokens > (best[segment.model]?.tokens ?? 0) {
                    best[segment.model] = (agent: agent.id, tokens: segment.tokens)
                }
            }
        }
        return best.mapValues { AgentStyle.displayName(for: $0.agent) }
    }

    private func tableHead(_ label: String, _ width: CGFloat, alignment: HorizontalAlignment = .trailing) -> some View {
        Text(label)
            .font(.system(size: 8.5, weight: .semibold))
            .tracking(0.4)
            .foregroundColor(sub)
            .frame(width: width, alignment: alignment == .leading ? .leading : .trailing)
    }

    private func cell(_ text: String, _ width: CGFloat, color: Color? = nil,
                      weight: Font.Weight = .semibold) -> some View {
        Text(text)
            .font(.system(size: 11, weight: weight).monospacedDigit())
            .foregroundColor(color ?? ink)
            .frame(width: width, alignment: .trailing)
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .bold))
            .tracking(1)
            .foregroundColor(sub)
    }

    private var footer: some View {
            Text(prefersChinese
                 ? "费用按 OpenRouter 参考价从 token 数重算（订阅套餐内的用量按 $0 计），总额为参考成本；模型表按费用排序。数据来自本机 tokscale 与 ZMeter 读取器；调用次数仅统计支持的来源。"
                 : "Costs recomputed from token counts at OpenRouter reference rates (plan-covered usage counts as $0), so the headline is reference cost; model table sorted by cost. Data from local tokscale and ZMeter readers; message counts only where the source provides them.")
            .font(.system(size: 8.5))
            .foregroundColor(sub.opacity(0.85))
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Exporter

@MainActor
enum ReportExporter {
    private static var debugExported = false

    /// ZMETER_EXPORT_TEST=1: on the first built snapshot, write the newest
    /// month's and year's PNG plus both CSVs to /tmp/zmeter-export-test with
    /// no save panels — verification hook, same family as ZMETER_COST.
    static func debugExportIfRequested(snapshot: UsageSnapshot?) {
        guard ProcessInfo.processInfo.environment["ZMETER_EXPORT_TEST"] == "1",
              !debugExported,
              let snapshot, !snapshot.months.isEmpty else { return }
        debugExported = true
        let dir = URL(fileURLWithPath: "/tmp/zmeter-export-test")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let month = snapshot.months.first, let png = imageData(for: month) {
            try? png.write(to: dir.appendingPathComponent("ZMeter-\(month.key).png"))
        }
        if let year = snapshot.years.first, let png = imageData(for: year) {
            try? png.write(to: dir.appendingPathComponent("ZMeter-\(year.key).png"))
        }
        try? csvData(for: snapshot.months).write(to: dir.appendingPathComponent("ZMeter-monthly.csv"))
        try? yearCSVData(for: snapshot.years).write(to: dir.appendingPathComponent("ZMeter-yearly.csv"))
        print("[ZMeter] debug export written to \(dir.path)")
    }

    static func saveImage(_ data: some ReportData) {
        guard let png = imageData(for: data) else { return }
        guard let url = savePanel(name: "ZMeter-\(data.key).png", type: .png) else { return }
        do {
            try png.write(to: url)
        } catch {
            NSSound.beep()
            print("[ZMeter] export failed: \(error)")
        }
    }

    static func saveCSV(_ months: [MonthReport]) {
        guard let url = savePanel(name: "ZMeter-monthly-\(months.first?.key ?? "export").csv",
                                  type: .commaSeparatedText) else { return }
        do {
            try csvData(for: months).write(to: url)
        } catch {
            NSSound.beep()
            print("[ZMeter] export failed: \(error)")
        }
    }

    static func saveYearCSV(_ years: [YearReport]) {
        guard let url = savePanel(name: "ZMeter-yearly-\(years.first?.key ?? "export").csv",
                                  type: .commaSeparatedText) else { return }
        do {
            try yearCSVData(for: years).write(to: url)
        } catch {
            NSSound.beep()
            print("[ZMeter] export failed: \(error)")
        }
    }

    private static func imageData(for data: some ReportData) -> Data? {
        let renderer = ImageRenderer(content: ReportCardView(data: data, generatedAt: Date()))
        renderer.scale = 2
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    private static func savePanel(name: String, type: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        // accessory apps are never active; without this the panel lands behind
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.url : nil
    }

    // MARK: CSV

    /// One UTF-8-BOM CRLF file per cadence so Excel/Numbers open it cleanly.
    static func csvData(for months: [MonthReport]) -> Data {
        Data(("\u{FEFF}" + csvLines(months).joined(separator: "\r\n")).utf8)
    }

    static func yearCSVData(for years: [YearReport]) -> Data {
        Data(("\u{FEFF}" + yearCsvLines(years).joined(separator: "\r\n")).utf8)
    }

    private static func csvRow(_ fields: [String]) -> String {
        fields.map { field -> String in
            guard field.contains(",") || field.contains("\"") || field.contains("\n") else {
                return field
            }
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        .joined(separator: ",")
    }

    /// Three sections — month totals, month × agent, month × agent × model.
    private static func csvLines(_ months: [MonthReport]) -> [String] {
        let zh = prefersChinese
        var lines: [String] = []

        lines.append(zh ? "月度汇总" : "MONTHLY TOTALS")
        lines.append(csvRow(zh
            ? ["月份", "总Token", "输入", "输出", "缓存读", "调用次数", "活跃天数", "费用(USD)"]
            : ["Month", "Total tokens", "Input", "Output", "Cache read", "Messages", "Active days", "Cost (USD)"]))
        for month in months {
            lines.append(csvRow([
                month.key, "\(month.tokens)", "\(month.input)", "\(month.output)",
                "\(month.cacheRead)", "\(month.messages)", "\(month.activeDays)",
                String(format: "%.4f", month.cost),
            ]))
        }

        lines.append("")
        lines.append(zh ? "按Agent汇总" : "PER-AGENT TOTALS")
        lines.append(csvRow(zh
            ? ["月份", "Agent", "总Token", "输入", "输出", "缓存读", "调用次数", "活跃天数", "费用(USD)"]
            : ["Month", "Agent", "Total tokens", "Input", "Output", "Cache read", "Messages", "Active days", "Cost (USD)"]))
        for month in months {
            for agent in month.agents {
                lines.append(csvRow([
                    month.key, AgentStyle.displayName(for: agent.id),
                    "\(agent.tokens)", "\(agent.input)", "\(agent.output)", "\(agent.cacheRead)",
                    agent.messages.map(String.init) ?? "", "\(agent.activeDays)",
                    String(format: "%.4f", agent.cost),
                ]))
            }
        }

        lines.append("")
        lines.append(zh ? "Agent×模型明细" : "AGENT×MODEL DETAIL")
        lines.append(csvRow(zh
            ? ["月份", "Agent", "模型", "输入", "输出", "缓存读", "缓存写", "总Token", "费用(USD)"]
            : ["Month", "Agent", "Model", "Input", "Output", "Cache read", "Cache write", "Total tokens", "Cost (USD)"]))
        for month in months {
            for agent in month.agents {
                for model in agent.models {
                    lines.append(csvRow([
                        month.key, AgentStyle.displayName(for: agent.id), model.model,
                        "\(model.input)", "\(model.output)", "\(model.cacheRead)",
                        "\(model.cacheWrite)", "\(model.tokens)",
                        String(format: "%.4f", model.cost),
                    ]))
                }
            }
        }
        return lines
    }

    /// Same shape as the monthly file, one row per year instead of per month.
    private static func yearCsvLines(_ years: [YearReport]) -> [String] {
        let zh = prefersChinese
        var lines: [String] = []

        lines.append(zh ? "年度汇总" : "YEARLY TOTALS")
        lines.append(csvRow(zh
            ? ["年份", "总Token", "输入", "输出", "缓存读", "调用次数", "活跃天数", "费用(USD)"]
            : ["Year", "Total tokens", "Input", "Output", "Cache read", "Messages", "Active days", "Cost (USD)"]))
        for year in years {
            lines.append(csvRow([
                year.key, "\(year.tokens)", "\(year.input)", "\(year.output)",
                "\(year.cacheRead)", "\(year.messages)", "\(year.activeDays)",
                String(format: "%.4f", year.cost),
            ]))
        }

        lines.append("")
        lines.append(zh ? "按Agent汇总" : "PER-AGENT TOTALS")
        lines.append(csvRow(zh
            ? ["年份", "Agent", "总Token", "输入", "输出", "缓存读", "调用次数", "活跃天数", "费用(USD)"]
            : ["Year", "Agent", "Total tokens", "Input", "Output", "Cache read", "Messages", "Active days", "Cost (USD)"]))
        for year in years {
            for agent in year.agents {
                lines.append(csvRow([
                    year.key, AgentStyle.displayName(for: agent.id),
                    "\(agent.tokens)", "\(agent.input)", "\(agent.output)", "\(agent.cacheRead)",
                    agent.messages.map(String.init) ?? "", "\(agent.activeDays)",
                    String(format: "%.4f", agent.cost),
                ]))
            }
        }

        lines.append("")
        lines.append(zh ? "Agent×模型明细" : "AGENT×MODEL DETAIL")
        lines.append(csvRow(zh
            ? ["年份", "Agent", "模型", "输入", "输出", "缓存读", "缓存写", "总Token", "费用(USD)"]
            : ["Year", "Agent", "Model", "Input", "Output", "Cache read", "Cache write", "Total tokens", "Cost (USD)"]))
        for year in years {
            for agent in year.agents {
                for model in agent.models {
                    lines.append(csvRow([
                        year.key, AgentStyle.displayName(for: agent.id), model.model,
                        "\(model.input)", "\(model.output)", "\(model.cacheRead)",
                        "\(model.cacheWrite)", "\(model.tokens)",
                        String(format: "%.4f", model.cost),
                    ]))
                }
            }
        }
        return lines
    }
}
