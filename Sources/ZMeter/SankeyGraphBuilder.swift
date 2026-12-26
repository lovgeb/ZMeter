import Foundation
import ZMeterCore

private struct RawFlowEdge {
    let agentID: String
    let modelID: String
    var tokens: Int
    var breakdown: SankeyTokenBreakdown
}

private struct RawExtraction {
    let edges: [RawFlowEdge]
    let agentTotals: [String: Int]
    let modelTotals: [String: Int]
    let visibleAgentCount: Int
    let visibleModelCount: Int
}

private struct NodeBuildContext {
    let side: SankeyNode.Side
    let edges: [RawFlowEdge]
    let totalTokens: Int
    let tailCount: Int
    let chinese: Bool
}

/// Pure deterministic builder that converts `PeriodSnapshot` bipartite data into a `SankeyGraph`.
enum SankeyGraphBuilder {
    /// Resolves whether `selectedAgentID` is active in `period` using the same
    /// installed-agent filtering and fallback rules as `build(period:options:)`.
    static func resolveActiveAgent(
        selectedAgentID: String?,
        period: PeriodSnapshot,
        isAgentInstalled: (String) -> Bool = { _ in true }
    ) -> String? {
        guard let selectedAgentID, isAgentInstalled(selectedAgentID) else { return nil }
        let hasBipartiteEdges = period.modelsByAgent.contains { agentID, segments in
            isAgentInstalled(agentID) && segments.contains { $0.tokens > 0 }
        }
        if hasBipartiteEdges {
            let hasAgentSegments = period.modelsByAgent[selectedAgentID]?.contains { $0.tokens > 0 } ?? false
            return hasAgentSegments ? selectedAgentID : nil
        }
        if period.modelTotals.contains(where: { $0.tokens > 0 }) {
            return nil
        }
        let hasFallbackAgent = period.agentTotals.contains { $0.model == selectedAgentID && $0.tokens > 0 }
        return hasFallbackAgent ? selectedAgentID : nil
    }

    static func build(
        period: PeriodSnapshot,
        options: SankeyGraphBuildOptions = SankeyGraphBuildOptions()
    ) -> SankeyGraph {
        let extraction = extractRawEdges(period: period, isAgentInstalled: options.isAgentInstalled)
        guard !extraction.edges.isEmpty else { return .empty }

        let agentBuckets = bucketIDs(
            totals: extraction.agentTotals,
            maxVisible: max(2, options.maxAgents),
            promotedID: options.selectedAgentID,
            tailID: SankeyGraph.otherAgentID
        )
        let modelBuckets = bucketIDs(
            totals: extraction.modelTotals,
            maxVisible: max(2, options.maxModels),
            promotedID: nil,
            tailID: SankeyGraph.otherModelID
        )

        let merged = aggregateEdges(extraction.edges, agentMap: agentBuckets.mapping, modelMap: modelBuckets.mapping)
        let total = merged.reduce(0) { $0.addingSaturating($1.tokens) }
        guard total > 0 else { return .empty }

        let orderedAgents = orderAgentIDs(edges: merged)
        let orderedModels = orderModelIDsByBarycenter(edges: merged, orderedAgentIDs: orderedAgents)
        let agentCtx = NodeBuildContext(
            side: .agent, edges: merged, totalTokens: total, tailCount: agentBuckets.tailCount, chinese: options.chinese
        )
        let modelCtx = NodeBuildContext(
            side: .model, edges: merged, totalTokens: total, tailCount: modelBuckets.tailCount, chinese: options.chinese
        )
        return SankeyGraph(
            agents: buildNodes(orderedIDs: orderedAgents, context: agentCtx),
            models: buildNodes(orderedIDs: orderedModels, context: modelCtx),
            flows: buildFlows(
                edges: merged,
                orderedAgentIDs: orderedAgents,
                orderedModelIDs: orderedModels,
                totalTokens: total
            ),
            totalTokens: total,
            visibleAgentCount: extraction.visibleAgentCount,
            visibleModelCount: extraction.visibleModelCount
        )
    }

    private static func extractRawEdges(
        period: PeriodSnapshot,
        isAgentInstalled: (String) -> Bool
    ) -> RawExtraction {
        var edges: [RawFlowEdge] = []
        var agentTotals: [String: Int] = [:]
        var modelTotals: [String: Int] = [:]

        for (agentID, segments) in period.modelsByAgent where isAgentInstalled(agentID) {
            for seg in segments where seg.tokens > 0 {
                edges.append(RawFlowEdge(
                    agentID: agentID,
                    modelID: seg.model,
                    tokens: seg.tokens,
                    breakdown: SankeyTokenBreakdown(segment: seg)
                ))
                agentTotals[agentID, default: 0] = agentTotals[agentID, default: 0].addingSaturating(seg.tokens)
                modelTotals[seg.model, default: 0] = modelTotals[seg.model, default: 0].addingSaturating(seg.tokens)
            }
        }
        if !edges.isEmpty {
            return RawExtraction(
                edges: edges,
                agentTotals: agentTotals,
                modelTotals: modelTotals,
                visibleAgentCount: agentTotals.count,
                visibleModelCount: modelTotals.count
            )
        }
        return extractModelOnlyFallback(period: period)
            ?? extractAgentOnlyFallback(period: period, isAgentInstalled: isAgentInstalled)
            ?? RawExtraction(edges: [], agentTotals: [:], modelTotals: [:], visibleAgentCount: 0, visibleModelCount: 0)
    }

    private static func extractModelOnlyFallback(period: PeriodSnapshot) -> RawExtraction? {
        let positiveModels = period.modelTotals.filter { $0.tokens > 0 }
        guard !positiveModels.isEmpty else { return nil }
        var edges: [RawFlowEdge] = []
        var modelTotals: [String: Int] = [:]
        var total = 0
        for seg in positiveModels {
            edges.append(RawFlowEdge(
                agentID: SankeyGraph.unattributedAgentID,
                modelID: seg.model,
                tokens: seg.tokens,
                breakdown: SankeyTokenBreakdown(segment: seg)
            ))
            modelTotals[seg.model, default: 0] = modelTotals[seg.model, default: 0].addingSaturating(seg.tokens)
            total = total.addingSaturating(seg.tokens)
        }
        return RawExtraction(
            edges: edges,
            agentTotals: [SankeyGraph.unattributedAgentID: total],
            modelTotals: modelTotals,
            visibleAgentCount: 0,
            visibleModelCount: modelTotals.count
        )
    }

    private static func extractAgentOnlyFallback(
        period: PeriodSnapshot,
        isAgentInstalled: (String) -> Bool
    ) -> RawExtraction? {
        let positiveAgents = period.agentTotals.filter { $0.tokens > 0 && isAgentInstalled($0.model) }
        guard !positiveAgents.isEmpty else { return nil }
        var edges: [RawFlowEdge] = []
        var agentTotals: [String: Int] = [:]
        var total = 0
        for seg in positiveAgents {
            edges.append(RawFlowEdge(
                agentID: seg.model,
                modelID: SankeyGraph.otherModelID,
                tokens: seg.tokens,
                breakdown: SankeyTokenBreakdown(segment: seg)
            ))
            agentTotals[seg.model, default: 0] = agentTotals[seg.model, default: 0].addingSaturating(seg.tokens)
            total = total.addingSaturating(seg.tokens)
        }
        return RawExtraction(
            edges: edges,
            agentTotals: agentTotals,
            modelTotals: [SankeyGraph.otherModelID: total],
            visibleAgentCount: agentTotals.count,
            visibleModelCount: 0
        )
    }

    private static func bucketIDs(
        totals: [String: Int],
        maxVisible: Int,
        promotedID: String?,
        tailID: String
    ) -> (mapping: [String: String], tailCount: Int) {
        let sorted = totals.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            return lhs.key < rhs.key
        }
        if sorted.count <= maxVisible {
            var direct: [String: String] = [:]
            for entry in sorted {
                direct[entry.key] = entry.key
            }
            return (direct, 0)
        }

        let namedLimit = max(1, maxVisible - 1)
        var keptIDs = Array(sorted.prefix(namedLimit).map(\.key))
        if let promotedID, totals[promotedID] != nil, !keptIDs.contains(promotedID) {
            if keptIDs.count >= namedLimit, !keptIDs.isEmpty {
                keptIDs[keptIDs.count - 1] = promotedID
            } else {
                keptIDs.append(promotedID)
            }
        }
        let keptSet = Set(keptIDs)

        var mapping: [String: String] = [:]
        var tailCount = 0
        for entry in sorted {
            if keptSet.contains(entry.key) {
                mapping[entry.key] = entry.key
            } else {
                mapping[entry.key] = tailID
                tailCount += 1
            }
        }
        return (mapping, tailCount)
    }

    private static func aggregateEdges(
        _ edges: [RawFlowEdge],
        agentMap: [String: String],
        modelMap: [String: String]
    ) -> [RawFlowEdge] {
        var byPair: [String: RawFlowEdge] = [:]
        for edge in edges {
            let mappedAgent = agentMap[edge.agentID] ?? edge.agentID
            let mappedModel = modelMap[edge.modelID] ?? edge.modelID
            let pairKey = SankeyFlow.makeID(agentID: mappedAgent, modelID: mappedModel)
            if var existing = byPair[pairKey] {
                existing.tokens = existing.tokens.addingSaturating(edge.tokens)
                existing.breakdown = existing.breakdown.adding(edge.breakdown)
                byPair[pairKey] = existing
            } else {
                byPair[pairKey] = RawFlowEdge(
                    agentID: mappedAgent,
                    modelID: mappedModel,
                    tokens: edge.tokens,
                    breakdown: edge.breakdown
                )
            }
        }
        return Array(byPair.values)
    }
}

extension SankeyGraphBuilder {
    private static func orderAgentIDs(edges: [RawFlowEdge]) -> [String] {
        var totals: [String: Int] = [:]
        for edge in edges {
            totals[edge.agentID, default: 0] = totals[edge.agentID, default: 0].addingSaturating(edge.tokens)
        }
        return totals.keys.sorted { lhs, rhs in
            let lhsTail = lhs == SankeyGraph.otherAgentID || lhs == SankeyGraph.unattributedAgentID
            let rhsTail = rhs == SankeyGraph.otherAgentID || rhs == SankeyGraph.unattributedAgentID
            if lhsTail != rhsTail { return !lhsTail }
            let lhsTokens = totals[lhs, default: 0]
            let rhsTokens = totals[rhs, default: 0]
            if lhsTokens != rhsTokens { return lhsTokens > rhsTokens }
            return lhs < rhs
        }
    }

    private static func orderModelIDsByBarycenter(
        edges: [RawFlowEdge],
        orderedAgentIDs: [String]
    ) -> [String] {
        var agentRank: [String: Double] = [:]
        for (idx, agentID) in orderedAgentIDs.enumerated() {
            agentRank[agentID] = Double(idx)
        }
        var weightedSum: [String: Double] = [:]
        var totals: [String: Int] = [:]
        for edge in edges {
            totals[edge.modelID, default: 0] = totals[edge.modelID, default: 0].addingSaturating(edge.tokens)
            weightedSum[edge.modelID, default: 0] += Double(edge.tokens) * (agentRank[edge.agentID] ?? 0)
        }
        return totals.keys.sorted { lhs, rhs in
            let lhsTail = lhs == SankeyGraph.otherModelID
            let rhsTail = rhs == SankeyGraph.otherModelID
            if lhsTail != rhsTail { return !lhsTail }
            let lhsTotal = totals[lhs, default: 0]
            let rhsTotal = totals[rhs, default: 0]
            let lhsBary = lhsTotal > 0 ? weightedSum[lhs, default: 0] / Double(lhsTotal) : 0
            let rhsBary = rhsTotal > 0 ? weightedSum[rhs, default: 0] / Double(rhsTotal) : 0
            if abs(lhsBary - rhsBary) > 0.0001 { return lhsBary < rhsBary }
            if lhsTotal != rhsTotal { return lhsTotal > rhsTotal }
            return lhs < rhs
        }
    }

    private static func buildNodes(
        orderedIDs: [String],
        context: NodeBuildContext
    ) -> [SankeyNode] {
        orderedIDs.map { nodeID in
            let matching = context.edges.filter {
                context.side == .agent ? $0.agentID == nodeID : $0.modelID == nodeID
            }
            let tokens = matching.reduce(0) { $0.addingSaturating($1.tokens) }
            let breakdown = matching.reduce(SankeyTokenBreakdown.zero) { $0.adding($1.breakdown) }
            let connected = matching
                .sorted { $0.tokens > $1.tokens }
                .map { context.side == .agent ? $0.modelID : $0.agentID }
            let isTail = nodeID == SankeyGraph.otherAgentID
                || nodeID == SankeyGraph.otherModelID
                || nodeID == SankeyGraph.unattributedAgentID
            let (label, shortLabel) = nodeLabels(
                nodeID: nodeID,
                side: context.side,
                tailCount: isTail ? context.tailCount : 0,
                chinese: context.chinese
            )
            return SankeyNode(
                id: nodeID,
                side: context.side,
                label: label,
                shortLabel: shortLabel,
                tokens: tokens,
                share: context.totalTokens > 0 ? Double(tokens) / Double(context.totalTokens) : 0,
                isTail: isTail,
                tailCount: isTail ? context.tailCount : 0,
                breakdown: breakdown,
                connectedIDs: connected
            )
        }
    }

    private static func nodeLabels(
        nodeID: String,
        side: SankeyNode.Side,
        tailCount: Int,
        chinese: Bool
    ) -> (String, String) {
        if nodeID == SankeyGraph.unattributedAgentID {
            let text = L("Unattributed", chinese: chinese)
            return (text, text)
        }
        if nodeID == SankeyGraph.otherAgentID || nodeID == SankeyGraph.otherModelID {
            let base = L("Other", chinese: chinese)
            let full = tailCount > 0 ? "\(base) (+\(tailCount))" : base
            return (full, base)
        }
        if side == .agent {
            return (AgentNaming.displayName(for: nodeID), AgentNaming.shortName(for: nodeID))
        }
        return (nodeID, nodeID)
    }

    private static func buildFlows(
        edges: [RawFlowEdge],
        orderedAgentIDs: [String],
        orderedModelIDs: [String],
        totalTokens: Int
    ) -> [SankeyFlow] {
        var agentRank: [String: Int] = [:]
        for (idx, agentID) in orderedAgentIDs.enumerated() {
            agentRank[agentID] = idx
        }
        var modelRank: [String: Int] = [:]
        for (idx, modelID) in orderedModelIDs.enumerated() {
            modelRank[modelID] = idx
        }
        var agentTotals: [String: Int] = [:]
        var modelTotals: [String: Int] = [:]
        for edge in edges {
            agentTotals[edge.agentID, default: 0] = agentTotals[edge.agentID, default: 0].addingSaturating(edge.tokens)
            modelTotals[edge.modelID, default: 0] = modelTotals[edge.modelID, default: 0].addingSaturating(edge.tokens)
        }
        let sorted = edges.sorted { lhs, rhs in
            let lhsAgent = agentRank[lhs.agentID, default: 0]
            let rhsAgent = agentRank[rhs.agentID, default: 0]
            if lhsAgent != rhsAgent { return lhsAgent < rhsAgent }
            return modelRank[lhs.modelID, default: 0] < modelRank[rhs.modelID, default: 0]
        }
        return sorted.map { edge in
            SankeyFlow(
                id: SankeyFlow.makeID(agentID: edge.agentID, modelID: edge.modelID),
                agentID: edge.agentID,
                modelID: edge.modelID,
                tokens: edge.tokens,
                shareOfTotal: totalTokens > 0 ? Double(edge.tokens) / Double(totalTokens) : 0,
                shareOfAgent: Double(edge.tokens) / Double(max(1, agentTotals[edge.agentID, default: 1])),
                shareOfModel: Double(edge.tokens) / Double(max(1, modelTotals[edge.modelID, default: 1])),
                breakdown: edge.breakdown
            )
        }
    }
}
