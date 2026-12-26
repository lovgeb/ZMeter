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
}
