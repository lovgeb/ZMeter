import Foundation
import XCTest
@testable import ZMeter
import ZMeterCore

extension SankeyUsageFlowTests {
    func testSingleSidedFallbackRespectsInstalledAgentFilterAndPrecedence() {
        let agentFallbackPeriod = makePeriod(agentTotals: [
            makeSegment("claude", tokens: 350),
            makeSegment("codex", tokens: 200),
            makeSegment("gemini", tokens: 0)
        ])
        let filteredGraph = SankeyGraphBuilder.build(
            period: agentFallbackPeriod,
            options: SankeyGraphBuildOptions(chinese: false, isAgentInstalled: { $0 == "claude" })
        )
        XCTAssertEqual(filteredGraph.agents.map(\.id), ["claude"])
        XCTAssertEqual(filteredGraph.models.map(\.id), [SankeyGraph.otherModelID])
        XCTAssertEqual(filteredGraph.totalTokens, 350)
        XCTAssertEqual(filteredGraph.visibleAgentCount, 1)
        XCTAssertEqual(filteredGraph.visibleModelCount, 0)

        let noneInstalledGraph = SankeyGraphBuilder.build(
            period: agentFallbackPeriod,
            options: SankeyGraphBuildOptions(chinese: false, isAgentInstalled: { _ in false })
        )
        XCTAssertTrue(noneInstalledGraph.isEmpty)

        // Model-only fallback takes precedence over agent-only fallback and ignores isAgentInstalled.
        let bothFallbackPeriod = makePeriod(
            modelTotals: [makeSegment("gpt-5", tokens: 400)],
            agentTotals: [makeSegment("claude", tokens: 350)]
        )
        let modelPrecedenceGraph = SankeyGraphBuilder.build(
            period: bothFallbackPeriod,
            options: SankeyGraphBuildOptions(chinese: false, isAgentInstalled: { _ in false })
        )
        XCTAssertEqual(modelPrecedenceGraph.agents.map(\.id), [SankeyGraph.unattributedAgentID])
        XCTAssertEqual(modelPrecedenceGraph.models.map(\.id), ["gpt-5"])
        XCTAssertEqual(modelPrecedenceGraph.totalTokens, 400)
        XCTAssertEqual(modelPrecedenceGraph.visibleAgentCount, 0)
        XCTAssertEqual(modelPrecedenceGraph.visibleModelCount, 1)
    }

    func testCounterpartBreakdownEqualTokenTieBreaking() {
        // Equal-token ties must break deterministically by ascending counterpart ID on both sides.
        let tiePeriod = makePeriod(modelsByAgent: [
            "codex": [makeSegment("m-shared", tokens: 200)],
            "gemini": [makeSegment("m-shared", tokens: 200)],
            "claude": [
                makeSegment("m-zeta", tokens: 200),
                makeSegment("m-alpha", tokens: 200),
                makeSegment("m-shared", tokens: 200)
            ]
        ])
        let tieGraph = SankeyGraphBuilder.build(period: tiePeriod, options: SankeyGraphBuildOptions(chinese: false))

        let agentTieRows = SankeyFlowReadout.counterpartBreakdown(for: .agent("claude"), in: tieGraph, chinese: false)
        XCTAssertEqual(agentTieRows.map(\.label), ["m-alpha", "m-shared", "m-zeta"])

        let modelTieRows = SankeyFlowReadout.counterpartBreakdown(for: .model("m-shared"), in: tieGraph, chinese: false)
        XCTAssertEqual(
            modelTieRows.map(\.kind),
            [
                .agent(id: "claude", isTail: false),
                .agent(id: "codex", isTail: false),
                .agent(id: "gemini", isTail: false)
            ]
        )
    }

    func testCounterpartBreakdownModelTailWeighting() {
        // Real agents must sort before the synthetic other-agent tail bucket on `.model` targets,
        // even when the aggregated tail bucket has more tokens than a visible agent, and tailCount
        // must merge into the overflow count.
        let tailPeriod = makePeriod(modelsByAgent: [
            "agent-1": [makeSegment("shared-model", tokens: 500)],
            "agent-2": [makeSegment("shared-model", tokens: 400)],
            "agent-3": [makeSegment("shared-model", tokens: 300)],
            "agent-4": [makeSegment("shared-model", tokens: 200)],
            "agent-5": [makeSegment("shared-model", tokens: 100)],
            "agent-6": [makeSegment("shared-model", tokens: 100)],
            "agent-7": [makeSegment("shared-model", tokens: 100)],
            "agent-8": [makeSegment("shared-model", tokens: 100)]
        ])
        let tailGraph = SankeyGraphBuilder.build(
            period: tailPeriod,
            options: SankeyGraphBuildOptions(maxAgents: 5, chinese: false)
        )
        let modelRowsEN = SankeyFlowReadout.counterpartBreakdown(
            for: .model("shared-model"),
            in: tailGraph,
            maxRows: 4,
            chinese: false
        )
        XCTAssertEqual(modelRowsEN.count, 4)
        XCTAssertEqual(
            modelRowsEN.prefix(3).map(\.kind),
            [
                .agent(id: "agent-1", isTail: false),
                .agent(id: "agent-2", isTail: false),
                .agent(id: "agent-3", isTail: false)
            ]
        )
        // Overflow merges agent-4 (weight 1) + synthetic other-agent bucket (tailCount 4) = 5.
        XCTAssertEqual(modelRowsEN.last?.kind, .overflow(count: 5))
        XCTAssertEqual(modelRowsEN.last?.label, "+5 other")
        XCTAssertEqual(modelRowsEN.last?.tokens, 600)
        XCTAssertEqual(modelRowsEN.reduce(0) { $0 + $1.tokens }, 1800)

        let modelRowsZH = SankeyFlowReadout.counterpartBreakdown(
            for: .model("shared-model"),
            in: tailGraph,
            maxRows: 4,
            chinese: true
        )
        XCTAssertEqual(modelRowsZH.last?.label, "+5 其他")
    }
}
