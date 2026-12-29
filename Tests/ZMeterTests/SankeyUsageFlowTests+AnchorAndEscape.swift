import CoreGraphics
import Foundation
import XCTest
@testable import ZMeter
import ZMeterCore

extension SankeySelectionAndCacheTests {
    func testFlowInlineReadoutMatchesTotalShareAndFooterDenominator() throws {
        let period = makePeriod(modelsByAgent: [
            "claude": [
                makeSegment("claude-sonnet-4", tokens: 1_200_000),
                makeSegment("claude-opus-4", tokens: 600_000)
            ],
            "codex": [makeSegment("gpt-5", tokens: 2_400_000)]
        ])
        let graph = SankeyGraphBuilder.build(period: period, options: SankeyGraphBuildOptions(chinese: false))
        let layout = SankeyLayout.compute(graph: graph, width: 368)

        let agentReadouts = SankeyFlowReadout.inlineModelReadouts(for: .agent("claude"), layout: layout)
        XCTAssertEqual(
            agentReadouts.first { $0.nodeID == "claude-sonnet-4" }?.text,
            "\(Fmt.tokens(1_200_000)) · 67%"
        )

        let flowReadouts = SankeyFlowReadout.inlineModelReadouts(
            for: .flow(agentID: "claude", modelID: "claude-sonnet-4"),
            layout: layout
        )
        let flowReadout = try XCTUnwrap(flowReadouts.first)
        XCTAssertEqual(flowReadout.nodeID, "claude-sonnet-4")
        XCTAssertEqual(flowReadout.text, "\(Fmt.tokens(1_200_000)) · 29%")
        XCTAssertEqual(flowReadout.share, 1_200_000.0 / 4_200_000.0, accuracy: 0.0001)

        XCTAssertEqual(
            UsageFlowInspectorFooterView.formatFlowShareText(
                tokens: 1_200_000,
                totalTokens: graph.totalTokens,
                chinese: false
            ),
            "29% of total"
        )
        XCTAssertEqual(
            UsageFlowInspectorFooterView.formatFlowShareText(
                tokens: 1_200_000,
                totalTokens: graph.totalTokens,
                chinese: true
            ),
            "占总计 29%"
        )
    }

    func testAnchoredFlowSelectionFromAgentAndZeroCacheRecompute() throws {
        let period = makePeriod(modelsByAgent: [
            "claude": [makeSegment("sonnet", tokens: 600), makeSegment("opus", tokens: 300)],
            "codex": [makeSegment("gpt-5", tokens: 200)]
        ])
        let graph = SankeyGraphBuilder.build(period: period, options: SankeyGraphBuildOptions(chinese: false))
        let claude = try XCTUnwrap(graph.agent(id: "claude"))
        let claudeSonnet = try XCTUnwrap(graph.flow(agentID: "claude", modelID: "sonnet"))
        let claudeOpus = try XCTUnwrap(graph.flow(agentID: "claude", modelID: "opus"))
        let codexGpt = try XCTUnwrap(graph.flow(agentID: "codex", modelID: "gpt-5"))

        var state = SankeySelectionState()
        var selectedAgent: String? = state.tapAgent(claude, currentSelectedAgentID: nil)
        let cache = SankeyFlowCache()
        let stamp = Date(timeIntervalSince1970: 1_760_000_000)
        func resolveCache() {
            _ = cache.resolve(SankeyFlowCacheRequest(
                snapshotGeneratedAt: stamp,
                period: period,
                selectedAgentID: selectedAgent,
                visibleAgentIDs: ["claude", "codex"],
                width: 368,
                chinese: false,
                isAgentInstalled: { _ in true }
            ))
        }
        resolveCache()

        selectedAgent = state.tapFlow(claudeSonnet, currentSelectedAgentID: selectedAgent)
        XCTAssertEqual(selectedAgent, "claude")
        XCTAssertEqual(state.pinned, .flow(agentID: "claude", modelID: "sonnet"))
        XCTAssertEqual(state.pinnedNodeTarget(in: graph, selectedAgentID: selectedAgent), .agent("claude"))
        resolveCache()

        selectedAgent = state.tapFlow(claudeOpus, currentSelectedAgentID: selectedAgent)
        XCTAssertEqual(state.pinned, .flow(agentID: "claude", modelID: "opus"))
        XCTAssertEqual(state.pinnedNodeTarget(in: graph, selectedAgentID: selectedAgent), .agent("claude"))
        resolveCache()

        selectedAgent = state.tapFlow(claudeOpus, currentSelectedAgentID: selectedAgent)
        XCTAssertEqual(selectedAgent, "claude")
        XCTAssertNil(state.pinned)
        XCTAssertEqual(state.pinnedNodeTarget(in: graph, selectedAgentID: selectedAgent), .agent("claude"))
        resolveCache()
        XCTAssertEqual(cache.recomputationCount, 1)

        selectedAgent = state.tapFlow(codexGpt, currentSelectedAgentID: selectedAgent)
        XCTAssertNil(selectedAgent)
        XCTAssertNil(state.anchorNode)
        XCTAssertNil(state.pinnedNodeTarget(in: graph, selectedAgentID: selectedAgent))
    }

    func testAnchoredFlowSelectionFromPinnedModel() throws {
        let period = makePeriod(modelsByAgent: [
            "claude": [makeSegment("sonnet", tokens: 600)],
            "codex": [makeSegment("sonnet", tokens: 400)]
        ])
        let graph = SankeyGraphBuilder.build(period: period, options: SankeyGraphBuildOptions(chinese: false))
        let sonnet = try XCTUnwrap(graph.model(id: "sonnet"))
        let claudeSonnet = try XCTUnwrap(graph.flow(agentID: "claude", modelID: "sonnet"))
        let codexSonnet = try XCTUnwrap(graph.flow(agentID: "codex", modelID: "sonnet"))

        var state = SankeySelectionState()
        var selectedAgent: String? = state.tapModel(sonnet, currentSelectedAgentID: nil)
        XCTAssertEqual(state.pinned, .model("sonnet"))

        selectedAgent = state.tapFlow(claudeSonnet, currentSelectedAgentID: selectedAgent)
        XCTAssertEqual(state.pinned, .flow(agentID: "claude", modelID: "sonnet"))
        XCTAssertEqual(state.pinnedNodeTarget(in: graph, selectedAgentID: selectedAgent), .model("sonnet"))

        selectedAgent = state.tapFlow(codexSonnet, currentSelectedAgentID: selectedAgent)
        XCTAssertEqual(state.pinned, .flow(agentID: "codex", modelID: "sonnet"))
        XCTAssertEqual(state.pinnedNodeTarget(in: graph, selectedAgentID: selectedAgent), .model("sonnet"))

        selectedAgent = state.tapFlow(codexSonnet, currentSelectedAgentID: selectedAgent)
        XCTAssertEqual(state.pinned, .model("sonnet"))
        XCTAssertNil(state.anchorNode)
        XCTAssertEqual(state.pinnedNodeTarget(in: graph, selectedAgentID: selectedAgent), .model("sonnet"))
    }

    func testCounterpartAndOverflowAccessibilityDescriptors() throws {
        let period = makePeriod(modelsByAgent: [
            "claude": [
                makeSegment("m1", tokens: 500),
                makeSegment("m2", tokens: 300),
                makeSegment("m3", tokens: 150),
                makeSegment("m4", tokens: 50)
            ]
        ])
        let graph = SankeyGraphBuilder.build(period: period, options: SankeyGraphBuildOptions(chinese: false))
        let rowsEN = SankeyFlowReadout.counterpartBreakdown(
            for: .agent("claude"),
            in: graph,
            maxRows: 3,
            chinese: false
        )
        let firstRow = try XCTUnwrap(rowsEN.first)
        let overflowEN = try XCTUnwrap(rowsEN.last)

        let unselectedEN = SankeyAccessibility.counterpartRowDescriptor(
            row: firstRow,
            isSelected: false,
            chinese: false
        )
        XCTAssertEqual(unselectedEN.label, "m1")
        XCTAssertTrue(unselectedEN.value.contains("50%"))
        XCTAssertEqual(unselectedEN.hint, "Select to pin flow details")

        let selectedEN = SankeyAccessibility.counterpartRowDescriptor(row: firstRow, isSelected: true, chinese: false)
        XCTAssertEqual(selectedEN.hint, "Select to return to pinned node")

        let selectedZH = SankeyAccessibility.counterpartRowDescriptor(row: firstRow, isSelected: true, chinese: true)
        XCTAssertEqual(selectedZH.hint, "选择以返回已固定节点")

        let overflowDescEN = SankeyAccessibility.overflowRowDescriptor(row: overflowEN, chinese: false)
        XCTAssertEqual(overflowDescEN.label, "+2 other")
        XCTAssertTrue(overflowDescEN.value.contains("20%"))
        XCTAssertEqual(overflowDescEN.hint, "")

        let rowsZH = SankeyFlowReadout.counterpartBreakdown(
            for: .agent("claude"),
            in: graph,
            maxRows: 3,
            chinese: true
        )
        let overflowDescZH = try SankeyAccessibility.overflowRowDescriptor(row: XCTUnwrap(rowsZH.last), chinese: true)
        XCTAssertEqual(overflowDescZH.label, "+2 其他")
        XCTAssertTrue(overflowDescZH.value.contains("20%"))
    }

    @MainActor
    func testDashboardEscapePrecedenceClearsPinnedFocusBeforeDismiss() {
        let state = DashboardViewState(selectedModelAgent: nil)
        XCTAssertFalse(state.hasPinnedSankeyFocus)

        XCTAssertEqual(
            DashboardView.resolveEscapeAction(
                isRecordingGlobalHotkey: true,
                isTextInputActive: false,
                isShowingSettings: false,
                hasPinnedSankeyFocus: true
            ),
            .ignore
        )
        XCTAssertEqual(
            DashboardView.resolveEscapeAction(
                isRecordingGlobalHotkey: false,
                isTextInputActive: true,
                isShowingSettings: false,
                hasPinnedSankeyFocus: true
            ),
            .ignore
        )
        XCTAssertEqual(
            DashboardView.resolveEscapeAction(
                isRecordingGlobalHotkey: false,
                isTextInputActive: false,
                isShowingSettings: true,
                hasPinnedSankeyFocus: true
            ),
            .closeSettings
        )

        state.selectedModelAgent = "claude"
        state.sankeyPinnedTarget = .flow(agentID: "claude", modelID: "sonnet")
        state.sankeyAnchorNode = .agent("claude")
        let firstAction = DashboardView.resolveEscapeAction(
            isRecordingGlobalHotkey: false,
            isTextInputActive: false,
            isShowingSettings: false,
            hasPinnedSankeyFocus: state.hasPinnedSankeyFocus
        )
        XCTAssertEqual(firstAction, .clearSankeyFocus)

        XCTAssertTrue(state.clearSankeyFocus())
        XCTAssertFalse(state.hasPinnedSankeyFocus)
        XCTAssertFalse(state.clearSankeyFocus())
        let secondAction = DashboardView.resolveEscapeAction(
            isRecordingGlobalHotkey: false,
            isTextInputActive: false,
            isShowingSettings: false,
            hasPinnedSankeyFocus: state.hasPinnedSankeyFocus
        )
        XCTAssertEqual(secondAction, .dismissPopover)
    }
}
