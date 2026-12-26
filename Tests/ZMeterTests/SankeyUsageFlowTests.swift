import CoreGraphics
import Foundation
import SwiftUI
import XCTest
@testable import ZMeter
import ZMeterCore

final class SankeyUsageFlowTests: XCTestCase {
    func makeSegment(
        _ name: String,
        tokens: Int,
        input: Int = 0,
        output: Int = 0,
        cacheRead: Int = 0,
        cacheWrite: Int = 0,
        reasoning: Int = 0
    ) -> ModelSegment {
        ModelSegment(
            model: name,
            tokens: tokens,
            input: input,
            output: output,
            cacheRead: cacheRead,
            cacheWrite: cacheWrite,
            reasoning: reasoning
        )
    }

    func makePeriod(
        modelsByAgent: [String: [ModelSegment]] = [:],
        modelTotals: [ModelSegment] = [],
        agentTotals: [ModelSegment] = [],
        totalTokens: Int? = nil
    ) -> PeriodSnapshot {
        let computedTotal = totalTokens
            ?? max(
                modelsByAgent.values.joined().reduce(0) { $0 + $1.tokens },
                max(modelTotals.reduce(0) { $0 + $1.tokens }, agentTotals.reduce(0) { $0 + $1.tokens })
            )
        let bucket = Bucket(
            tokens: computedTotal,
            messages: 10,
            input: 0,
            output: 0,
            cacheRead: 0,
            cacheWrite: 0,
            reasoning: 0
        )
        return PeriodSnapshot(
            period: .month,
            offset: 0,
            granularity: .daily,
            startKey: "2026-12-01",
            endKey: "2026-12-26",
            spanDays: 26,
            activeDays: 10,
            bucket: bucket,
            previousTokens: 0,
            previousStartKey: "2026-11-01",
            previousEndKey: "2026-11-26",
            modelBars: [],
            agentBars: [],
            agentModelBars: [:],
            modelTotals: modelTotals,
            modelClients: [:],
            agentTotals: agentTotals,
            modelsByAgent: modelsByAgent,
            subscriptionUsage: [:]
        )
    }

    func testGraphAggregationAndExactFlowConservation() {
        let period = makePeriod(modelsByAgent: [
            "claude": [
                makeSegment("claude-sonnet-4", tokens: 600, input: 100, output: 200, cacheRead: 300),
                makeSegment("claude-opus-4", tokens: 200, input: 50, output: 50, cacheRead: 100)
            ],
            "codex": [
                makeSegment("gpt-5", tokens: 300, input: 120, output: 80, cacheRead: 100),
                makeSegment("claude-sonnet-4", tokens: 100, input: 20, output: 30, cacheRead: 50)
            ]
        ])

        let graph = SankeyGraphBuilder.build(period: period, options: SankeyGraphBuildOptions(chinese: false))
        let leftSum = graph.agents.reduce(0) { $0 + $1.tokens }
        let flowSum = graph.flows.reduce(0) { $0 + $1.tokens }
        let rightSum = graph.models.reduce(0) { $0 + $1.tokens }

        XCTAssertEqual(graph.totalTokens, 1200)
        XCTAssertEqual(leftSum, 1200)
        XCTAssertEqual(flowSum, 1200)
        XCTAssertEqual(rightSum, 1200)
        XCTAssertEqual(graph.visibleAgentCount, 2)
        XCTAssertEqual(graph.visibleModelCount, 3)
        XCTAssertEqual(graph.model(id: "claude-sonnet-4")?.tokens, 700)
        XCTAssertEqual(graph.model(id: "claude-sonnet-4")?.breakdown.cacheRead, 350)
    }

    func testInstalledAgentFilteringPreservesFlowConservation() {
        let period = makePeriod(modelsByAgent: [
            "claude": [makeSegment("claude-sonnet-4", tokens: 500)],
            "codex": [makeSegment("gpt-5", tokens: 400)]
        ])
        let options = SankeyGraphBuildOptions(
            chinese: false,
            isAgentInstalled: { $0 == "claude" }
        )

        let graph = SankeyGraphBuilder.build(period: period, options: options)
        XCTAssertEqual(graph.agents.map(\.id), ["claude"])
        XCTAssertEqual(graph.models.map(\.id), ["claude-sonnet-4"])
        XCTAssertEqual(graph.totalTokens, 500)
        XCTAssertEqual(graph.flows.reduce(0) { $0 + $1.tokens }, 500)
    }

    func testTopNBucketingAndSelectedAgentPromotion() {
        var byAgent: [String: [ModelSegment]] = [:]
        for idx in 1 ... 8 {
            byAgent["agent-\(idx)"] = [makeSegment("model-\(idx)", tokens: (10 - idx) * 100)]
        }
        let period = makePeriod(modelsByAgent: byAgent)

        let defaultGraph = SankeyGraphBuilder.build(
            period: period,
            options: SankeyGraphBuildOptions(maxAgents: 6, maxModels: 7, chinese: false)
        )
        XCTAssertEqual(defaultGraph.agents.count, 6)
        XCTAssertEqual(defaultGraph.agents.last?.id, SankeyGraph.otherAgentID)
        XCTAssertEqual(defaultGraph.agents.last?.tailCount, 3)
        XCTAssertEqual(defaultGraph.models.count, 7)
        XCTAssertEqual(defaultGraph.models.last?.id, SankeyGraph.otherModelID)
        XCTAssertEqual(defaultGraph.models.last?.tailCount, 2)
        XCTAssertNil(defaultGraph.agent(id: "agent-8"))

        let promotedGraph = SankeyGraphBuilder.build(
            period: period,
            options: SankeyGraphBuildOptions(maxAgents: 6, maxModels: 7, selectedAgentID: "agent-8", chinese: false)
        )
        XCTAssertNotNil(promotedGraph.agent(id: "agent-8"))
        XCTAssertEqual(promotedGraph.agents.count, 6)
        XCTAssertEqual(promotedGraph.agents.last?.id, SankeyGraph.otherAgentID)
        XCTAssertEqual(promotedGraph.totalTokens, defaultGraph.totalTokens)
    }

    func testBarycenterOrderingMinimizesCrossings() {
        let period = makePeriod(modelsByAgent: [
            "top-agent": [makeSegment("model-top", tokens: 900)],
            "bottom-agent": [makeSegment("model-bottom", tokens: 300)]
        ])
        let graph = SankeyGraphBuilder.build(period: period, options: SankeyGraphBuildOptions(chinese: false))
        XCTAssertEqual(graph.agents.map(\.id), ["top-agent", "bottom-agent"])
        XCTAssertEqual(graph.models.map(\.id), ["model-top", "model-bottom"])

        let reversedWeights = makePeriod(modelsByAgent: [
            "agent-a": [makeSegment("m-alpha", tokens: 1000)],
            "agent-b": [makeSegment("m-beta", tokens: 900)],
            "agent-c": [makeSegment("m-gamma", tokens: 800)]
        ])
        let graph3 = SankeyGraphBuilder.build(period: reversedWeights, options: SankeyGraphBuildOptions(chinese: false))
        XCTAssertEqual(graph3.agents.map(\.id), ["agent-a", "agent-b", "agent-c"])
        XCTAssertEqual(graph3.models.map(\.id), ["m-alpha", "m-beta", "m-gamma"])
    }

    func testLayoutNonOverlappingRectsSingleFlowAndHitTesting() {
        let multiPeriod = makePeriod(modelsByAgent: [
            "claude": [makeSegment("sonnet", tokens: 700), makeSegment("opus", tokens: 300)],
            "codex": [makeSegment("gpt-5", tokens: 400), makeSegment("sonnet", tokens: 100)],
            "gemini": [makeSegment("gemini-2.5", tokens: 200)]
        ])
        let multiGraph = SankeyGraphBuilder.build(period: multiPeriod, options: SankeyGraphBuildOptions(chinese: false))
        let layout = SankeyLayout.compute(graph: multiGraph, width: 316)

        XCTAssertEqual(layout.width, 316)
        XCTAssertGreaterThanOrEqual(layout.height, SankeyLayoutMetrics.default.minCanvasHeight)
        XCTAssertLessThanOrEqual(layout.height, SankeyLayoutMetrics.default.maxCanvasHeight)
        for idx in 1 ..< layout.agentNodes.count {
            XCTAssertGreaterThanOrEqual(
                layout.agentNodes[idx].barRect.minY,
                layout.agentNodes[idx - 1].barRect.maxY + SankeyLayoutMetrics.default.nodeGap - 0.01
            )
        }
        for idx in 1 ..< layout.modelNodes.count {
            XCTAssertGreaterThanOrEqual(
                layout.modelNodes[idx].barRect.minY,
                layout.modelNodes[idx - 1].barRect.maxY + SankeyLayoutMetrics.default.nodeGap - 0.01
            )
        }
        if let firstRibbon = layout.ribbons.first {
            let hit = layout.hitTestRibbon(at: firstRibbon.midPoint)
            XCTAssertNotNil(hit)
        }

        let singlePeriod = makePeriod(modelsByAgent: ["claude": [makeSegment("sonnet", tokens: 500)]])
        let singleGraph = SankeyGraphBuilder.build(
            period: singlePeriod,
            options: SankeyGraphBuildOptions(chinese: false)
        )
        let singleLayout = SankeyLayout.compute(graph: singleGraph, width: 316)
        XCTAssertEqual(singleLayout.height, SankeyLayoutMetrics.default.minCanvasHeight)
        XCTAssertLessThanOrEqual(
            singleLayout.agentNodes.first?.barRect.height ?? 0,
            SankeyLayoutMetrics.default.singleFlowMaxBarHeight
        )
    }

    func testSingleSidedFallbackAndEmptyInput() {
        let modelOnly = makePeriod(modelTotals: [makeSegment("gpt-5", tokens: 400)])
        let modelOnlyGraph = SankeyGraphBuilder.build(
            period: modelOnly,
            options: SankeyGraphBuildOptions(chinese: false)
        )
        XCTAssertEqual(modelOnlyGraph.agents.map(\.id), [SankeyGraph.unattributedAgentID])
        XCTAssertEqual(modelOnlyGraph.models.map(\.id), ["gpt-5"])
        XCTAssertEqual(modelOnlyGraph.totalTokens, 400)
        XCTAssertEqual(modelOnlyGraph.visibleAgentCount, 0)
        XCTAssertEqual(modelOnlyGraph.visibleModelCount, 1)

        let agentOnly = makePeriod(agentTotals: [makeSegment("claude", tokens: 350)])
        let agentOnlyGraph = SankeyGraphBuilder.build(
            period: agentOnly,
            options: SankeyGraphBuildOptions(chinese: false)
        )
        XCTAssertEqual(agentOnlyGraph.agents.map(\.id), ["claude"])
        XCTAssertEqual(agentOnlyGraph.models.map(\.id), [SankeyGraph.otherModelID])
        XCTAssertEqual(agentOnlyGraph.totalTokens, 350)
        XCTAssertEqual(agentOnlyGraph.visibleAgentCount, 1)
        XCTAssertEqual(agentOnlyGraph.visibleModelCount, 0)

        let emptyGraph = SankeyGraphBuilder.build(
            period: makePeriod(),
            options: SankeyGraphBuildOptions(chinese: false)
        )
        XCTAssertTrue(emptyGraph.isEmpty)
        XCTAssertEqual(SankeyLayout.compute(graph: emptyGraph, width: 316), .empty)
    }
}

final class SankeySelectionAndCacheTests: XCTestCase {
    func makeSegment(_ name: String, tokens: Int) -> ModelSegment {
        ModelSegment(model: name, tokens: tokens, input: 0, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0)
    }

    func makePeriod(modelsByAgent: [String: [ModelSegment]]) -> PeriodSnapshot {
        let total = modelsByAgent.values.joined().reduce(0) { $0 + $1.tokens }
        return PeriodSnapshot(
            period: .month,
            offset: 0,
            granularity: .daily,
            startKey: "2026-12-01",
            endKey: "2026-12-26",
            spanDays: 26,
            activeDays: 10,
            bucket: Bucket(tokens: total, messages: 5, input: 0, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
            previousTokens: 0,
            previousStartKey: "2026-11-01",
            previousEndKey: "2026-11-26",
            modelBars: [],
            agentBars: [],
            agentModelBars: [:],
            modelTotals: [],
            modelClients: [:],
            agentTotals: [],
            modelsByAgent: modelsByAgent,
            subscriptionUsage: [:]
        )
    }

    func testSelectionStateTransitionsAndCrossHighlighting() {
        let period = makePeriod(modelsByAgent: [
            "claude": [makeSegment("sonnet", tokens: 600)],
            "codex": [makeSegment("gpt-5", tokens: 400)]
        ])
        let graph = SankeyGraphBuilder.build(period: period, options: SankeyGraphBuildOptions(chinese: false))
        var state = SankeySelectionState()

        XCTAssertNil(state.activeTarget(in: graph, selectedAgentID: nil, previewHoveredModelID: nil))
        XCTAssertEqual(
            state.activeTarget(in: graph, selectedAgentID: "claude", previewHoveredModelID: nil),
            .agent("claude")
        )

        state.togglePin(.model("gpt-5"))
        XCTAssertEqual(
            state.activeTarget(in: graph, selectedAgentID: "claude", previewHoveredModelID: nil),
            .model("gpt-5")
        )
        XCTAssertTrue(SankeySelectionState.isAgentHighlighted("codex", activeTarget: .model("gpt-5"), graph: graph))
        XCTAssertFalse(SankeySelectionState.isAgentHighlighted("claude", activeTarget: .model("gpt-5"), graph: graph))

        state.hover(.flow(agentID: "claude", modelID: "sonnet"))
        state.endHover(.agent("codex"))
        XCTAssertEqual(state.hovered, .flow(agentID: "claude", modelID: "sonnet"))
        XCTAssertEqual(
            state.activeTarget(in: graph, selectedAgentID: "claude", previewHoveredModelID: "gpt-5"),
            .flow(agentID: "claude", modelID: "sonnet")
        )
        state.endHover(.flow(agentID: "claude", modelID: "sonnet"))
        XCTAssertNil(state.hovered)
        state.togglePin(.model("gpt-5"))
        XCTAssertNil(state.pinned)
        state.clear()
        XCTAssertNil(state.hovered)
    }

    func testFlowCacheAvoidsRecomputationOnHover() {
        let period = makePeriod(modelsByAgent: [
            "claude": [makeSegment("sonnet", tokens: 500)],
            "codex": [makeSegment("gpt-5", tokens: 300)]
        ])
        let stamp = Date(timeIntervalSince1970: 1_760_000_000)
        let cache = SankeyFlowCache()
        let request = SankeyFlowCacheRequest(
            snapshotGeneratedAt: stamp,
            period: period,
            selectedAgentID: nil,
            visibleAgentIDs: ["claude", "codex"],
            width: 316,
            chinese: false,
            isAgentInstalled: { _ in true }
        )

        _ = cache.resolve(request)
        _ = cache.resolve(request)
        _ = cache.resolve(request)
        XCTAssertEqual(cache.recomputationCount, 1)

        let changedAgent = SankeyFlowCacheRequest(
            snapshotGeneratedAt: stamp,
            period: period,
            selectedAgentID: "claude",
            visibleAgentIDs: ["claude", "codex"],
            width: 316,
            chinese: false,
            isAgentInstalled: { _ in true }
        )
        _ = cache.resolve(changedAgent)
        XCTAssertEqual(cache.recomputationCount, 2)
    }

    func testLocalizationAndAccessibilityDescriptors() throws {
        XCTAssertEqual(L("USAGE FLOW", chinese: false), "USAGE FLOW")
        XCTAssertEqual(L("USAGE FLOW", chinese: true), "用量流向")
        XCTAssertEqual(L("Agents", chinese: false), "Agents")
        XCTAssertEqual(L("Agents", chinese: true), "Agent")
        XCTAssertEqual(L("Models", chinese: false), "Models")
        XCTAssertEqual(L("Models", chinese: true), "模型")
        XCTAssertEqual(L("Unattributed", chinese: false), "Unattributed")
        XCTAssertEqual(L("Unattributed", chinese: true), "未归属")

        let period = makePeriod(modelsByAgent: ["claude": [makeSegment("claude-sonnet-4", tokens: 1000)]])
        let graph = SankeyGraphBuilder.build(period: period, options: SankeyGraphBuildOptions(chinese: false))
        let agent = try XCTUnwrap(graph.agents.first)
        let model = try XCTUnwrap(graph.models.first)
        let flow = try XCTUnwrap(graph.flows.first)

        let agentA11y = SankeyAccessibility.agentDescriptor(
            node: agent,
            totalTokens: 1000,
            isSelected: false,
            chinese: false
        )
        let modelA11y = SankeyAccessibility.modelDescriptor(
            node: model,
            totalTokens: 1000,
            isPinned: true,
            chinese: false
        )
        let flowA11y = SankeyAccessibility.flowDescriptor(flow: flow, graph: graph, isPinned: false, chinese: true)

        XCTAssertEqual(agentA11y.label, "Claude Code")
        XCTAssertTrue(agentA11y.value.contains("100%"))
        XCTAssertEqual(modelA11y.hint, "Select to unpin token breakdown")
        XCTAssertTrue(flowA11y.label.contains("→"))
        XCTAssertEqual(flowA11y.hint, "选择以固定流向详情")
    }
}
