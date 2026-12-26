import SwiftUI
import ZMeterCore

/// Unified dashboard card merging "BY MODEL" and "BY AGENT" into a single
/// Sankey usage flow diagram (Agents → Models) with a fixed-height inspector footer.
struct UsageFlowCardView: View {
    let snapshot: UsageSnapshot
    let period: PeriodSnapshot
    let installedAgentInventory: InstalledAgentInventory?
    let previewHoveredTimeModel: String?
    @Binding var selectedModelAgent: String?
    let onJumpToCurrentPeriod: () -> Void
    var chinese: Bool = prefersChinese

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection = SankeySelectionState()
    @StateObject private var flowCache = SankeyFlowCache()

    private var innerCardWidth: CGFloat {
        ZMetrics.popoverWidth - ZMetrics.contentPadding * 2 - ZMetrics.cardPadding * 2
    }

    private func isAgentInstalled(_ clientID: String) -> Bool {
        installedAgentInventory?.isInstalled(clientID) ?? true
    }

    var body: some View {
        let visibleAgentIDs = period.agentTotals
            .filter { isAgentInstalled($0.model) }
            .map(\.model)
        let activeAgent = selectedModelAgent.flatMap { agentID in
            (isAgentInstalled(agentID) && period.modelsByAgent[agentID] != nil) ? agentID : nil
        }
        let memoized = flowCache.resolve(SankeyFlowCacheRequest(
            snapshotGeneratedAt: snapshot.generatedAt,
            period: period,
            selectedAgentID: activeAgent,
            visibleAgentIDs: visibleAgentIDs,
            width: innerCardWidth,
            chinese: chinese,
            isAgentInstalled: { isAgentInstalled($0) }
        ))
        let activeTarget = selection.activeTarget(
            in: memoized.graph,
            selectedAgentID: activeAgent,
            previewHoveredModelID: previewHoveredTimeModel
        )
        let showingPinned = selection.isShowingPinned(
            displayed: activeTarget,
            selectedAgentID: activeAgent
        )

        VStack(alignment: .leading, spacing: 9) {
            headerRow(graph: memoized.graph)
            heroMetricsRow

            if period.bucket.tokens == 0 || memoized.graph.isEmpty {
                EmptyPeriodWellView(
                    icon: "chart.bar.xaxis",
                    title: L("No usage in this period", chinese: chinese),
                    subtitle: periodRangeLabel(period)
                )
            } else {
                if period.cacheSummary.shouldDisplay {
                    CacheEfficiencyStripView(summary: period.cacheSummary)
                }

                columnHeadersRow

                SankeyDiagramView(
                    layout: memoized.layout,
                    modelColors: memoized.modelColors,
                    activeTarget: activeTarget,
                    pinnedTarget: selection.pinned,
                    selectedAgentID: activeAgent,
                    chinese: chinese,
                    onHover: { selection.hover($0) },
                    onEndHover: { selection.endHover($0) },
                    onTapAgent: { handleTapAgent($0, activeAgent: activeAgent) },
                    onTapModel: { selection.togglePin(.model($0.id)) },
                    onTapFlow: { selection.togglePin(.flow(agentID: $0.agentID, modelID: $0.modelID)) }
                )

                UsageFlowInspectorFooterView(
                    snapshot: snapshot,
                    period: period,
                    graph: memoized.graph,
                    modelColors: memoized.modelColors,
                    activeTarget: activeTarget,
                    isPinned: showingPinned,
                    chinese: chinese,
                    onUnpin: { handleUnpin(activeAgent: activeAgent) }
                )
            }
        }
        .cardSurface()
        .onChange(of: period.period) { _ in
            selection.clear()
        }
        .onChange(of: period.offset) { _ in
            selection.clear()
        }
    }

    private func handleTapAgent(_ node: SankeyNode, activeAgent: String?) {
        if node.isTail {
            selection.togglePin(.agent(node.id))
            return
        }
        selection.unpin()
        withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
            selectedModelAgent = (activeAgent == node.id) ? nil : node.id
        }
    }

    private func handleUnpin(activeAgent: String?) {
        if selection.pinned != nil {
            selection.unpin()
        } else if activeAgent != nil {
            withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
                selectedModelAgent = nil
            }
        }
    }

    private func headerRow(graph: SankeyGraph) -> some View {
        let rangeText = periodRangeLabel(period)
        let fullPrefix = headerCountPrefix(graph: graph, compact: false)
        let compactPrefix = headerCountPrefix(graph: graph, compact: true)

        return HStack(alignment: .center, spacing: 6) {
            Text(L("USAGE FLOW", chinese: chinese))
                .font(ZType.section)
                .tracking(ZType.sectionTracking)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 4)
            ViewThatFits(in: .horizontal) {
                headerTrailing(prefix: fullPrefix, rangeText: rangeText)
                headerTrailing(prefix: compactPrefix, rangeText: rangeText)
                headerTrailing(prefix: "", rangeText: rangeText)
            }
        }
    }

    @ViewBuilder
    private func headerTrailing(prefix: String, rangeText: String) -> some View {
        if period.offset < 0 {
            HStack(alignment: .center, spacing: 0) {
                if !prefix.isEmpty {
                    Text(prefix)
                        .font(ZType.micro.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Button {
                    onJumpToCurrentPeriod()
                } label: {
                    HStack(spacing: 3) {
                        Text(rangeText)
                            .font(ZType.microMedium.monospacedDigit())
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 8.5, weight: .semibold))
                    }
                    .foregroundStyle(Color.accentColor)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("Jump to current period", chinese: chinese))
                .accessibilityLabel(L("Jump to current period", chinese: chinese))
            }
            .lineLimit(1)
            .fixedSize()
        } else {
            Text("\(prefix)\(rangeText)")
                .font(ZType.micro.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
    }

    private func headerCountPrefix(graph: SankeyGraph, compact: Bool) -> String {
        guard period.bucket.tokens > 0, !graph.isEmpty else { return "" }
        let agents = graph.visibleAgentCount
        let models = graph.visibleModelCount
        if compact {
            return chinese ? "\(agents)A·\(models)M · " : "\(agents)A · \(models)M · "
        }
        if chinese {
            return "\(agents) 个 Agent · \(models) 个模型 · "
        }
        let agentWord = agents == 1 ? "agent" : "agents"
        let modelWord = models == 1 ? "model" : "models"
        return "\(agents) \(agentWord) · \(models) \(modelWord) · "
    }

    private var heroMetricsRow: some View {
        HStack(alignment: .center, spacing: 6) {
            Text(Fmt.tokens(period.bucket.tokens))
                .font(ZType.cardHero)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let deltaText = period.formattedDeltaPercent, let pct = period.deltaPercent {
                periodDeltaBadge(deltaText: deltaText, pct: pct)
            }
            Spacer(minLength: 4)
            periodSubLabelView
                .help(periodSubLabelTooltip)
        }
    }

    private var columnHeadersRow: some View {
        HStack(alignment: .center, spacing: 0) {
            Text(L("Agents", chinese: chinese))
                .font(ZType.microMedium)
                .foregroundStyle(Color.secondary.opacity(0.82))
            Spacer(minLength: 4)
            Text(L("Models", chinese: chinese))
                .font(ZType.microMedium)
                .foregroundStyle(Color.secondary.opacity(0.82))
        }
        .padding(.bottom, -4)
    }
}

extension UsageFlowCardView {
    private func periodRangeLabel(_ period: PeriodSnapshot) -> String {
        DashboardView.formatPeriodRangeLabel(
            period,
            referenceDate: snapshot.generatedAt,
            calendar: snapshot.calendar,
            chinese: chinese
        )
    }

    @ViewBuilder
    private var periodSubLabelView: some View {
        if period.period == .day {
            Text("\(DashboardView.countString(period.bucket.messages)) \(L("msgs", chinese: chinese))")
                .font(ZType.microMedium.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.80)
                .allowsTightening(true)
        } else {
            Text("\(period.activeDays)/\(period.spanDays) \(L("active days", chinese: chinese))")
                .font(ZType.microMedium.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.80)
                .allowsTightening(true)
        }
    }

    private var periodSubLabelTooltip: String {
        let msgs = "\(DashboardView.countString(period.bucket.messages)) \(L("msgs", chinese: chinese))"
        if period.period == .day { return msgs }
        var parts = [msgs]
        if period.dailyAverageTokens > 0 {
            parts.append("\(L("Daily avg", chinese: chinese)) \(Fmt.tokens(period.dailyAverageTokens))")
        }
        return parts.joined(separator: " · ")
    }

    private func periodDeltaBadge(deltaText: String, pct: Double) -> some View {
        let isFlat = period.bucket.tokens == period.previousTokens
        let foreground: Color = isFlat
            ? .secondary
            : (pct > 0
                ? ZColor.positive(for: colorScheme)
                : ZColor.declineForeground(for: colorScheme))
        let background: Color = isFlat
            ? Color.primary.opacity(0.07)
            : (pct > 0
                ? Color.green.opacity(colorScheme == .dark ? 0.16 : 0.11)
                : ZColor.declineBackground(for: colorScheme))
        return Text("\(DashboardView.periodDeltaPrefix(period, chinese: chinese)) \(deltaText)")
            .font(ZType.microSemibold.monospacedDigit())
            .foregroundStyle(foreground)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(background, in: Capsule())
            .help(periodDeltaTooltip(deltaText: deltaText))
    }

    private func periodDeltaTooltip(deltaText: String) -> String {
        let cal = snapshot.calendar
        let currentYear = cal.component(.year, from: snapshot.generatedAt)
        let prevStartYear = yearFromDayKey(period.previousStartKey)
        let prevEndYear = yearFromDayKey(period.previousEndKey)
        let includeStartYear = prevStartYear != nil && prevStartYear != currentYear
        let includeEndYear = prevEndYear != nil && prevEndYear != currentYear && prevEndYear != prevStartYear
        let range: String
        if period.previousStartKey == period.previousEndKey {
            range = DashboardView.formatDayKey(period.previousStartKey, includeYear: includeStartYear)
        } else {
            let start = DashboardView.formatDayKey(period.previousStartKey, includeYear: includeStartYear)
            let end = DashboardView.formatDayKey(period.previousEndKey, includeYear: includeEndYear)
            range = "\(start) – \(end)"
        }
        return DashboardView.formatPeriodDeltaTooltip(
            prefix: DashboardView.periodDeltaPrefix(period, chinese: chinese),
            range: range,
            previousTokens: period.previousTokens,
            currentTokens: period.bucket.tokens,
            deltaText: deltaText,
            chinese: chinese
        )
    }

    private func yearFromDayKey(_ key: String) -> Int? {
        let prefix = key.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).first
        return prefix.flatMap { Int($0) }
    }
}
