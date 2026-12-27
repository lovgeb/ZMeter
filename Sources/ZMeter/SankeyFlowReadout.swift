import CoreGraphics
import Foundation
import ZMeterCore

/// Inline readout rendered inside the center ribbon zone beside a connected left Agent bar
/// when a right-column Model node is focused.
struct SankeyInlineAgentReadout: Identifiable, Equatable {
    var id: String { agentID }
    let agentID: String
    let text: String
    let centerY: CGFloat
    let flow: SankeyFlow
    var share: Double { flow.shareOfModel }
}

/// Inline readout rendered inside the center ribbon zone beside a connected right Model bar
/// when a left-column Agent node or single Flow is focused.
struct SankeyInlineModelReadout: Identifiable, Equatable {
    var id: String { modelID }
    let modelID: String
    let text: String
    let centerY: CGFloat
    let flow: SankeyFlow
    var share: Double { flow.shareOfAgent }
}

/// A single row in the pinned node's counterpart breakdown list inside `UsageFlowInspectorFooterView`.
struct SankeyCounterpartRow: Identifiable, Equatable {
    enum Kind: Equatable {
        case model(id: String, isTail: Bool)
        case agent(id: String, isTail: Bool)
        case overflow(count: Int)
    }

    let id: String
    let kind: Kind
    let label: String
    let tokens: Int
    let share: Double
    let flow: SankeyFlow?
}

/// Pure formatting and layout helpers for per-flow in-diagram readouts and pinned counterpart breakdowns.
enum SankeyFlowReadout {
    static let defaultMaxCounterpartRows = 5

    static func formatShare(_ fraction: Double) -> String {
        guard fraction > 0 else { return "0%" }
        let pct = fraction * 100
        return pct < 1 ? "<1%" : "\(Int(pct.rounded()))%"
    }

    static func formatFlowReadout(tokens: Int, share: Double) -> String {
        "\(Fmt.tokens(tokens)) · \(formatShare(share))"
    }

    /// Returns the dynamic `<tokens> · <shareOfAgent>` subtitle for a connected right-column model node
    /// when an Agent or Flow is focused; returns `nil` for idle, Model focus, or unconnected models.
    static func modelSubtitleReadout(
        for modelID: String,
        activeTarget: SankeyInteractionTarget?,
        graph: SankeyGraph
    ) -> String? {
        guard let activeTarget else { return nil }
        switch activeTarget {
        case let .agent(agentID):
            guard let flow = graph.flow(agentID: agentID, modelID: modelID) else { return nil }
            return formatFlowReadout(tokens: flow.tokens, share: flow.shareOfAgent)
        case let .flow(agentID, targetModelID):
            guard targetModelID == modelID,
                  let flow = graph.flow(agentID: agentID, modelID: modelID) else { return nil }
            return formatFlowReadout(tokens: flow.tokens, share: flow.shareOfAgent)
        case .model:
            return nil
        }
    }

    private struct RawInlineReadout {
        let agentID: String
        let text: String
        let desiredY: CGFloat
        let flow: SankeyFlow
    }

    /// Computes non-overlapping `<tokens> · <shareOfModel>` inline readouts positioned beside each
    /// connected left Agent bar when a right-column Model node is focused.
    static func inlineAgentReadouts(
        for activeTarget: SankeyInteractionTarget?,
        layout: SankeyLayoutResult,
        minVerticalSpacing: CGFloat = 15,
        verticalPadding: CGFloat = 8
    ) -> [SankeyInlineAgentReadout] {
        guard case let .model(modelID) = activeTarget else { return [] }

        var rawItems: [RawInlineReadout] = []
        for geom in layout.agentNodes {
            guard let flow = layout.graph.flow(agentID: geom.node.id, modelID: modelID) else {
                continue
            }
            let text = formatFlowReadout(tokens: flow.tokens, share: flow.shareOfModel)
            let ribbonAnchorY = layout.ribbons
                .first { $0.flow.id == flow.id }
                .map { ($0.sourceTopY + $0.sourceBottomY) * 0.5 }
            let rawY = ribbonAnchorY ?? geom.barRect.midY
            let pillHalfInset: CGFloat = 7
            let clampedY: CGFloat = geom.barRect.height >= pillHalfInset * 2
                ? min(max(rawY, geom.barRect.minY + pillHalfInset), geom.barRect.maxY - pillHalfInset)
                : geom.barRect.midY
            rawItems.append(RawInlineReadout(
                agentID: geom.node.id,
                text: text,
                desiredY: clampedY,
                flow: flow
            ))
        }
        guard !rawItems.isEmpty else { return [] }

        let adjustedY = resolveVerticalCollisions(
            desiredY: rawItems.map(\.desiredY),
            minSpacing: minVerticalSpacing,
            minY: verticalPadding,
            maxY: max(verticalPadding, layout.height - verticalPadding)
        )

        return zip(rawItems, adjustedY).map { item, centerY in
            SankeyInlineAgentReadout(
                agentID: item.agentID,
                text: item.text,
                centerY: centerY,
                flow: item.flow
            )
        }
    }

    /// Builds the sorted counterpart breakdown list for a pinned Agent or Model with `>= 2` counterparts.
    /// Caps output to `maxRows` entries, collapsing extra items into a single `+N other` overflow row
    /// while preserving exact token conservation.
    static func counterpartBreakdown(
        for target: SankeyInteractionTarget?,
        in graph: SankeyGraph,
        maxRows: Int = defaultMaxCounterpartRows,
        chinese: Bool = prefersChinese
    ) -> [SankeyCounterpartRow] {
        guard let target else { return [] }
        switch target {
        case let .agent(agentID):
            return agentCounterpartRows(agentID: agentID, in: graph, maxRows: maxRows, chinese: chinese)
        case let .model(modelID):
            return modelCounterpartRows(modelID: modelID, in: graph, maxRows: maxRows, chinese: chinese)
        case .flow:
            return []
        }
    }

    private static func agentCounterpartRows(
        agentID: String,
        in graph: SankeyGraph,
        maxRows: Int,
        chinese: Bool
    ) -> [SankeyCounterpartRow] {
        guard let agentNode = graph.agent(id: agentID), agentNode.tokens > 0 else { return [] }
        let flows = graph.flows
            .filter { $0.agentID == agentID && $0.tokens > 0 }
            .sorted { lhs, rhs in
                let lhsTail = graph.model(id: lhs.modelID)?.isTail ?? false
                let rhsTail = graph.model(id: rhs.modelID)?.isTail ?? false
                if lhsTail != rhsTail { return !lhsTail }
                if lhs.tokens != rhs.tokens { return lhs.tokens > rhs.tokens }
                return lhs.modelID < rhs.modelID
            }
        return buildCounterpartRows(
            flows: flows,
            totalTokens: agentNode.tokens,
            maxRows: maxRows,
            chinese: chinese
        ) { flow in
            let modelNode = graph.model(id: flow.modelID)
            let weight = (modelNode?.isTail == true && (modelNode?.tailCount ?? 0) > 0)
                ? (modelNode?.tailCount ?? 1)
                : 1
            let row = SankeyCounterpartRow(
                id: flow.id,
                kind: .model(id: flow.modelID, isTail: modelNode?.isTail ?? false),
                label: modelNode?.label ?? flow.modelID,
                tokens: flow.tokens,
                share: flow.shareOfAgent,
                flow: flow
            )
            return (row, weight)
        }
    }

    private static func modelCounterpartRows(
        modelID: String,
        in graph: SankeyGraph,
        maxRows: Int,
        chinese: Bool
    ) -> [SankeyCounterpartRow] {
        guard let modelNode = graph.model(id: modelID), modelNode.tokens > 0 else { return [] }
        let flows = graph.flows
            .filter { $0.modelID == modelID && $0.tokens > 0 }
            .sorted { lhs, rhs in
                let lhsTail = graph.agent(id: lhs.agentID)?.isTail ?? false
                let rhsTail = graph.agent(id: rhs.agentID)?.isTail ?? false
                if lhsTail != rhsTail { return !lhsTail }
                if lhs.tokens != rhs.tokens { return lhs.tokens > rhs.tokens }
                return lhs.agentID < rhs.agentID
            }
        return buildCounterpartRows(
            flows: flows,
            totalTokens: modelNode.tokens,
            maxRows: maxRows,
            chinese: chinese
        ) { flow in
            let agentNode = graph.agent(id: flow.agentID)
            let weight = (agentNode?.isTail == true && (agentNode?.tailCount ?? 0) > 0)
                ? (agentNode?.tailCount ?? 1)
                : 1
            let row = SankeyCounterpartRow(
                id: flow.id,
                kind: .agent(id: flow.agentID, isTail: agentNode?.isTail ?? false),
                label: agentNode?.label ?? AgentNaming.displayName(for: flow.agentID),
                tokens: flow.tokens,
                share: flow.shareOfModel,
                flow: flow
            )
            return (row, weight)
        }
    }

    private static func buildCounterpartRows(
        flows: [SankeyFlow],
        totalTokens: Int,
        maxRows: Int,
        chinese: Bool,
        makeEntry: (SankeyFlow) -> (row: SankeyCounterpartRow, tailWeight: Int)
    ) -> [SankeyCounterpartRow] {
        guard flows.count >= 2 else { return [] }
        let safeMax = max(2, maxRows)
        if flows.count <= safeMax {
            return flows.map { makeEntry($0).row }
        }

        let visibleCount = safeMax - 1
        var rows = flows.prefix(visibleCount).map { makeEntry($0).row }
        let overflowFlows = flows.dropFirst(visibleCount)
        let overflowTokens = overflowFlows.reduce(0) { $0 + $1.tokens }
        let overflowCount = overflowFlows.reduce(0) { $0 + makeEntry($1).tailWeight }
        let overflowShare = totalTokens > 0 ? Double(overflowTokens) / Double(totalTokens) : 0
        let overflowLabel = chinese ? "+\(overflowCount) 其他" : "+\(overflowCount) other"
        rows.append(SankeyCounterpartRow(
            id: "__sankey_counterpart_overflow__",
            kind: .overflow(count: overflowCount),
            label: overflowLabel,
            tokens: overflowTokens,
            share: overflowShare,
            flow: nil
        ))
        return rows
    }

    private static func resolveVerticalCollisions(
        desiredY: [CGFloat],
        minSpacing: CGFloat,
        minY: CGFloat,
        maxY: CGFloat
    ) -> [CGFloat] {
        guard !desiredY.isEmpty else { return [] }
        var positions = desiredY.map { min(max($0, minY), maxY) }
        guard positions.count > 1 else { return positions }

        // Forward pass: push overlapping labels downward.
        for idx in 1 ..< positions.count {
            let floorY = positions[idx - 1] + minSpacing
            if positions[idx] < floorY {
                positions[idx] = floorY
            }
        }

        // Backward pass: if bottom overflowed maxY, pull labels upward while maintaining spacing.
        if let last = positions.last, last > maxY {
            positions[positions.count - 1] = maxY
            for idx in stride(from: positions.count - 2, through: 0, by: -1) {
                let ceilingY = positions[idx + 1] - minSpacing
                if positions[idx] > ceilingY {
                    positions[idx] = max(minY, ceilingY)
                }
            }
        }

        return positions
    }
}

extension SankeyFlowReadout {
    private struct RawInlineModelReadout {
        let modelID: String
        let text: String
        let desiredY: CGFloat
        let flow: SankeyFlow
    }

    /// Computes non-overlapping `<tokens> · <shareOfAgent>` inline readouts positioned beside each
    /// connected right Model bar when a left-column Agent node or single Flow is focused.
    static func inlineModelReadouts(
        for activeTarget: SankeyInteractionTarget?,
        layout: SankeyLayoutResult,
        minVerticalSpacing: CGFloat = 15,
        verticalPadding: CGFloat = 8
    ) -> [SankeyInlineModelReadout] {
        guard let activeTarget else { return [] }
        let matchedAgentID: String
        let restrictedModelID: String?
        switch activeTarget {
        case let .agent(agentID):
            matchedAgentID = agentID
            restrictedModelID = nil
        case let .flow(agentID, modelID):
            matchedAgentID = agentID
            restrictedModelID = modelID
        case .model:
            return []
        }

        var rawItems: [RawInlineModelReadout] = []
        for geom in layout.modelNodes {
            if let restrictedModelID, geom.node.id != restrictedModelID { continue }
            guard let flow = layout.graph.flow(agentID: matchedAgentID, modelID: geom.node.id) else {
                continue
            }
            let text = formatFlowReadout(tokens: flow.tokens, share: flow.shareOfAgent)
            let ribbonAnchorY = layout.ribbons
                .first { $0.flow.id == flow.id }
                .map { ($0.targetTopY + $0.targetBottomY) * 0.5 }
            let rawY = ribbonAnchorY ?? geom.barRect.midY
            let pillHalfInset: CGFloat = 7
            let clampedY: CGFloat = geom.barRect.height >= pillHalfInset * 2
                ? min(max(rawY, geom.barRect.minY + pillHalfInset), geom.barRect.maxY - pillHalfInset)
                : geom.barRect.midY
            rawItems.append(RawInlineModelReadout(
                modelID: geom.node.id,
                text: text,
                desiredY: clampedY,
                flow: flow
            ))
        }
        guard !rawItems.isEmpty else { return [] }

        let adjustedY = resolveVerticalCollisions(
            desiredY: rawItems.map(\.desiredY),
            minSpacing: minVerticalSpacing,
            minY: verticalPadding,
            maxY: max(verticalPadding, layout.height - verticalPadding)
        )

        return zip(rawItems, adjustedY).map { item, centerY in
            SankeyInlineModelReadout(
                modelID: item.modelID,
                text: item.text,
                centerY: centerY,
                flow: item.flow
            )
        }
    }
}
