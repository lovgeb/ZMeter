import Foundation
import ZMeterCore

extension SankeySelectionState {
    func validAnchorNode(in graph: SankeyGraph) -> SankeyInteractionTarget? {
        guard let anchorNode, isValid(anchorNode, in: graph) else { return nil }
        switch anchorNode {
        case .agent, .model:
            return anchorNode
        case .flow:
            return nil
        }
    }

    /// Coordinates tapping a flow ribbon or counterpart row, keeping `anchorNode`
    /// pinned to the parent agent or model when the flow belongs to it.
    mutating func tapFlow(_ flow: SankeyFlow, currentSelectedAgentID: String?) -> String? {
        let target = SankeyInteractionTarget.flow(agentID: flow.agentID, modelID: flow.modelID)
        if pinned == target {
            return unpinActiveFlow(currentSelectedAgentID: currentSelectedAgentID)
        }
        if let parent = activeParentNode(currentSelectedAgentID: currentSelectedAgentID),
           parentMatchesFlow(parent, flow: flow)
        {
            anchorNode = parent
            pinned = target
            if case let .agent(agentID) = parent, currentSelectedAgentID == agentID {
                return currentSelectedAgentID
            }
            return nil
        }
        anchorNode = nil
        pinned = target
        return nil
    }

    mutating func unpinActiveFlow(currentSelectedAgentID: String?) -> String? {
        let restoredAnchor = anchorNode
        anchorNode = nil
        guard let restoredAnchor else {
            pinned = nil
            return currentSelectedAgentID
        }
        switch restoredAnchor {
        case let .agent(agentID):
            if currentSelectedAgentID == agentID {
                pinned = nil
                return agentID
            }
            pinned = .agent(agentID)
            return nil
        case let .model(modelID):
            pinned = .model(modelID)
            return nil
        case .flow:
            pinned = nil
            return nil
        }
    }

    func activeParentNode(currentSelectedAgentID: String?) -> SankeyInteractionTarget? {
        if let anchorNode {
            return anchorNode
        }
        if let pinned {
            switch pinned {
            case .agent, .model:
                return pinned
            case .flow:
                return nil
            }
        }
        if let currentSelectedAgentID {
            return .agent(currentSelectedAgentID)
        }
        return nil
    }

    func parentMatchesFlow(_ parent: SankeyInteractionTarget, flow: SankeyFlow) -> Bool {
        switch parent {
        case let .agent(agentID):
            agentID == flow.agentID
        case let .model(modelID):
            modelID == flow.modelID
        case .flow:
            false
        }
    }
}

extension SankeyAccessibility {
    static func counterpartRowDescriptor(
        row: SankeyCounterpartRow,
        isSelected: Bool,
        chinese: Bool = prefersChinese
    ) -> SankeyAccessibilityDescriptor {
        let share = SankeyFlowReadout.formatShare(row.share)
        let value = "\(Fmt.tokens(row.tokens)) \(L("tok", chinese: chinese)), \(share)"
        let hint = L(isSelected ? "Return to pinned node" : "Pin flow details", chinese: chinese)
        return SankeyAccessibilityDescriptor(label: row.label, value: value, hint: hint)
    }

    static func overflowRowDescriptor(
        row: SankeyCounterpartRow,
        chinese: Bool = prefersChinese
    ) -> SankeyAccessibilityDescriptor {
        let share = SankeyFlowReadout.formatShare(row.share)
        let value = "\(Fmt.tokens(row.tokens)) \(L("tok", chinese: chinese)), \(share)"
        return SankeyAccessibilityDescriptor(label: row.label, value: value, hint: "")
    }
}
