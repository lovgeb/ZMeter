import CoreGraphics
import Foundation
import XCTest
@testable import ZMeter
import ZMeterCore

extension SankeySelectionAndCacheTests {
    func testInlineModelReadoutsMirrorAgentFocusAndAdaptiveWidth() {
        let period = makePeriod(modelsByAgent: [
            "claude": [
                makeSegment("m-alpha", tokens: 750),
                makeSegment("m-beta", tokens: 250)
            ],
            "codex": [makeSegment("m-alpha", tokens: 400)]
        ])
        let graph = SankeyGraphBuilder.build(period: period, options: SankeyGraphBuildOptions(chinese: false))
        let width = SankeyFlowCache.adaptiveRightLabelWidth(for: graph)
        XCTAssertGreaterThanOrEqual(width, 56)
        XCTAssertLessThan(width, 80)

        var metrics = SankeyLayoutMetrics.default
        metrics.rightLabelWidth = width
        let layout = SankeyLayout.compute(graph: graph, width: 368, metrics: metrics)

        let agentReadouts = SankeyFlowReadout.inlineModelReadouts(for: .agent("claude"), layout: layout)
        XCTAssertEqual(agentReadouts.count, 2)
        XCTAssertEqual(Set(agentReadouts.map(\.nodeID)), Set(["m-alpha", "m-beta"]))
        XCTAssertEqual(agentReadouts.first { $0.nodeID == "m-alpha" }?.text, "\(Fmt.tokens(750)) · 75%")
        XCTAssertEqual(agentReadouts.first { $0.nodeID == "m-beta" }?.text, "\(Fmt.tokens(250)) · 25%")

        let flowReadouts = SankeyFlowReadout.inlineModelReadouts(
            for: .flow(agentID: "claude", modelID: "m-beta"),
            layout: layout
        )
        XCTAssertEqual(flowReadouts.map(\.nodeID), ["m-beta"])
        XCTAssertTrue(SankeyFlowReadout.inlineModelReadouts(for: .model("m-alpha"), layout: layout).isEmpty)
    }

    func testInlineModelReadoutsCollisionGuard() {
        let tightPeriod = makePeriod(modelsByAgent: [
            "claude": [
                makeSegment("m-alpha", tokens: 750_000),
                makeSegment("m-beta", tokens: 250_000)
            ],
            "gemini": [makeSegment("m-other", tokens: 400_000)]
        ])
        let tightGraph = SankeyGraphBuilder.build(period: tightPeriod, options: SankeyGraphBuildOptions(chinese: false))
        let tightMetrics = SankeyLayoutMetrics(nodeGap: 2, minNodeHeight: 10, minCanvasHeight: 80)
        let tightLayout = SankeyLayout.compute(graph: tightGraph, width: 316, metrics: tightMetrics)

        let tightReadouts = SankeyFlowReadout.inlineModelReadouts(
            for: .agent("claude"),
            layout: tightLayout,
            minVerticalSpacing: 16
        )
        XCTAssertEqual(tightReadouts.count, 2)
        XCTAssertEqual(tightReadouts.map(\.nodeID), ["m-alpha", "m-beta"])
        XCTAssertGreaterThanOrEqual(tightReadouts[1].centerY - tightReadouts[0].centerY, 16)
    }

    func testInlineModelReadoutsAnchorClampingAndShortBarFallback() throws {
        // Verify 7pt pillHalfInset clamping on a tall model bar when a small ribbon attaches near the edge.
        let clampPeriod = makePeriod(modelsByAgent: [
            "codex": [makeSegment("m-shared", tokens: 900)],
            "claude": [
                makeSegment("m-shared", tokens: 100),
                makeSegment("m-small", tokens: 50)
            ]
        ])
        let clampGraph = SankeyGraphBuilder.build(period: clampPeriod, options: SankeyGraphBuildOptions(chinese: false))
        let clampLayout = SankeyLayout.compute(graph: clampGraph, width: 316)

        let clampReadouts = SankeyFlowReadout.inlineModelReadouts(
            for: .flow(agentID: "claude", modelID: "m-shared"),
            layout: clampLayout
        )
        let sharedReadout = try XCTUnwrap(clampReadouts.first { $0.nodeID == "m-shared" })
        let sharedRibbon = try XCTUnwrap(clampLayout.ribbons
            .first { $0.flow.agentID == "claude" && $0.flow.modelID == "m-shared" })
        let sharedBar = try XCTUnwrap(clampLayout.modelNodes.first { $0.node.id == "m-shared" }?.barRect)
        let rawY = (sharedRibbon.targetTopY + sharedRibbon.targetBottomY) * 0.5
        let expectedY = min(max(rawY, sharedBar.minY + 7), sharedBar.maxY - 7)
        XCTAssertGreaterThanOrEqual(sharedBar.height, 14)
        XCTAssertEqual(sharedReadout.centerY, expectedY, accuracy: 0.5)

        // Verify fallback to barRect.midY when bar height is less than 14pt.
        let shortPeriod = makePeriod(modelsByAgent: [
            "claude": [
                makeSegment("m-big", tokens: 1000),
                makeSegment("m-tiny", tokens: 10)
            ]
        ])
        let shortGraph = SankeyGraphBuilder.build(period: shortPeriod, options: SankeyGraphBuildOptions(chinese: false))
        let shortMetrics = SankeyLayoutMetrics(nodeGap: 2, minNodeHeight: 10, minCanvasHeight: 80)
        let shortLayout = SankeyLayout.compute(graph: shortGraph, width: 316, metrics: shortMetrics)
        let tinyBar = try XCTUnwrap(shortLayout.modelNodes.first { $0.node.id == "m-tiny" }?.barRect)
        XCTAssertLessThan(tinyBar.height, 14)

        let tinyReadouts = SankeyFlowReadout.inlineModelReadouts(
            for: .flow(agentID: "claude", modelID: "m-tiny"),
            layout: shortLayout,
            verticalPadding: 0
        )
        let tinyReadout = try XCTUnwrap(tinyReadouts.first)
        XCTAssertEqual(tinyReadout.nodeID, "m-tiny")
        XCTAssertEqual(tinyReadout.centerY, tinyBar.midY, accuracy: 0.5)
    }
}
