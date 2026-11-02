import SwiftUI

/// Upward-pointing triangle chip for the cache subtotal; SwiftUI ships no
/// triangle shape and the token-kind row needs a third distinct silhouette.
private struct TokenTriangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

struct DashboardView: View {
    @EnvironmentObject var store: Store
    @State private var refreshAngle: Double = 0
    @State private var showAllModels = false
    // model-rank card: sort by reference cost instead of tokens
    // Debug hook: ZMETER_COST=1 opens with cost sorting active.
    @State private var rankByCost = ProcessInfo.processInfo.environment["ZMETER_COST"] == "1"
    // 30-day-card legends: "+N" expands to the full list (20 max)
    // Debug hook: ZMETER_LEGEND=1 opens with both legends expanded.
    @State private var showAllModelsLegend = ProcessInfo.processInfo.environment["ZMETER_LEGEND"] == "1"
    @State private var showAllAgentsLegend = ProcessInfo.processInfo.environment["ZMETER_LEGEND"] == "1"
    // Debug hook: ZMETER_AGENT=1 opens in the by-agent stacked view.
    @State private var stackByAgent = ProcessInfo.processInfo.environment["ZMETER_AGENT"] == "1"
    @State private var scrollContentHeight: CGFloat = 0

    /// Measured scroll-content height is capped so the popover scrolls
    /// instead of growing past the screen; header and controls stay pinned.
    /// Debug hook: ZMETER_UNCLIPPED=1 drops the cap so bottom sections land
    /// in one window screenshot (ZMETER_* family, no clicking needed).
    private let maxScrollHeight: CGFloat =
        ProcessInfo.processInfo.environment["ZMETER_UNCLIPPED"] == "1" ? 10_000 : 586
    private let pinnedChromeHeight: CGFloat = 62

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = prefersChinese ? Locale(identifier: "zh_CN") : .current
        formatter.dateFormat = prefersChinese ? "M月d日" : "MMM d"
        return formatter
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 14)
                .padding(.top, 14)
            ScrollView {
                VStack(spacing: 12) {
                    if let error = store.errorMessage {
                        errorBanner(error)
                    }
                    if let snapshot = store.snapshot {
                        liveCard()
                        heroCard(snapshot)
                        stackedCard(snapshot)
                        modelRankCard(snapshot)
                        totalsFooter(snapshot)
                    } else if store.errorMessage == nil {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(L("Scanning agent sessions…"))
                                .font(.callout)
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                    }
                }
                .padding(14)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: ContentHeightKey.self, value: geo.size.height)
                    }
                )
            }
            controls
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 14)
        }
        .frame(width: 348, height: min(scrollContentHeight, maxScrollHeight) + pinnedChromeHeight)
        .onPreferenceChange(ContentHeightKey.self) { scrollContentHeight = $0 }
    }

    // MARK: - Sections

    /// Working-now card, pinned above the totals so "who is running" is the
    /// first thing the popover answers. One row per recently active agent;
    /// a thin idle line when nothing has happened in the current window.
    private func liveCard() -> some View {
        let live = store.liveAgents
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("WORKING NOW"))
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundColor(.secondary)
                Spacer()
                if !live.isEmpty {
                    Text(prefersChinese ? "\(live.count) 个" : "\(live.count)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    LiveDot()
                }
            }
            if live.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "moon.zzz")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    Text(L("All agents idle"))
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
            } else {
                VStack(spacing: 9) {
                    ForEach(live) { agent in
                        liveRow(agent)
                    }
                }
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }

    private func liveRow(_ live: LiveAgent) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .center, spacing: 6) {
                AgentIconView(clientID: live.id, size: 13)
                Text(AgentStyle.displayName(for: live.id))
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(Fmt.tokens(live.today.tokens))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .layoutPriority(1)
            }
            if let recency = liveRecencyLine(live) {
                Text(recency)
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            if !live.todayModels.isEmpty {
                Text(live.todayModels.joined(separator: " + "))
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
        }
        .help(liveTooltip(live))
    }

    /// First caption line: the freshest activity signal the source offers —
    /// current-hour stats, or a reader's last-activity stamp.
    private func liveRecencyLine(_ live: LiveAgent) -> String? {
        if let hour = live.hour {
            return "\(L("this hour")) \(Fmt.tokens(hour.tokens)) · \(hour.messages) \(L("msgs"))"
        }
        if let last = live.lastActivity {
            return Self.activityAge(last)
        }
        return nil
    }

    private func liveTooltip(_ live: LiveAgent) -> String {
        var lines = [AgentStyle.displayName(for: live.id)]
        lines.append("\(L("today")) \(Fmt.tokens(live.today.tokens)) · \(Fmt.cost(live.today.cost))")
        if let hour = live.hour {
            lines.append("\(L("this hour")) \(Fmt.tokens(hour.tokens)) · \(hour.messages) \(L("msgs"))")
        }
        if let last = live.lastActivity {
            lines.append(Self.activityAge(last))
        }
        if !live.todayModels.isEmpty {
            lines.append(live.todayModels.joined(separator: " · "))
        }
        return lines.joined(separator: "\n")
    }

    static func activityAge(_ date: Date) -> String {
        let minutes = max(0, Int(Date().timeIntervalSince(date) / 60))
        if minutes < 1 { return prefersChinese ? "刚刚活跃" : "active just now" }
        return prefersChinese ? "\(minutes) 分钟前活跃" : "active \(minutes) min ago"
    }

    private var header: some View {
        // two aligned groups: the texts keep their shared baseline, the
        // icon cluster shares one vertical center line so the export and
        // refresh glyphs sit level with each other
        HStack(alignment: .center, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(L("Token Usage"))
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                if let snapshot = store.snapshot {
                    Text("· \(Self.dayFormatter.string(from: snapshot.generatedAt))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Spacer()
            HStack(alignment: .center, spacing: 8) {
                if let updated = store.lastRefresh {
                    Text(Self.timeFormatter.string(from: updated))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                if let snapshot = store.snapshot {
                    exportMenu(snapshot)
                }
                Button {
                    store.refresh(force: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12))
                        .rotationEffect(.degrees(refreshAngle))
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
                .onChange(of: store.loading) { loading in
                    // One full turn per refresh. The fetch usually finishes in well
                    // under a second, so a repeatForever spinner would be cut off
                    // mid-cycle and read as a jump; cumulative 360° multiples keep
                    // the glyph orientation identical between refreshes.
                    guard loading else { return }
                    withAnimation(.linear(duration: 0.7)) {
                        refreshAngle += 360
                    }
                }
            }
        }
    }

    /// Export entry in the header: one PNG report card per month and per
    /// year, plus CSVs covering every month / year with agent × model rows.
    private func exportMenu(_ snapshot: UsageSnapshot) -> some View {
        Menu {
            Section(L("Monthly image")) {
                ForEach(Array(snapshot.months.prefix(12))) { month in
                    Button(month.title) {
                        ReportExporter.saveImage(month)
                    }
                }
            }
            Section(L("Yearly image")) {
                ForEach(Array(snapshot.years.prefix(5))) { year in
                    Button(year.title) {
                        ReportExporter.saveImage(year)
                    }
                }
            }
            Section(L("CSV detail")) {
                Button(L("All months")) {
                    ReportExporter.saveCSV(snapshot.months)
                }
                Button(L("All years")) {
                    ReportExporter.saveYearCSV(snapshot.years)
                }
            }
        } label: {
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 12))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundColor(.secondary)
        .help(L("Export reports"))
        .disabled(snapshot.months.isEmpty)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
            Text(message)
                .font(.caption)
            Spacer(minLength: 0)
        }
        .foregroundColor(.orange)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    /// Today's totals in the same card language as the other sections.
    /// The grand total already lives in the menu bar, so the card leads
    /// with the in/out/cache breakdown plus estimated cost; quota left%
    /// + reset stamps as caption.
    private func heroCard(_ snapshot: UsageSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("TODAY · ALL AGENTS"))
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundColor(.secondary)
                Spacer()
                Text("\(snapshot.today.messages) " + L("msgs"))
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                stat(Fmt.tokens(snapshot.today.input), L("in"))
                stat(Fmt.tokens(snapshot.today.output), L("out"))
                stat(Fmt.tokens(snapshot.today.cacheRead), L("cache"))
                Spacer(minLength: 8)
                stat(Fmt.cost(snapshot.today.cost), L("est. cost"))
                    .help(snapshot.suspectRows > 0
                          ? "sanitized: \(snapshot.suspectRows) provider-reported cost rows excluded all-time"
                          : "estimated from tokscale unit prices")
            }
            if let quota = store.quota {
                Text(quotaCaption(quota))
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }

    private func quotaCaption(_ quota: ProviderQuota) -> String {
        var parts: [String] = []
        if prefersChinese {
            if let session = quota.sessionRemainingPercent {
                parts.append("5h 剩 \(Int(session.rounded()))% · \(resetStamp(quota.sessionResetsAt)) 重置")
            }
            if let weekly = quota.weeklyRemainingPercent {
                parts.append("周剩 \(Int(weekly.rounded()))% · \(resetStamp(quota.weeklyResetsAt)) 重置")
            }
        } else {
            if let session = quota.sessionRemainingPercent {
                parts.append("5h \(Int(session.rounded()))% · resets \(resetStamp(quota.sessionResetsAt))")
            }
            if let weekly = quota.weeklyRemainingPercent {
                parts.append("weekly \(Int(weekly.rounded()))% · resets \(resetStamp(quota.weeklyResetsAt))")
            }
        }
        return parts.joined(separator: "   ")
    }

    private func resetStamp(_ date: Date?) -> String {
        guard let date else { return "—" }
        if Calendar.current.isDateInToday(date) {
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm"
            return formatter.string(from: date)
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d HH:mm"
        return formatter.string(from: date)
    }

    /// Syrtis-style card: all-time stats, legend, 30-day stacked bars,
    /// stackable by model or by agent via the segmented control.
    private func stackedCard(_ snapshot: UsageSnapshot) -> some View {
        let days = stackByAgent ? snapshot.agentRecentDays : snapshot.recentDays
        let modelColors = ModelColor.assign(snapshot.modelTotals.map(\.model))
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("LAST 30 DAYS"))
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundColor(.secondary)
                Picker("", selection: $stackByAgent.animation(.easeInOut(duration: 0.15))) {
                    Text(L("Model")).tag(false)
                    Text(L("Agent")).tag(true)
                }
                .pickerStyle(.segmented)
                .controlSize(.mini)
                .labelsHidden()
                .frame(width: 110)
                Spacer()
                if let first = snapshot.recentDays.first?.date, let last = snapshot.recentDays.last?.date {
                    Text("\(shortDay(first)) → \(shortDay(last))")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                stat(Fmt.tokens(snapshot.all.tokens), L("total tokens"), sub: "\(snapshot.activeDays) " + L("active days"))
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    tokenKindStat(Circle(), Fmt.tokens(snapshot.all.input), L("in"))
                    tokenKindStat(RoundedRectangle(cornerRadius: 1.5), Fmt.tokens(snapshot.all.output), L("out"))
                    tokenKindStat(TokenTriangle(), Fmt.tokens(snapshot.all.cacheRead), L("cache"))
                }
                .help(prefersChinese
                      ? "输入 + 输出 + 缓存与总计的差值为推理 token（tokscale 单列，AutoClaw 不单列）"
                      : "input + output + cache fall short of the total by reasoning tokens (tokscale lists them separately; AutoClaw does not)")
            }
            if stackByAgent {
                agentLegend(snapshot)
            } else {
                modelLegend(snapshot, colors: modelColors)
            }
            StackedBars(days: days, displayName: { id in
                stackByAgent ? AgentStyle.displayName(for: id) : id
            }, usesThemeColors: stackByAgent, modelColors: stackByAgent ? nil : modelColors)
            .frame(height: 84)
        }
        .padding(12)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }

    private func modelLegend(_ snapshot: UsageSnapshot, colors: [String: Color]) -> some View {
        let all = snapshot.modelTotals
        let top = Array(all.prefix(showAllModelsLegend ? 20 : 8))
        return LazyVGrid(
            // two fixed columns: full model names ("longcat-2.5-preview" ≈
            // 100pt at 9pt) only fit at ~146pt per cell — 3 columns truncate
            columns: [GridItem(.flexible(), alignment: .leading),
                      GridItem(.flexible(), alignment: .leading)],
            alignment: .leading,
            spacing: 3
        ) {
            ForEach(top) { segment in
                HStack(spacing: 4) {
                    Circle()
                        .fill(colors[segment.model] ?? ModelColor.color(for: segment.model))
                        .frame(width: 7, height: 7)
                    Text(segment.model)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                }
            }
            if all.count > 8 {
                legendMoreButton(expanded: showAllModelsLegend, extra: all.count - 8) {
                    showAllModelsLegend.toggle()
                }
            }
        }
    }

    /// The legends' "+N" cell: tapping reveals the rest of the list (up to
    /// 20 entries), tapping again collapses back to the top 8. Stays visible
    /// while expanded (as "收起") so the list can always be folded back.
    private func legendMoreButton(expanded: Bool, extra: Int,
                                  action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(expanded ? L("Show less")
                          : (prefersChinese ? "展开更多 \(extra) 项" : "+\(extra) more"))
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(.accentColor)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .help(prefersChinese ? "显示全部" : "Show all")
    }

    /// Agent chips: dot + name + today's tokens, tooltip with detail. Same
    /// 9pt text and 2-column grid as the model legend; name + today number
    /// need ~100pt, so anything denser truncates.
    private func agentLegend(_ snapshot: UsageSnapshot) -> some View {
        let all = snapshot.agentTotals
        let top = Array(all.prefix(showAllAgentsLegend ? 20 : 8))
        return LazyVGrid(
            columns: [GridItem(.flexible(), alignment: .leading),
                      GridItem(.flexible(), alignment: .leading)],
            alignment: .leading,
            spacing: 3
        ) {
            ForEach(top) { segment in
                agentChip(segment, agent: snapshot.agents.first { $0.id == segment.model })
            }
            if all.count > 8 {
                legendMoreButton(expanded: showAllAgentsLegend, extra: all.count - 8) {
                    showAllAgentsLegend.toggle()
                }
            }
        }
    }

    private func agentChip(_ segment: ModelSegment, agent: AgentUsage?) -> some View {
        let color = AgentStyle.color(for: segment.model)
        let todayText = (agent?.isActiveToday ?? false) ? Fmt.tokens(agent?.today.tokens ?? 0) : "—"
        var tooltipLines = [AgentStyle.displayName(for: segment.model)]
        if let agent {
            if agent.isActiveToday {
                // today.messages is only real for AutoClaw (tokscale's graph
                // payload carries no per-client message counts)
                var todayLine = "\(L("today")) \(Fmt.tokens(agent.today.tokens)) · \(Fmt.cost(agent.today.cost))"
                if agent.today.messages > 0 {
                    todayLine += " · \(agent.today.messages) \(L("msgs"))"
                }
                tooltipLines.append(todayLine)
                let modelNames = agent.models.prefix(3).map(\.model).joined(separator: ", ")
                if !modelNames.isEmpty {
                    tooltipLines.append(modelNames)
                }
            } else {
                tooltipLines.append("\(L("idle")) · \(prefersChinese ? "累计" : "all") \(Fmt.tokens(agent.all.tokens))")
            }
        }
        return HStack(spacing: 3) {
            let dotColor = AgentStyle.color(for: segment.model)
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
                .overlay(
                    Circle().strokeBorder(
                        AgentStyle.isLight(segment.model)
                            ? Color.secondary.opacity(0.45)
                            : Color.clear,
                        lineWidth: 0.5
                    )
                )
            Text(AgentStyle.displayName(for: segment.model))
                .lineLimit(1)
                .truncationMode(.tail)
                .font(.system(size: 9))
            Text(todayText)
                .font(.system(size: 9).monospacedDigit())
                .foregroundColor(.secondary)
                .layoutPriority(1)
        }
        .help(tooltipLines.joined(separator: "\n"))
    }

    private func stat(_ value: String, _ label: String, sub: String? = nil, size: CGFloat = 16) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.system(size: size, weight: .bold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(label)
                .font(.system(size: 9))
                .foregroundColor(.secondary)
            if let sub {
                Text(sub)
                    .font(.system(size: 8.5))
                    .foregroundColor(.secondary.opacity(0.8))
            }
        }
    }

    /// 30-day header's token-kind subtotal: value over a neutral shape chip
    /// + label. Circle/square/triangle carry the distinction (the color
    /// legend below belongs to models, so shapes avoid that collision).
    private func tokenKindStat<S: Shape>(_ chip: S, _ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            HStack(spacing: 3) {
                chip.fill(Color.secondary)
                    .frame(width: 8, height: 8)
                Text(label)
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }
        }
    }

    private func shortDay(_ date: String) -> String {
        let input = DateFormatter()
        input.dateFormat = "yyyy-MM-dd"
        guard let parsed = input.date(from: date) else { return date }
        let output = DateFormatter()
        output.dateFormat = "M/d"
        return output.string(from: parsed)
    }

    /// Syrtis-style model ranking: five-segment semantic bars per model,
    /// ordered by total tokens or by reference cost via the segmented
    /// control. Antigravity-routed entries (in-plan billing, zero cost)
    /// participate in the same list as every other model.
    private func modelRankCard(_ snapshot: UsageSnapshot) -> some View {
        let models = snapshot.modelTotals.sorted {
            rankByCost ? $0.cost > $1.cost : $0.tokens > $1.tokens
        }
        let windowTokens = models.reduce(0) { $0 + $1.tokens }
        let windowCost = models.reduce(0) { $0 + $1.cost }
        let visible = showAllModels ? Array(models.prefix(20)) : Array(models.prefix(8))
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("MODELS"))
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundColor(.secondary)
                Picker("", selection: $rankByCost.animation(.easeInOut(duration: 0.15))) {
                    Text(L("Usage")).tag(false)
                    Text(L("Cost")).tag(true)
                }
                .pickerStyle(.segmented)
                .controlSize(.mini)
                .labelsHidden()
                .frame(width: 84)
                Spacer()
                Text("\(models.count) · \(Fmt.tokens(windowTokens)) · \(Fmt.cost(windowCost))")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .help(snapshot.suspectRows > 0
                          ? prefersChinese
                          ? "\(models.count) 个模型 · 近 30 天 · 已排除 \(snapshot.suspectRows) 条可疑费用记录（\(Fmt.cost(snapshot.suspectCost))）——provider 上报，约 10⁶ 倍虚高；token 计数保留"
                          : "\(models.count) models · 30d · excluded \(snapshot.suspectRows) suspicious cost rows (\(Fmt.cost(snapshot.suspectCost))) — provider-reported, ~10⁶× overpriced; token counts remain included"
                          : prefersChinese
                          ? "\(models.count) 个模型 · 近 30 天"
                          : "\(models.count) models · 30d")
            }
            HStack(spacing: 10) {
                legendItem(ModelColor.input, L("in (legend)"))
                legendItem(ModelColor.output, L("out (legend)"))
                legendItem(ModelColor.cacheRead, L("cache (legend)"))
                // no cacheWrite chip: its only live source (omp) has been
                // idle for 30+ days, so the 30-day bar never shows it — the
                // bar segment and tooltip still handle it if it returns
                legendItem(ModelColor.reasoning, L("reason (legend)"))
                Spacer()
            }
            VStack(spacing: 8) {
                ForEach(visible) { segment in
                    modelRow(segment, clients: snapshot.modelClients[segment.model] ?? [],
                             windowTokens: windowTokens, windowCost: windowCost, byCost: rankByCost)
                }
            }
            if models.count > 8 {
                Button {
                    showAllModels.toggle()
                } label: {
                    Text(showAllModels ? L("Show less") : (prefersChinese ? "展开更多 \(models.count - 8) 项" : "Show \(models.count - 8) more"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.accentColor)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }

    private func legendItem(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 1)
                .fill(color)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.system(size: 9))
                .foregroundColor(.secondary)
        }
    }

    /// In cost mode the right-hand number and share switch to the cost
    /// dimension; the segmented bar always shows token-kind composition.
    private func modelRow(_ segment: ModelSegment, clients: [String],
                          windowTokens: Int, windowCost: Double = 0, byCost: Bool = false) -> some View {
        VStack(spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(segment.model)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .font(.system(size: 11, weight: .medium))
                Spacer(minLength: 8)
                Text(byCost ? Fmt.cost(segment.cost) : Fmt.tokens(segment.tokens))
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
            }
            HStack(spacing: 8) {
                usageBar(segment)
                    .frame(height: 6)
                let share = byCost
                    ? segment.cost / max(windowCost, 0.01) * 100
                    : Double(segment.tokens) / Double(max(windowTokens, 1)) * 100
                Text(share >= 1 ? "\(Int(share))%" : "<1%")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundColor(.secondary)
                    .frame(minWidth: 40, alignment: .trailing)
            }
        }
        .help(modelTooltip(segment, clients: clients))
    }

    private func usageBar(_ segment: ModelSegment) -> some View {
        let total = max(segment.tokens, 1)
        return GeometryReader { geo in
            HStack(spacing: 1) {
                kindBar(ModelColor.input, segment.input, total, geo.size.width)
                kindBar(ModelColor.output, segment.output, total, geo.size.width)
                kindBar(ModelColor.cacheRead, segment.cacheRead, total, geo.size.width)
                kindBar(ModelColor.cacheWrite, segment.cacheWrite, total, geo.size.width)
                kindBar(ModelColor.reasoning, segment.reasoning, total, geo.size.width)
            }
        }
        .clipShape(Capsule())
        .background(Color.secondary.opacity(0.15), in: Capsule())
    }

    private func kindBar(_ color: Color, _ value: Int, _ total: Int, _ width: CGFloat) -> some View {
        Rectangle()
            .fill(value > 0 ? AnyShapeStyle(color) : AnyShapeStyle(.clear))
            .frame(width: value > 0 ? max(2, CGFloat(value) / CGFloat(total) * width) : 0)
    }

    private func modelTooltip(_ segment: ModelSegment, clients: [String]) -> String {
        var lines: [String] = []
        if !clients.isEmpty {
            lines.append(clients.map { AgentStyle.displayName(for: $0) }.joined(separator: " · "))
        }
        lines.append("\(Fmt.tokens(segment.tokens)) tok · \(Fmt.cost(segment.cost))")
        let total = max(segment.tokens, 1)
        let inPct = Int((Double(segment.input) / Double(total)) * 100)
        let outPct = Int((Double(segment.output) / Double(total)) * 100)
        let cachePct = Int((Double(segment.cacheRead) / Double(total)) * 100)
        let inLine = "\(L("in")) \(Fmt.tokens(segment.input)) (\(inPct)%)".replacingOccurrences(of: "  ", with: " ")
        let outLine = "\(L("out")) \(Fmt.tokens(segment.output)) (\(outPct)%)".replacingOccurrences(of: "  ", with: " ")
        let cacheLine = "\(L("cache")) \(Fmt.tokens(segment.cacheRead)) (\(cachePct)%)".replacingOccurrences(of: "  ", with: " ")
        lines.append("\(inLine) · \(outLine) · \(cacheLine)")
        // only non-zero kinds — the old combined line read "缓存写 0" on
        // every reasoning-bearing model
        if segment.cacheWrite > 0 {
            lines.append("\(L("cacheW (legend)")) \(Fmt.tokens(segment.cacheWrite))")
        }
        if segment.reasoning > 0 {
            lines.append("\(L("reason (legend)")) \(Fmt.tokens(segment.reasoning))")
        }
        if let price = ModelPricing.price(for: segment.model) {
            let rates = String(format: "$%.3f · $%.3f", price.input, price.output)
            lines.append("\(L("ref in/out per M")) \(rates) (\(price.slug))")
        }
        return lines.joined(separator: "\n")
    }

    private func totalsFooter(_ snapshot: UsageSnapshot) -> some View {
        VStack(spacing: 4) {
            totalRow(L("Week"), snapshot.week)
            totalRow(L("Month"), snapshot.month)
            Text(L("OpenRouter reference rates"))
                .font(.system(size: 9))
                .foregroundColor(.secondary.opacity(0.7))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 4)
    }

    private func totalRow(_ label: String, _ bucket: Bucket) -> some View {
        HStack(spacing: 5) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondary)
            Text("\(L("in")) \(Fmt.tokens(bucket.input)) · \(L("out")) \(Fmt.tokens(bucket.output)) · \(L("cache")) \(Fmt.tokens(bucket.cacheRead)) · \(L("reason (legend)")) \(Fmt.tokens(bucket.reasoning))")
                .font(.system(size: 9).monospacedDigit())
                .foregroundColor(.secondary.opacity(0.8))
                .lineLimit(1)
                .minimumScaleFactor(0.55)
            Spacer(minLength: 0)
            Text(Fmt.tokens(bucket.tokens))
                .font(.system(size: 11, weight: .medium).monospacedDigit())
            Text(Fmt.cost(bucket.cost))
                .font(.system(size: 11).monospacedDigit())
                .foregroundColor(.secondary)
                .frame(width: 58, alignment: .trailing)
        }
        .help(prefersChinese
              ? "输入 + 输出 + 缓存读 + 推理，与总量的差值为缓存写"
              : "input + output + cache read + reasoning; the gap to the total is cache write")
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Button {
                NSApp.activate(ignoringOtherApps: true)
                NSApp.terminate(nil)
            } label: {
                Label(L("Quit"), systemImage: "power")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                openTUI()
            } label: {
                Label("TUI", systemImage: "terminal")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Spacer(minLength: 8)

            Toggle(L("Launch at Login"), isOn: Binding(
                get: { store.launchAtLogin },
                set: { _ in store.toggleLaunchAtLogin() }
            ))
            .font(.system(size: 11))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .fixedSize()
        }
    }

    private func openTUI() {
        let script = """
        tell application "Terminal"
            do script "tokscale tui"
            activate
        end tell
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        try? process.run()
    }
}

struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Pulsing "activity now" beacon for the working-now card: a green dot
/// with a ring that expands and fades on a loop.
struct LiveDot: View {
    @State private var pulse = false

    var body: some View {
        Circle()
            .fill(Color.green)
            .frame(width: 7, height: 7)
            .background(
                Circle()
                    .stroke(Color.green, lineWidth: 1.5)
                    .scaleEffect(pulse ? 2.1 : 1.0)
                    .opacity(pulse ? 0 : 0.7)
            )
            .onAppear {
                withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) {
                    pulse = true
                }
            }
    }
}
