import Foundation
import SwiftUI
import ZMeterCore

/// Interactive target types supported by the Sankey usage flow diagram.
enum SankeyInteractionTarget: Equatable, Hashable {
    case agent(String)
    case model(String)
    case flow(agentID: String, modelID: String)
}

/// Manages transient hover and persistent pin state for the Sankey diagram,
/// coordinating with the dashboard's `selectedModelAgent` and `previewHoveredTimeModel`.
struct SankeySelectionState: Equatable {
    var hovered: SankeyInteractionTarget?
    var pinned: SankeyInteractionTarget?

    func activeTarget(
        in graph: SankeyGraph,
        selectedAgentID: String?,
        previewHoveredModelID: String?
    ) -> SankeyInteractionTarget? {
        if let hovered, isValid(hovered, in: graph) {
            return hovered
        }
        if let previewHoveredModelID, graph.model(id: previewHoveredModelID) != nil {
            return .model(previewHoveredModelID)
        }
        if let pinned, isValid(pinned, in: graph) {
            return pinned
        }
        if let selectedAgentID, graph.agent(id: selectedAgentID) != nil {
            return .agent(selectedAgentID)
        }
        return nil
    }

    func isShowingPinned(
        displayed: SankeyInteractionTarget?,
        selectedAgentID: String?
    ) -> Bool {
        guard let displayed else { return false }
        if displayed == pinned { return true }
        if case let .agent(agentID) = displayed, agentID == selectedAgentID {
            return true
        }
        return false
    }

    /// Returns the persistently pinned/selected node (`.agent` or `.model`) so the
    /// counterpart breakdown list only opens on explicit click/pin and never jitters on hover.
    func pinnedNodeTarget(
        in graph: SankeyGraph,
        selectedAgentID: String?
    ) -> SankeyInteractionTarget? {
        if let pinned, isValid(pinned, in: graph) {
            switch pinned {
            case .agent, .model:
                return pinned
            case .flow:
                return nil
            }
        }
        if let selectedAgentID, graph.agent(id: selectedAgentID) != nil {
            return .agent(selectedAgentID)
        }
        return nil
    }

    func isValid(_ target: SankeyInteractionTarget, in graph: SankeyGraph) -> Bool {
        switch target {
        case let .agent(agentID):
            graph.agent(id: agentID) != nil
        case let .model(modelID):
            graph.model(id: modelID) != nil
        case let .flow(agentID, modelID):
            graph.flow(agentID: agentID, modelID: modelID) != nil
        }
    }

    mutating func hover(_ target: SankeyInteractionTarget?) {
        hovered = target
    }

    mutating func endHover(_ target: SankeyInteractionTarget) {
        if hovered == target {
            hovered = nil
        }
    }

    mutating func togglePin(_ target: SankeyInteractionTarget) {
        if pinned == target {
            pinned = nil
        } else {
            pinned = target
        }
    }

    /// Coordinates tapping an agent node with `selectedAgentID` so `pinned` and
    /// `selectedAgentID` never compete. Returns the next `selectedAgentID`.
    mutating func tapAgent(_ node: SankeyNode, currentSelectedAgentID: String?) -> String? {
        if node.isTail {
            togglePin(.agent(node.id))
            return nil
        }
        if pinned != nil {
            pinned = nil
            return node.id
        }
        return currentSelectedAgentID == node.id ? nil : node.id
    }

    /// Coordinates tapping a model node, clearing `selectedAgentID` when pinning a model.
    mutating func tapModel(_ node: SankeyNode, currentSelectedAgentID: String?) -> String? {
        let target = SankeyInteractionTarget.model(node.id)
        if pinned == target {
            pinned = nil
            return currentSelectedAgentID
        }
        pinned = target
        return nil
    }

    /// Coordinates tapping a flow ribbon, clearing `selectedAgentID` when pinning a flow.
    mutating func tapFlow(_ flow: SankeyFlow, currentSelectedAgentID: String?) -> String? {
        let target = SankeyInteractionTarget.flow(agentID: flow.agentID, modelID: flow.modelID)
        if pinned == target {
            pinned = nil
            return currentSelectedAgentID
        }
        pinned = target
        return nil
    }

    mutating func unpin() {
        pinned = nil
    }

    mutating func clear() {
        hovered = nil
        pinned = nil
    }

    static func isAgentDirectlyFocused(_ agentID: String, activeTarget: SankeyInteractionTarget?) -> Bool {
        if case let .agent(targetAgentID) = activeTarget {
            return agentID == targetAgentID
        }
        return false
    }

    static func isModelDirectlyFocused(_ modelID: String, activeTarget: SankeyInteractionTarget?) -> Bool {
        if case let .model(targetModelID) = activeTarget {
            return modelID == targetModelID
        }
        return false
    }

    static func isAgentHighlighted(
        _ agentID: String,
        activeTarget: SankeyInteractionTarget?,
        graph: SankeyGraph
    ) -> Bool {
        guard let activeTarget else { return true }
        switch activeTarget {
        case let .agent(targetAgentID):
            return agentID == targetAgentID
        case let .model(targetModelID):
            return graph.flows.contains { $0.agentID == agentID && $0.modelID == targetModelID }
        case let .flow(targetAgentID, _):
            return agentID == targetAgentID
        }
    }

    static func isModelHighlighted(
        _ modelID: String,
        activeTarget: SankeyInteractionTarget?,
        graph: SankeyGraph
    ) -> Bool {
        guard let activeTarget else { return true }
        switch activeTarget {
        case let .agent(targetAgentID):
            return graph.flows.contains { $0.agentID == targetAgentID && $0.modelID == modelID }
        case let .model(targetModelID):
            return modelID == targetModelID
        case let .flow(_, targetModelID):
            return modelID == targetModelID
        }
    }

    static func isFlowHighlighted(
        _ flow: SankeyFlow,
        activeTarget: SankeyInteractionTarget?
    ) -> Bool {
        guard let activeTarget else { return true }
        switch activeTarget {
        case let .agent(targetAgentID):
            return flow.agentID == targetAgentID
        case let .model(targetModelID):
            return flow.modelID == targetModelID
        case let .flow(targetAgentID, targetModelID):
            return flow.agentID == targetAgentID && flow.modelID == targetModelID
        }
    }
}

/// Complete VoiceOver accessibility payload for Sankey nodes and flows.
struct SankeyAccessibilityDescriptor: Equatable {
    let label: String
    let value: String
    let hint: String
}

enum SankeyAccessibility {
    static func agentDescriptor(
        node: SankeyNode,
        totalTokens: Int,
        isSelected: Bool,
        chinese: Bool = prefersChinese
    ) -> SankeyAccessibilityDescriptor {
        let share = shareText(node.tokens, of: totalTokens)
        let value = "\(Fmt.tokens(node.tokens)) \(L("tok", chinese: chinese)), \(share)"
        let hint: String = if node.isTail {
            L(isSelected ? "Unpin flow details" : "Pin flow details", chinese: chinese)
        } else {
            L(isSelected ? "Clear agent filter" : "Filter by agent", chinese: chinese)
        }
        return SankeyAccessibilityDescriptor(label: node.label, value: value, hint: hint)
    }

    static func modelDescriptor(
        node: SankeyNode,
        totalTokens: Int,
        isPinned: Bool,
        chinese: Bool = prefersChinese
    ) -> SankeyAccessibilityDescriptor {
        let share = shareText(node.tokens, of: totalTokens)
        let value = "\(Fmt.tokens(node.tokens)) \(L("tok", chinese: chinese)), \(share)"
        let hint = L(isPinned ? "Unpin token breakdown" : "Pin token breakdown", chinese: chinese)
        return SankeyAccessibilityDescriptor(label: node.label, value: value, hint: hint)
    }

    static func flowDescriptor(
        flow: SankeyFlow,
        graph: SankeyGraph,
        isPinned: Bool,
        chinese: Bool = prefersChinese
    ) -> SankeyAccessibilityDescriptor {
        let agentName = graph.agent(id: flow.agentID)?.label ?? AgentNaming.displayName(for: flow.agentID)
        let modelName = graph.model(id: flow.modelID)?.label ?? flow.modelID
        let share = shareText(flow.tokens, of: graph.totalTokens)
        let label = "\(agentName) → \(modelName)"
        let value = "\(Fmt.tokens(flow.tokens)) \(L("tok", chinese: chinese)), \(share)"
        let hint = L(isPinned ? "Unpin flow details" : "Pin flow details", chinese: chinese)
        return SankeyAccessibilityDescriptor(label: label, value: value, hint: hint)
    }

    private static func shareText(_ part: Int, of total: Int) -> String {
        guard total > 0, part > 0 else { return "0%" }
        let pct = Double(part) / Double(total) * 100
        return pct < 1 ? "<1%" : "\(Int(pct.rounded()))%"
    }
}

/// Cache key for memoized Sankey graph, layout geometry, and color assignments.
struct SankeyFlowCacheKey: Equatable {
    let snapshotGeneratedAt: Date
    let period: TimePeriod
    let offset: Int
    let selectedAgentID: String?
    let visibleAgentIDs: [String]
    let prefersChinese: Bool
    let widthTenths: Int
}

struct MemoizedSankeyFlow {
    let graph: SankeyGraph
    let layout: SankeyLayoutResult
    let modelColors: [String: Color]
}

struct SankeyFlowCacheRequest {
    let snapshotGeneratedAt: Date
    let period: PeriodSnapshot
    let selectedAgentID: String?
    let visibleAgentIDs: [String]
    let width: CGFloat
    let chinese: Bool
    let isAgentInstalled: (String) -> Bool
}

/// Reference-type cache owned by `UsageFlowCardView` via `@StateObject`.
/// Holds no `@Published` properties so pointer hover transitions never recompute layout.
final class SankeyFlowCache: ObservableObject {
    private let colorAssigner: ([String]) -> [String: Color]
    private(set) var cachedKey: SankeyFlowCacheKey?
    private(set) var cachedResult: MemoizedSankeyFlow?
    private(set) var recomputationCount: Int = 0

    init(colorAssigner: @escaping ([String]) -> [String: Color] = ModelColor.assign) {
        self.colorAssigner = colorAssigner
    }

    func resolve(_ request: SankeyFlowCacheRequest) -> MemoizedSankeyFlow {
        let key = SankeyFlowCacheKey(
            snapshotGeneratedAt: request.snapshotGeneratedAt,
            period: request.period.period,
            offset: request.period.offset,
            selectedAgentID: request.selectedAgentID,
            visibleAgentIDs: request.visibleAgentIDs,
            prefersChinese: request.chinese,
            widthTenths: Int((request.width * 10).rounded())
        )
        if cachedKey == key, let cachedResult {
            return cachedResult
        }

        recomputationCount += 1
        let options = SankeyGraphBuildOptions(
            selectedAgentID: request.selectedAgentID,
            chinese: request.chinese,
            isAgentInstalled: request.isAgentInstalled
        )
        let graph = SankeyGraphBuilder.build(period: request.period, options: options)
        let layout = SankeyLayout.compute(graph: graph, width: request.width)
        let rankedModelIDs = graph.models
            .filter { !$0.isTail }
            .sorted { $0.tokens > $1.tokens }
            .map(\.id)
        let modelColors = colorAssigner(rankedModelIDs)

        let result = MemoizedSankeyFlow(graph: graph, layout: layout, modelColors: modelColors)
        cachedKey = key
        cachedResult = result
        return result
    }
}
