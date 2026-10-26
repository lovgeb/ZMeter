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
}

extension MonthReport: ReportData {
    var eyebrow: String { L("Monthly usage report") }
    var chart: [DayContribution] { days }
    var chartTitle: String { L("Daily tokens by agent") }
}

extension YearReport: ReportData {
    var eyebrow: String { L("Yearly usage report") }
    var chartTitle: String { L("Monthly tokens by agent") }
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
        monthAgents.keys.sorted(by: >).map { key in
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

            var dayTokens: [String: [String: Int]] = [:]
            for (id, acc) in byAgent {
                for (day, tokens) in acc.dayTokens where tokens > 0 {
                    dayTokens[day, default: [:]][id] = tokens
                }
            }
            let days = dayTokens.keys.sorted().map { date -> DayContribution in
                let byClient = dayTokens[date] ?? [:]
                let segments = byClient
                    .sorted { $0.value > $1.value }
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
        return groups.keys.sorted(by: >).map { year -> YearReport in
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
            return report
        }
    }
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

    /// Rank-assigned palette colors — the report tints everything by usage
    /// rank (agents and models alike) instead of agent brand colors, whose
    /// gray/black/white entries read dull across a large canvas.
    private var agentColors: [String: Color] { ModelColor.assign(data.agents.map(\.id)) }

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
        HStack(alignment: .top, spacing: 24) {
            stat(Fmt.tokens(data.tokens), L("total tokens"),
                 sub: "\(L("in")) \(Fmt.tokens(data.input)) · \(L("out")) \(Fmt.tokens(data.output)) · \(L("cache")) \(Fmt.tokens(data.cacheRead))")
                .frame(maxWidth: .infinity, alignment: .leading)
            stat(Fmt.cost(data.cost), L("total cost"))
            stat("\(data.messages)", L("msgs"))
            stat("\(data.activeDays)", L("active days"))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private func stat(_ value: String, _ label: String, sub subText: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .lineLimit(1)
            Text(label)
                .font(.system(size: 9))
                .foregroundColor(sub)
            if let subText {
                Text(subText)
                    .font(.system(size: 8.5))
                    .foregroundColor(sub.opacity(0.85))
                    .lineLimit(1)
            }
        }
    }

    private var chart: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel(data.chartTitle)
            StackedBars(days: data.chart, displayName: { AgentStyle.displayName(for: $0) },
                        usesThemeColors: false, modelColors: agentColors)
                .frame(height: 92)
            agentLegend
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private var agentLegend: some View {
        let total = Double(max(data.tokens, 1))
        return LazyVGrid(
            // two columns like the dashboard legends — full agent names
            // always fit, no truncation
            columns: [
                GridItem(.flexible(), alignment: .leading),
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
                    Text("\(Fmt.tokens(agent.tokens)) · \(Int(Double(agent.tokens) / total * 100))%")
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
                Text(L("Agent")).frame(width: 180, alignment: .leading)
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
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private var modelTable: some View {
        let visible = Array(data.models.prefix(12))
        let rest = data.models.dropFirst(12)
        let total = Double(max(data.tokens, 1))
        let colors = ModelColor.assign(data.models.map(\.model))
        return VStack(alignment: .leading, spacing: 6) {
            sectionLabel(L("Model detail"))
            HStack {
                tableHead(L("Model"), 190, alignment: .leading)
                Spacer()
                tableHead("", 150)
                tableHead("Token", 84)
                tableHead(L("total cost"), 72)
            }
            ForEach(visible) { segment in
                HStack(alignment: .center) {
                    Text(segment.model)
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(width: 190, alignment: .leading)
                    shareBar(segment, total: total, color: colors[segment.model] ?? ModelColor.color(for: segment.model))
                        .frame(width: 150, height: 6)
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

    private func shareBar(_ segment: ModelSegment, total: Double, color: Color) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(white: 0.89))
                Capsule()
                    .fill(color)
                    .frame(width: max(3, geo.size.width * CGFloat(Double(segment.tokens) / total)))
            }
        }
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
             ? "费用按 OpenRouter 参考价从 token 数重算；订阅套餐内的用量（如 AutoClaw）按 $0 计。数据来自本机 tokscale 与 ZMeter 读取器；调用次数仅统计支持的来源。"
             : "Costs recomputed from token counts at OpenRouter reference rates; plan-covered usage (e.g. AutoClaw) counts as $0. Data from local tokscale and ZMeter readers; message counts only where the source provides them.")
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
