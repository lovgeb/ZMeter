import SwiftUI
import ZMeterCore

/// Inspector footer for `UsageFlowCardView`, showing a fixed-height (44pt) summary
/// during idle/hover states and smoothly revealing a compact counterpart breakdown list
/// when an Agent or Model with `>= 2` connected counterparts is selected/pinned.
struct UsageFlowInspectorFooterView: View {
    let snapshot: UsageSnapshot
    let period: PeriodSnapshot
    let graph: SankeyGraph
    let modelColors: [String: Color]
    let activeTarget: SankeyInteractionTarget?
    let pinnedTarget: SankeyInteractionTarget?
    let pinnedNodeTarget: SankeyInteractionTarget?
    let isPinned: Bool
    let chinese: Bool
    let onHoverFlow: (SankeyFlow) -> Void
    let onEndHoverFlow: (SankeyFlow) -> Void
    let onTapFlow: (SankeyFlow) -> Void
    let onUnpin: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let counterpartRows = SankeyFlowReadout.counterpartBreakdown(
            for: pinnedNodeTarget,
            in: graph,
            chinese: chinese
        )

        VStack(spacing: 6) {
            CardHairline()
            Group {
                if let activeTarget, let payload = activeFooterPayload(for: activeTarget) {
                    activeInspectorView(payload: payload)
                } else {
                    idleInspectorView
                }
            }
            .frame(height: 44, alignment: .center)

            if !counterpartRows.isEmpty {
                let isPreviewingOther = !SankeySelectionState.isTarget(
                    activeTarget,
                    relatedToPinned: pinnedNodeTarget
                )
                let showsAnchoredHeader = isPreviewingOther || isPinnedFlow
                let pinnedLabel = pinnedNodeLabel(for: pinnedNodeTarget)
                CardHairline()
                UsageFlowCounterpartBreakdownView(
                    rows: counterpartRows,
                    modelColors: modelColors,
                    activeTarget: activeTarget,
                    pinnedTarget: pinnedTarget,
                    pinnedContextLabel: showsAnchoredHeader ? pinnedLabel : nil,
                    isPreviewingOther: isPreviewingOther,
                    chinese: chinese,
                    onHoverFlow: onHoverFlow,
                    onEndHoverFlow: onEndHoverFlow,
                    onTapFlow: onTapFlow,
                    onUnpin: isPreviewingOther ? onUnpin : nil
                )
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(ZMotion.state(reduceMotion: reduceMotion), value: pinnedNodeTarget)
    }

    private func activeInspectorView(payload: ActiveFooterPayload) -> some View {
        let effOther = TokenCompositionBar.effectiveOther(
            total: payload.tokens,
            input: payload.breakdown.input,
            output: payload.breakdown.output,
            cacheRead: payload.breakdown.cacheRead,
            reasoning: payload.breakdown.reasoning
        )

        return VStack(alignment: .leading, spacing: 5) {
            activeHeaderRow(payload: payload)
                .frame(height: 15)

            TokenCompositionBar(
                input: payload.breakdown.input,
                output: payload.breakdown.output,
                cacheRead: payload.breakdown.cacheRead,
                reasoning: payload.breakdown.reasoning,
                other: effOther,
                height: 4
            )

            TokenBreakdownStripView(
                total: payload.tokens,
                input: payload.breakdown.input,
                output: payload.breakdown.output,
                cacheRead: payload.breakdown.cacheRead,
                reasoning: payload.breakdown.reasoning,
                other: effOther
            )
            .frame(height: 15)
        }
        .help(DashboardView.formatTokenBreakdownTooltip(
            total: payload.tokens,
            input: payload.breakdown.input,
            output: payload.breakdown.output,
            cacheRead: payload.breakdown.cacheRead,
            cacheWrite: payload.breakdown.cacheWrite,
            reasoning: payload.breakdown.reasoning,
            chinese: chinese
        ))
        .transaction { $0.animation = nil }
    }

    private func activeHeaderRow(payload: ActiveFooterPayload) -> some View {
        HStack(alignment: .center, spacing: 5) {
            if payload.showsBadge {
                inspectorBadge(payload: payload)
            }
            Text(payload.title)
                .font(ZType.microSemibold)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            Spacer(minLength: 4)
            Text(Fmt.tokens(payload.tokens))
                .font(ZType.microSemibold.monospacedDigit())
                .foregroundStyle(.primary)
                .fixedSize()
            Text(payload.shareText)
                .font(ZType.microMedium.monospacedDigit())
                .foregroundStyle(isPinned ? Color.primary.opacity(0.82) : .secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(
                    Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07),
                    in: Capsule()
                )
                .fixedSize()
            if isPinned {
                escapeKeyHintView
                TreemapUnpinButton(action: onUnpin)
            }
        }
    }

    private var escapeKeyHintView: some View {
        Text("Esc")
            .font(ZType.microMedium)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(
                Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05),
                in: RoundedRectangle(cornerRadius: 3.5, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.12),
                        lineWidth: 0.75
                    )
            }
            .fixedSize()
            .help(L("Press Esc to unpin", chinese: chinese))
            .accessibilityHidden(true)
    }

    private var isPinnedFlow: Bool {
        if case .flow = pinnedTarget {
            return true
        }
        return false
    }

    nonisolated static func formatFlowShareText(
        tokens: Int,
        totalTokens: Int,
        chinese: Bool = prefersChinese
    ) -> String {
        let fraction = (totalTokens > 0 && tokens > 0) ? Double(tokens) / Double(totalTokens) : 0
        let share = SankeyFlowReadout.formatShare(fraction)
        let denominator = L("of total", chinese: chinese)
        return chinese ? "\(denominator) \(share)" : "\(share) \(denominator)"
    }

    @ViewBuilder
    private func inspectorBadge(payload: ActiveFooterPayload) -> some View {
        let ring = Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
        if payload.isTail {
            ZStack {
                Circle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.09))
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 13, height: 13)
        } else if let iconID = payload.iconClientID {
            AgentIconView(clientID: iconID, size: 13, ringColor: ring)
        } else {
            Circle()
                .fill(payload.dotColor)
                .frame(width: 8, height: 8)
        }
    }

    private var idleInspectorView: some View {
        let metrics = DashboardView.timeIdleFooterMetrics(
            period: period,
            snapshot: snapshot,
            shortDay: { Fmt.shortDay($0) },
            chinese: chinese
        )
        let flowHint = L("Hover or select a node or flow for cache/in/out", chinese: chinese)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                footerStat(metrics.leading)
                Spacer(minLength: 6)
                if let trailing = metrics.trailing {
                    footerStat(trailing)
                }
            }
            .frame(height: 15)

            HStack(alignment: .center, spacing: 5) {
                HStack(spacing: 2.5) {
                    Circle().fill(ModelColor.cacheRead.opacity(0.78)).frame(width: 4.5, height: 4.5)
                    Circle().fill(ModelColor.input.opacity(0.78)).frame(width: 4.5, height: 4.5)
                    Circle().fill(ModelColor.output.opacity(0.78)).frame(width: 4.5, height: 4.5)
                }
                Text(flowHint)
                    .font(ZType.micro)
                    .foregroundStyle(Color.secondary.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if let secondaryTrailing = metrics.secondaryTrailing {
                    Text(secondaryTrailing)
                        .font(ZType.micro.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .frame(height: 15)
        }
    }

    private func footerStat(_ stat: DashboardView.TimeFooterMetrics.Stat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(stat.label)
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(stat.value)
                .font(ZType.microMedium.monospacedDigit())
                .foregroundStyle(Color.primary.opacity(0.86))
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

private extension UsageFlowInspectorFooterView {
    struct ActiveFooterPayload {
        let title: String
        let iconClientID: String?
        let isTail: Bool
        let showsBadge: Bool
        let dotColor: Color
        let tokens: Int
        let shareText: String
        let breakdown: SankeyTokenBreakdown
    }

    func pinnedNodeLabel(for target: SankeyInteractionTarget?) -> String? {
        guard let target else { return nil }
        switch target {
        case let .agent(agentID):
            return graph.agent(id: agentID)?.label ?? AgentStyle.displayName(for: agentID)
        case let .model(modelID):
            return graph.model(id: modelID)?.label ?? modelID
        case .flow:
            return nil
        }
    }

    func activeFooterPayload(for target: SankeyInteractionTarget) -> ActiveFooterPayload? {
        switch target {
        case let .agent(agentID):
            guard let node = graph.agent(id: agentID) else { return nil }
            return ActiveFooterPayload(
                title: node.label,
                iconClientID: node.isTail ? nil : node.id,
                isTail: node.isTail,
                showsBadge: true,
                dotColor: node.isTail ? .secondary : AgentStyle.color(for: node.id),
                tokens: node.tokens,
                shareText: DashboardView.shareText(node.tokens, of: graph.totalTokens),
                breakdown: node.breakdown
            )
        case let .model(modelID):
            guard let node = graph.model(id: modelID) else { return nil }
            return ActiveFooterPayload(
                title: node.label,
                iconClientID: nil,
                isTail: node.isTail,
                showsBadge: node.isTail,
                dotColor: node.isTail ? .secondary : (modelColors[node.id] ?? ModelColor.color(for: node.id)),
                tokens: node.tokens,
                shareText: DashboardView.shareText(node.tokens, of: graph.totalTokens),
                breakdown: node.breakdown
            )
        case let .flow(agentID, modelID):
            guard let flow = graph.flow(agentID: agentID, modelID: modelID) else { return nil }
            let agentNode = graph.agent(id: agentID)
            let modelNode = graph.model(id: modelID)
            let agentTitle = agentNode?.shortLabel ?? AgentStyle.shortName(for: agentID)
            let modelTitle = modelNode?.label ?? modelID
            let isTailAgent = agentNode?.isTail ?? false
            return ActiveFooterPayload(
                title: "\(agentTitle) → \(modelTitle)",
                iconClientID: isTailAgent ? nil : agentID,
                isTail: isTailAgent,
                showsBadge: true,
                dotColor: isTailAgent ? .secondary : AgentStyle.color(for: agentID),
                tokens: flow.tokens,
                shareText: Self.formatFlowShareText(
                    tokens: flow.tokens,
                    totalTokens: graph.totalTokens,
                    chinese: chinese
                ),
                breakdown: flow.breakdown
            )
        }
    }
}
