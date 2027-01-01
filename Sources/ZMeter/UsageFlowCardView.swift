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
    @Binding var sankeyPinnedTarget: SankeyInteractionTarget?
    @Binding var sankeyAnchorNode: SankeyInteractionTarget?
    let onJumpToCurrentPeriod: () -> Void
    var currencyContext: CurrencyDisplayContext = .usdFallback
    var chinese: Bool = prefersChinese

    @Environment(\.colorScheme) var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredTarget: SankeyInteractionTarget?
    @StateObject private var flowCache = SankeyFlowCache()

    private var currentSelection: SankeySelectionState {
        SankeySelectionState(
            hovered: hoveredTarget,
            pinned: sankeyPinnedTarget,
            anchorNode: sankeyAnchorNode
        )
    }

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
        let activeAgent = SankeyGraphBuilder.resolveActiveAgent(
            selectedAgentID: selectedModelAgent,
            period: period,
            isAgentInstalled: { isAgentInstalled($0) }
        )
        let memoized = flowCache.resolve(SankeyFlowCacheRequest(
            snapshotGeneratedAt: snapshot.generatedAt,
            period: period,
            selectedAgentID: activeAgent,
            visibleAgentIDs: visibleAgentIDs,
            width: innerCardWidth,
            chinese: chinese,
            isAgentInstalled: { isAgentInstalled($0) }
        ))
        let selection = currentSelection
        let activeTarget = selection.activeTarget(
            in: memoized.graph,
            selectedAgentID: activeAgent,
            previewHoveredModelID: previewHoveredTimeModel
        )
        let showingPinned = selection.isShowingPinned(
            displayed: activeTarget,
            selectedAgentID: activeAgent
        )
        let pinnedNodeTarget = selection.pinnedNodeTarget(
            in: memoized.graph,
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
                let cacheSummary = activeAgent.map { period.cacheSummary(forAgent: $0) } ?? period.cacheSummary
                let cacheScopeLabel = activeAgent.map { agentID in
                    memoized.graph.agent(id: agentID)?.shortLabel ?? AgentStyle.shortName(for: agentID)
                }
                if cacheSummary.shouldDisplay {
                    CacheEfficiencyStripView(
                        summary: cacheSummary,
                        scopeLabel: cacheScopeLabel,
                        currencyContext: currencyContext,
                        chinese: chinese
                    )
                    .transition(.opacity)
                }

                columnHeadersRow(graph: memoized.graph, activeTarget: activeTarget, isPinned: showingPinned)

                SankeyDiagramView(
                    layout: memoized.layout,
                    modelColors: memoized.modelColors,
                    activeTarget: activeTarget,
                    pinnedTarget: sankeyPinnedTarget,
                    selectedAgentID: activeAgent,
                    chinese: chinese,
                    onHover: { hoveredTarget = $0 },
                    onEndHover: { target in
                        if hoveredTarget == target {
                            hoveredTarget = nil
                        }
                    },
                    onTapAgent: { handleTapAgent($0, activeAgent: activeAgent) },
                    onTapModel: { handleTapModel($0, activeAgent: activeAgent) },
                    onTapFlow: { handleTapFlow($0, activeAgent: activeAgent) },
                    onTapBackground: { handleClearFocus(activeAgent: activeAgent) }
                )

                UsageFlowInspectorFooterView(
                    snapshot: snapshot,
                    period: period,
                    graph: memoized.graph,
                    modelColors: memoized.modelColors,
                    activeTarget: activeTarget,
                    pinnedTarget: sankeyPinnedTarget,
                    pinnedNodeTarget: pinnedNodeTarget,
                    isPinned: showingPinned,
                    chinese: chinese,
                    onHoverFlow: { flow in
                        hoveredTarget = .flow(agentID: flow.agentID, modelID: flow.modelID)
                    },
                    onEndHoverFlow: { flow in
                        let target = SankeyInteractionTarget.flow(agentID: flow.agentID, modelID: flow.modelID)
                        if hoveredTarget == target {
                            hoveredTarget = nil
                        }
                    },
                    onTapFlow: { handleTapFlow($0, activeAgent: activeAgent) },
                    onUnpin: { handleClearFocus(activeAgent: activeAgent) }
                )
            }
        }
        .cardSurface()
        .onChange(of: period.period) { _ in
            clearLocalAndPinnedSelection()
        }
        .onChange(of: period.offset) { _ in
            clearLocalAndPinnedSelection()
        }
    }

    private func clearLocalAndPinnedSelection() {
        hoveredTarget = nil
        sankeyPinnedTarget = nil
        sankeyAnchorNode = nil
    }

    private func applySelectionMutation(_ mutate: (inout SankeySelectionState) -> String?) {
        var next = currentSelection
        let nextAgent = mutate(&next)
        sankeyPinnedTarget = next.pinned
        sankeyAnchorNode = next.anchorNode
        if nextAgent != selectedModelAgent {
            withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
                selectedModelAgent = nextAgent
            }
        }
    }

    private func handleTapAgent(_ node: SankeyNode, activeAgent: String?) {
        applySelectionMutation { $0.tapAgent(node, currentSelectedAgentID: activeAgent) }
    }

    private func handleTapModel(_ node: SankeyNode, activeAgent: String?) {
        applySelectionMutation { $0.tapModel(node, currentSelectedAgentID: activeAgent) }
    }

    private func handleTapFlow(_ flow: SankeyFlow, activeAgent: String?) {
        applySelectionMutation { $0.tapFlow(flow, currentSelectedAgentID: activeAgent) }
    }

    private func handleClearFocus(activeAgent: String?) {
        sankeyPinnedTarget = nil
        sankeyAnchorNode = nil
        if activeAgent != nil || selectedModelAgent != nil {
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
}
