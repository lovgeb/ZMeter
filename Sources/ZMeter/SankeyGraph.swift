import Foundation
import ZMeterCore

/// Token composition breakdown carried by Sankey nodes and flows.
struct SankeyTokenBreakdown: Equatable {
    let input: Int
    let output: Int
    let cacheRead: Int
    let cacheWrite: Int
    let reasoning: Int

    static let zero = SankeyTokenBreakdown(
        input: 0,
        output: 0,
        cacheRead: 0,
        cacheWrite: 0,
        reasoning: 0
    )

    init(input: Int, output: Int, cacheRead: Int, cacheWrite: Int = 0, reasoning: Int = 0) {
        self.input = max(0, input)
        self.output = max(0, output)
        self.cacheRead = max(0, cacheRead)
        self.cacheWrite = max(0, cacheWrite)
        self.reasoning = max(0, reasoning)
    }

    init(segment: ModelSegment) {
        self.init(
            input: segment.input,
            output: segment.output,
            cacheRead: segment.cacheRead,
            cacheWrite: segment.cacheWrite,
            reasoning: segment.reasoning
        )
    }

    func adding(_ other: SankeyTokenBreakdown) -> SankeyTokenBreakdown {
        SankeyTokenBreakdown(
            input: input.addingSaturating(other.input),
            output: output.addingSaturating(other.output),
            cacheRead: cacheRead.addingSaturating(other.cacheRead),
            cacheWrite: cacheWrite.addingSaturating(other.cacheWrite),
            reasoning: reasoning.addingSaturating(other.reasoning)
        )
    }
}

/// A left-column (agent) or right-column (model) node in the Sankey graph.
struct SankeyNode: Identifiable, Equatable {
    enum Side: Equatable {
        case agent
        case model
    }

    let id: String
    let side: Side
    let label: String
    let shortLabel: String
    let tokens: Int
    let share: Double
    let isTail: Bool
    let tailCount: Int
    let breakdown: SankeyTokenBreakdown
    let connectedIDs: [String]
}

/// A directed edge from a left agent node to a right model node.
struct SankeyFlow: Identifiable, Equatable {
    let id: String
    let agentID: String
    let modelID: String
    let tokens: Int
    let shareOfTotal: Double
    let shareOfAgent: Double
    let shareOfModel: Double
    let breakdown: SankeyTokenBreakdown

    static func makeID(agentID: String, modelID: String) -> String {
        "\(agentID)->\(modelID)"
    }
}

/// Complete bipartite Sankey graph with exact flow conservation.
struct SankeyGraph: Equatable {
    static let otherAgentID = "__sankey_other_agent__"
    static let otherModelID = "__sankey_other_model__"
    static let unattributedAgentID = "__sankey_unattributed_agent__"

    let agents: [SankeyNode]
    let models: [SankeyNode]
    let flows: [SankeyFlow]
    let totalTokens: Int
    let visibleAgentCount: Int
    let visibleModelCount: Int

    static let empty = SankeyGraph(
        agents: [],
        models: [],
        flows: [],
        totalTokens: 0,
        visibleAgentCount: 0,
        visibleModelCount: 0
    )

    var isEmpty: Bool {
        totalTokens <= 0 || flows.isEmpty || agents.isEmpty || models.isEmpty
    }

    func agent(id: String) -> SankeyNode? {
        agents.first { $0.id == id }
    }

    func model(id: String) -> SankeyNode? {
        models.first { $0.id == id }
    }

    func flow(agentID: String, modelID: String) -> SankeyFlow? {
        flows.first { $0.agentID == agentID && $0.modelID == modelID }
    }
}

/// Configuration for building a `SankeyGraph` from a `PeriodSnapshot`.
struct SankeyGraphBuildOptions {
    var maxAgents: Int = 6
    var maxModels: Int = 7
    var selectedAgentID: String?
    var chinese: Bool = prefersChinese
    var isAgentInstalled: (String) -> Bool = { _ in true }
}

/// Compact two-line display label (primary title + optional muted subtitle) for right-column model nodes.
struct SankeyModelLabel: Equatable {
    let primary: String
    let subtitle: String?

    static func forNode(_ node: SankeyNode) -> SankeyModelLabel {
        if node.isTail {
            let sub = node.tailCount > 0 ? "+\(node.tailCount)" : nil
            return SankeyModelLabel(primary: node.shortLabel, subtitle: sub)
        }
        return split(node.label)
    }

    static func split(_ rawModel: String) -> SankeyModelLabel {
        let trimmed = rawModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return SankeyModelLabel(primary: rawModel, subtitle: nil)
        }

        if let slashIdx = trimmed.firstIndex(of: "/") {
            let provider = String(trimmed[..<slashIdx])
            let remainder = String(trimmed[trimmed.index(after: slashIdx)...])
            if !provider.isEmpty, !remainder.isEmpty {
                let nested = splitUnprefixed(remainder)
                if nested.subtitle != nil {
                    return nested
                }
                return SankeyModelLabel(primary: nested.primary, subtitle: provider)
            }
        }
        return splitUnprefixed(trimmed)
    }

    private static func splitUnprefixed(_ name: String) -> SankeyModelLabel {
        if let colonIdx = name.lastIndex(of: ":") {
            let head = String(name[..<colonIdx])
            let tag = String(name[name.index(after: colonIdx)...])
            if !head.isEmpty, !tag.isEmpty {
                return SankeyModelLabel(primary: head, subtitle: tag)
            }
        }

        let parts = name.split(separator: "-", omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 2 else {
            return SankeyModelLabel(primary: name, subtitle: nil)
        }
        if parts.count == 2 {
            if name.count <= 10 {
                return SankeyModelLabel(primary: name, subtitle: nil)
            }
            return SankeyModelLabel(primary: parts[0], subtitle: parts[1])
        }

        let splitIdx = hyphenSplitIndex(for: parts)
        let primary = parts[..<splitIdx].joined(separator: "-")
        let subtitle = parts[splitIdx...].joined(separator: "-")
        return SankeyModelLabel(primary: primary, subtitle: subtitle.isEmpty ? nil : subtitle)
    }

    private static func hyphenSplitIndex(for parts: [String]) -> Int {
        guard let digitIdx = parts.indices.dropFirst().first(where: { parts[$0].first?.isNumber == true }) else {
            return 2
        }
        if digitIdx >= 2 {
            return digitIdx
        }
        if parts.count >= 4,
           parts[1].allSatisfy(\.isNumber),
           parts[2].allSatisfy(\.isNumber)
        {
            return 3
        }
        return 2
    }
}
