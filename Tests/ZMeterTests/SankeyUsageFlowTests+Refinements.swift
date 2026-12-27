import CoreGraphics
import Foundation
import XCTest
@testable import ZMeter
import ZMeterCore

extension SankeyUsageFlowTests {
    func testTwoLineModelLabelSplitting() {
        XCTAssertEqual(
            SankeyModelLabel.split("claude-sonnet-4-20250514"),
            SankeyModelLabel(primary: "claude-sonnet", subtitle: "4-20250514")
        )
        XCTAssertEqual(
            SankeyModelLabel.split("claude-3-7-sonnet-20250219"),
            SankeyModelLabel(primary: "claude-3-7", subtitle: "sonnet-20250219")
        )
        XCTAssertEqual(
            SankeyModelLabel.split("gpt-5.3-codex"),
            SankeyModelLabel(primary: "gpt-5.3", subtitle: "codex")
        )
        XCTAssertEqual(
            SankeyModelLabel.split("gemini-2.5-pro-preview"),
            SankeyModelLabel(primary: "gemini-2.5", subtitle: "pro-preview")
        )
        XCTAssertEqual(
            SankeyModelLabel.split("anthropic/claude-opus-4-6"),
            SankeyModelLabel(primary: "claude-opus", subtitle: "4-6")
        )
        XCTAssertEqual(
            SankeyModelLabel.split("openrouter/auto"),
            SankeyModelLabel(primary: "auto", subtitle: "openrouter")
        )
        XCTAssertEqual(
            SankeyModelLabel.split("qwen2.5-coder:32b"),
            SankeyModelLabel(primary: "qwen2.5-coder", subtitle: "32b")
        )
        XCTAssertEqual(
            SankeyModelLabel.split("gpt-5"),
            SankeyModelLabel(primary: "gpt-5", subtitle: nil)
        )
        XCTAssertEqual(
            SankeyModelLabel.split("sonnet"),
            SankeyModelLabel(primary: "sonnet", subtitle: nil)
        )
    }

    func testExactBezierYRangeMatchesCubicCurve() throws {
        let flow = SankeyFlow(
            id: "claude->gpt-5",
            agentID: "claude",
            modelID: "gpt-5",
            tokens: 500,
            shareOfTotal: 0.5,
            shareOfAgent: 1.0,
            shareOfModel: 1.0,
            breakdown: .zero
        )
        let ribbon = SankeyRibbonGeometry(
            flow: flow,
            startX: 37,
            endX: 221,
            sourceTopY: 10,
            sourceBottomY: 22,
            targetTopY: 140,
            targetBottomY: 152
        )

        for sampleX in stride(from: CGFloat(45), through: CGFloat(215), by: 17) {
            let solvedT = ribbon.solveParameterT(forX: sampleX)
            XCTAssertEqual(ribbon.cubicX(paramT: solvedT), sampleX, accuracy: 0.01)

            let range = try XCTUnwrap(ribbon.yRange(at: sampleX))
            let inv = 1 - solvedT
            let expectedTopY = (inv * inv * inv + 3 * inv * inv * solvedT) * ribbon.sourceTopY
                + (3 * inv * solvedT * solvedT + solvedT * solvedT * solvedT) * ribbon.targetTopY
            let expectedBottomY = (inv * inv * inv + 3 * inv * inv * solvedT) * ribbon.sourceBottomY
                + (3 * inv * solvedT * solvedT + solvedT * solvedT * solvedT) * ribbon.targetBottomY
            XCTAssertEqual(range.lowerBound, expectedTopY, accuracy: 0.01)
            XCTAssertEqual(range.upperBound, expectedBottomY, accuracy: 0.01)
        }

        // At quarter span x = 83, linear t = 0.25 diverges noticeably from exact cubic t.
        let quarterX = ribbon.startX + (ribbon.endX - ribbon.startX) * 0.25
        let exactT = ribbon.solveParameterT(forX: quarterX)
        XCTAssertGreaterThan(abs(exactT - 0.25), 0.02)
    }

    func testActiveAgentResolutionAlignsWithFallbackAndInstalledFilter() {
        let agentOnly = makePeriod(agentTotals: [
            makeSegment("claude", tokens: 350),
            makeSegment("codex", tokens: 200)
        ])
        XCTAssertEqual(
            SankeyGraphBuilder.resolveActiveAgent(
                selectedAgentID: "claude",
                period: agentOnly,
                isAgentInstalled: { $0 == "claude" }
            ),
            "claude"
        )
        XCTAssertNil(
            SankeyGraphBuilder.resolveActiveAgent(
                selectedAgentID: "codex",
                period: agentOnly,
                isAgentInstalled: { $0 == "claude" }
            )
        )

        let modelOnly = makePeriod(modelTotals: [makeSegment("gpt-5", tokens: 400)])
        XCTAssertNil(
            SankeyGraphBuilder.resolveActiveAgent(
                selectedAgentID: "claude",
                period: modelOnly,
                isAgentInstalled: { _ in true }
            )
        )

        let zeroBipartite = makePeriod(modelsByAgent: [
            "claude": [makeSegment("sonnet", tokens: 0)],
            "codex": [makeSegment("gpt-5", tokens: 300)]
        ])
        XCTAssertNil(
            SankeyGraphBuilder.resolveActiveAgent(
                selectedAgentID: "claude",
                period: zeroBipartite,
                isAgentInstalled: { _ in true }
            )
        )
        XCTAssertEqual(
            SankeyGraphBuilder.resolveActiveAgent(
                selectedAgentID: "codex",
                period: zeroBipartite,
                isAgentInstalled: { _ in true }
            ),
            "codex"
        )
    }

    func testHeaderCountPrefixOmitsZeroSyntheticSides() {
        XCTAssertEqual(
            UsageFlowCardView.formatHeaderCountPrefix(agentCount: 2, modelCount: 3, compact: false, chinese: false),
            "2 agents · 3 models · "
        )
        XCTAssertEqual(
            UsageFlowCardView.formatHeaderCountPrefix(agentCount: 0, modelCount: 2, compact: false, chinese: false),
            "2 models · "
        )
        XCTAssertEqual(
            UsageFlowCardView.formatHeaderCountPrefix(agentCount: 1, modelCount: 0, compact: false, chinese: true),
            "1 个 Agent · "
        )
        XCTAssertEqual(
            UsageFlowCardView.formatHeaderCountPrefix(agentCount: 0, modelCount: 0, compact: true, chinese: false),
            ""
        )
    }

    func testFocusedAgentAndFlowModelSubtitleReadouts() {
        let period = makePeriod(modelsByAgent: [
            "claude": [
                makeSegment("claude-sonnet-4-20250514", tokens: 680_000),
                makeSegment("o3-mini", tokens: 320_000)
            ],
            "codex": [makeSegment("gpt-5", tokens: 500_000)]
        ])
        let graph = SankeyGraphBuilder.build(period: period, options: SankeyGraphBuildOptions(chinese: false))
        let readout: (String, SankeyInteractionTarget?) -> String? = {
            SankeyFlowReadout.modelSubtitleReadout(for: $0, activeTarget: $1, graph: graph)
        }

        XCTAssertNil(readout("claude-sonnet-4-20250514", nil))
        XCTAssertEqual(readout("claude-sonnet-4-20250514", .agent("claude")), "\(Fmt.tokens(680_000)) · 68%")
        XCTAssertEqual(readout("o3-mini", .agent("claude")), "\(Fmt.tokens(320_000)) · 32%")
        XCTAssertNil(readout("gpt-5", .agent("claude")))
        XCTAssertEqual(readout("o3-mini", .flow(agentID: "claude", modelID: "o3-mini")), "\(Fmt.tokens(320_000)) · 32%")
        XCTAssertNil(readout("claude-sonnet-4-20250514", .flow(agentID: "claude", modelID: "o3-mini")))
        XCTAssertNil(readout("o3-mini", .model("o3-mini")))
    }

    func testFocusedModelInlineAgentReadoutsAndCollisionGuard() {
        let period = makePeriod(modelsByAgent: [
            "claude": [makeSegment("claude-sonnet-4-20250514", tokens: 750_000)],
            "cursor": [makeSegment("claude-sonnet-4-20250514", tokens: 250_000)],
            "gemini": [makeSegment("gemini-2.5-pro", tokens: 400_000)]
        ])
        let graph = SankeyGraphBuilder.build(period: period, options: SankeyGraphBuildOptions(chinese: false))
        let tightMetrics = SankeyLayoutMetrics(nodeGap: 2, minNodeHeight: 10, minCanvasHeight: 80)
        let layout = SankeyLayout.compute(graph: graph, width: 316, metrics: tightMetrics)

        let readouts = SankeyFlowReadout.inlineAgentReadouts(
            for: .model("claude-sonnet-4-20250514"),
            layout: layout,
            minVerticalSpacing: 16
        )
        XCTAssertEqual(readouts.count, 2)
        XCTAssertEqual(readouts.map(\.agentID), ["claude", "cursor"])
        XCTAssertEqual(readouts[0].text, "\(Fmt.tokens(750_000)) · 75%")
        XCTAssertEqual(readouts[1].text, "\(Fmt.tokens(250_000)) · 25%")
        XCTAssertGreaterThanOrEqual(readouts[1].centerY - readouts[0].centerY, 16)
        XCTAssertTrue(SankeyFlowReadout.inlineAgentReadouts(for: .agent("claude"), layout: layout).isEmpty)
    }

    func testCounterpartBreakdownSortingConservationAndOverflowCapping() {
        let period = makePeriod(modelsByAgent: [
            "claude": [
                makeSegment("m1", tokens: 100_000),
                makeSegment("m2", tokens: 500_000),
                makeSegment("m3", tokens: 300_000),
                makeSegment("m4", tokens: 200_000),
                makeSegment("m5", tokens: 50000),
                makeSegment("m6", tokens: 25000)
            ],
            "codex": [makeSegment("m2", tokens: 250_000)]
        ])
        let graph = SankeyGraphBuilder.build(period: period, options: SankeyGraphBuildOptions(chinese: false))

        let agentRows = SankeyFlowReadout.counterpartBreakdown(
            for: .agent("claude"),
            in: graph,
            maxRows: 5,
            chinese: false
        )
        XCTAssertEqual(agentRows.count, 5)
        XCTAssertEqual(agentRows.prefix(4).map(\.label), ["m2", "m3", "m4", "m1"])
        XCTAssertEqual(agentRows.prefix(4).map(\.tokens), [500_000, 300_000, 200_000, 100_000])
        XCTAssertEqual(agentRows.last?.kind, .overflow(count: 2))
        XCTAssertEqual(agentRows.last?.label, "+2 other")
        XCTAssertEqual(agentRows.last?.tokens, 75000)
        XCTAssertNil(agentRows.last?.flow)
        XCTAssertEqual(agentRows.reduce(0) { $0 + $1.tokens }, 1_175_000)

        let zhRows = SankeyFlowReadout.counterpartBreakdown(for: .agent("claude"), in: graph, maxRows: 5, chinese: true)
        XCTAssertEqual(zhRows.last?.label, "+2 其他")
        XCTAssertTrue(SankeyFlowReadout.counterpartBreakdown(for: .agent("codex"), in: graph, chinese: false).isEmpty)

        let modelRows = SankeyFlowReadout.counterpartBreakdown(for: .model("m2"), in: graph, chinese: false)
        XCTAssertEqual(modelRows.map(\.tokens), [500_000, 250_000])
        XCTAssertEqual(modelRows.reduce(0) { $0 + $1.tokens }, 750_000)
        XCTAssertEqual(SankeyFlowReadout.formatShare(modelRows[0].share), "67%")
        XCTAssertEqual(SankeyFlowReadout.formatShare(modelRows[1].share), "33%")
        XCTAssertTrue(
            SankeyFlowReadout.counterpartBreakdown(
                for: .flow(agentID: "claude", modelID: "m2"),
                in: graph,
                chinese: false
            ).isEmpty
        )
    }
}

extension SankeySelectionAndCacheTests {
    func testUnifiedTapFocusTransitionsAvoidCompetingPinAndSelectedAgent() throws {
        let period = makePeriod(modelsByAgent: [
            "claude": [makeSegment("sonnet", tokens: 600)],
            "codex": [makeSegment("gpt-5", tokens: 400)]
        ])
        let graph = SankeyGraphBuilder.build(period: period, options: SankeyGraphBuildOptions(chinese: false))
        let claude = try XCTUnwrap(graph.agent(id: "claude"))
        let gpt5 = try XCTUnwrap(graph.model(id: "gpt-5"))
        let flow = try XCTUnwrap(graph.flow(agentID: "claude", modelID: "sonnet"))

        var state = SankeySelectionState()
        var selectedAgent: String?

        selectedAgent = state.tapAgent(claude, currentSelectedAgentID: selectedAgent)
        XCTAssertEqual(selectedAgent, "claude")
        XCTAssertNil(state.pinned)
        XCTAssertTrue(SankeySelectionState.isAgentDirectlyFocused("claude", activeTarget: .agent("claude")))

        // Pinning a model clears selectedAgent so there are no competing focused states.
        selectedAgent = state.tapModel(gpt5, currentSelectedAgentID: selectedAgent)
        XCTAssertNil(selectedAgent)
        XCTAssertEqual(state.pinned, .model("gpt-5"))
        XCTAssertTrue(SankeySelectionState.isModelDirectlyFocused("gpt-5", activeTarget: .model("gpt-5")))

        // Tapping an agent while a model is pinned focuses that agent and unpins the model.
        selectedAgent = state.tapAgent(claude, currentSelectedAgentID: selectedAgent)
        XCTAssertEqual(selectedAgent, "claude")
        XCTAssertNil(state.pinned)

        // Pinning a flow clears selectedAgent; tapping the same flow unpins it cleanly.
        selectedAgent = state.tapFlow(flow, currentSelectedAgentID: selectedAgent)
        XCTAssertNil(selectedAgent)
        XCTAssertEqual(state.pinned, .flow(agentID: "claude", modelID: "sonnet"))

        selectedAgent = state.tapFlow(flow, currentSelectedAgentID: selectedAgent)
        XCTAssertNil(selectedAgent)
        XCTAssertNil(state.pinned)
    }

    func testPinnedNodeTargetIgnoresHoverAndStaysStableOnRowHover() {
        let period = makePeriod(modelsByAgent: [
            "claude": [makeSegment("sonnet", tokens: 600), makeSegment("haiku", tokens: 200)],
            "codex": [makeSegment("gpt-5", tokens: 400)]
        ])
        let graph = SankeyGraphBuilder.build(period: period, options: SankeyGraphBuildOptions(chinese: false))
        var state = SankeySelectionState()

        // Pure hover -> no pinnedNodeTarget (zero hover jitter)
        state.hover(.agent("claude"))
        XCTAssertNil(state.pinnedNodeTarget(in: graph, selectedAgentID: nil))

        // Selected agent + hovering a flow row -> pinnedNodeTarget stays .agent("claude")
        state.hover(.flow(agentID: "claude", modelID: "sonnet"))
        XCTAssertEqual(state.pinnedNodeTarget(in: graph, selectedAgentID: "claude"), .agent("claude"))

        // Pinned flow -> nil (collapses counterpart breakdown)
        state.pinned = .flow(agentID: "claude", modelID: "sonnet")
        XCTAssertNil(state.pinnedNodeTarget(in: graph, selectedAgentID: nil))

        // Pinned model -> .model("sonnet")
        state.pinned = .model("sonnet")
        XCTAssertEqual(state.pinnedNodeTarget(in: graph, selectedAgentID: nil), .model("sonnet"))
    }

    func testPinnedRelationCheckAndTailRowMerging() {
        XCTAssertTrue(SankeySelectionState.isTarget(.agent("claude"), relatedToPinned: .agent("claude")))
        XCTAssertTrue(
            SankeySelectionState.isTarget(.flow(agentID: "claude", modelID: "m1"), relatedToPinned: .agent("claude"))
        )
        XCTAssertFalse(SankeySelectionState.isTarget(.agent("codex"), relatedToPinned: .agent("claude")))
        XCTAssertFalse(SankeySelectionState.isTarget(.model("m1"), relatedToPinned: .agent("claude")))
        XCTAssertTrue(
            SankeySelectionState.isTarget(.flow(agentID: "codex", modelID: "m1"), relatedToPinned: .model("m1"))
        )
        XCTAssertFalse(
            SankeySelectionState.isTarget(.flow(agentID: "codex", modelID: "m2"), relatedToPinned: .model("m1"))
        )

        // Real models must sort before the synthetic tail bucket, and tailCount merges into overflow.
        let period = makePeriod(modelsByAgent: [
            "claude": [
                makeSegment("m-top1", tokens: 500),
                makeSegment("m-top2", tokens: 400),
                makeSegment("m-top3", tokens: 300),
                makeSegment("m-top4", tokens: 200),
                makeSegment("m-top5", tokens: 100),
                makeSegment("m-tail1", tokens: 90),
                makeSegment("m-tail2", tokens: 80),
                makeSegment("m-tail3", tokens: 70),
                makeSegment("m-tail4", tokens: 60),
                makeSegment("m-tail5", tokens: 50)
            ]
        ])
        let graph = SankeyGraphBuilder.build(
            period: period,
            options: SankeyGraphBuildOptions(maxModels: 7, chinese: true)
        )
        let rows = SankeyFlowReadout.counterpartBreakdown(
            for: .agent("claude"),
            in: graph,
            maxRows: 5,
            chinese: true
        )
        XCTAssertEqual(rows.count, 5)
        XCTAssertEqual(rows.prefix(4).map(\.label), ["m-top1", "m-top2", "m-top3", "m-top4"])
        // m-top5 (1) + m-tail1 (1) + synthetic other bucket (tailCount 4) = 6 total hidden models
        XCTAssertEqual(rows.last?.kind, .overflow(count: 6))
        XCTAssertEqual(rows.last?.label, "+6 其他")
        XCTAssertEqual(rows.reduce(0) { $0 + $1.tokens }, 1850)
    }

    func testInlineAgentReadoutsAnchorToRibbonMidpoint() throws {
        let period = makePeriod(modelsByAgent: [
            "claude": [
                makeSegment("m-other", tokens: 900),
                makeSegment("m-target", tokens: 100)
            ],
            "codex": [makeSegment("m-target", tokens: 300)]
        ])
        let graph = SankeyGraphBuilder.build(period: period, options: SankeyGraphBuildOptions(chinese: false))
        let layout = SankeyLayout.compute(graph: graph, width: 316)
        let readouts = SankeyFlowReadout.inlineAgentReadouts(for: .model("m-target"), layout: layout)
        let claudeReadout = try XCTUnwrap(readouts.first { $0.agentID == "claude" })
        let claudeRibbon = try XCTUnwrap(layout.ribbons
            .first { $0.flow.agentID == "claude" && $0.flow.modelID == "m-target" })
        let claudeBar = try XCTUnwrap(layout.agentNodes.first { $0.node.id == "claude" }?.barRect)
        let rawY = (claudeRibbon.sourceTopY + claudeRibbon.sourceBottomY) * 0.5
        let expectedY = claudeBar.height >= 14
            ? min(max(rawY, claudeBar.minY + 7), claudeBar.maxY - 7)
            : claudeBar.midY
        XCTAssertEqual(claudeReadout.centerY, expectedY, accuracy: 0.5)
    }
}
