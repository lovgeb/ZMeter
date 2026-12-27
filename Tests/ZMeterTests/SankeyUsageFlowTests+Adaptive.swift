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
        XCTAssertEqual(Set(agentReadouts.map(\.modelID)), Set(["m-alpha", "m-beta"]))
        XCTAssertEqual(agentReadouts.first { $0.modelID == "m-alpha" }?.text, "\(Fmt.tokens(750)) · 75%")
        XCTAssertEqual(agentReadouts.first { $0.modelID == "m-beta" }?.text, "\(Fmt.tokens(250)) · 25%")

        let flowReadouts = SankeyFlowReadout.inlineModelReadouts(
            for: .flow(agentID: "claude", modelID: "m-beta"),
            layout: layout
        )
        XCTAssertEqual(flowReadouts.map(\.modelID), ["m-beta"])
        XCTAssertTrue(SankeyFlowReadout.inlineModelReadouts(for: .model("m-alpha"), layout: layout).isEmpty)
    }
}
