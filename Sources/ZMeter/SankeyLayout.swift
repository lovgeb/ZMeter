import CoreGraphics
import Foundation

/// Geometry parameters tuned for ZMeter's 316pt inner card width.
struct SankeyLayoutMetrics: Equatable {
    var leftLabelWidth: CGFloat = 94
    var rightLabelWidth: CGFloat = 94
    var labelToBarGap: CGFloat = 4
    var nodeBarWidth: CGFloat = 5
    var verticalPadding: CGFloat = 4
    var nodeGap: CGFloat = 6
    var minNodeHeight: CGFloat = 16
    var minRibbonThickness: CGFloat = 2
    var minCanvasHeight: CGFloat = 112
    var maxCanvasHeight: CGFloat = 220
    var singleFlowMaxBarHeight: CGFloat = 56

    static let `default` = SankeyLayoutMetrics()
}

struct SankeyNodeGeometry: Identifiable, Equatable {
    var id: String { node.id }
    let node: SankeyNode
    let barRect: CGRect
    let labelRect: CGRect
}

struct SankeyRibbonGeometry: Identifiable, Equatable {
    var id: String { flow.id }
    let flow: SankeyFlow
    let startX: CGFloat
    let endX: CGFloat
    let sourceTopY: CGFloat
    let sourceBottomY: CGFloat
    let targetTopY: CGFloat
    let targetBottomY: CGFloat

    var controlOffsetX: CGFloat {
        (endX - startX) * 0.48
    }

    var midPoint: CGPoint {
        CGPoint(
            x: (startX + endX) * 0.5,
            y: (sourceTopY + sourceBottomY + targetTopY + targetBottomY) * 0.25
        )
    }

    /// Evaluates the upper and lower cubic Bézier Y bounds at horizontal coordinate `posX`.
    func yRange(at posX: CGFloat) -> ClosedRange<CGFloat>? {
        let span = endX - startX
        guard span > 0, posX >= startX, posX <= endX else { return nil }
        let paramT = max(0, min(1, (posX - startX) / span))
        let topY = cubicY(paramT: paramT, startY: sourceTopY, endY: targetTopY)
        let bottomY = cubicY(paramT: paramT, startY: sourceBottomY, endY: targetBottomY)
        return min(topY, bottomY) ... max(topY, bottomY)
    }

    private func cubicY(paramT: CGFloat, startY: CGFloat, endY: CGFloat) -> CGFloat {
        let inv = 1 - paramT
        let inv2 = inv * inv
        let sqT = paramT * paramT
        return (inv2 * inv + 3 * inv2 * paramT) * startY + (3 * inv * sqT + sqT * paramT) * endY
    }
}

struct SankeyLayoutResult: Equatable {
    let graph: SankeyGraph
    let width: CGFloat
    let height: CGFloat
    let ribbonZoneMinX: CGFloat
    let ribbonZoneMaxX: CGFloat
    let agentNodes: [SankeyNodeGeometry]
    let modelNodes: [SankeyNodeGeometry]
    let ribbons: [SankeyRibbonGeometry]

    static let empty = SankeyLayoutResult(
        graph: .empty,
        width: 0,
        height: 0,
        ribbonZoneMinX: 0,
        ribbonZoneMaxX: 0,
        agentNodes: [],
        modelNodes: [],
        ribbons: []
    )

    /// Returns the topmost ribbon under `point`, favoring narrower ribbons when overlapping.
    func hitTestRibbon(at point: CGPoint, verticalTolerance: CGFloat = 2.0) -> SankeyFlow? {
        guard point.x >= ribbonZoneMinX, point.x <= ribbonZoneMaxX else { return nil }
        var bestMatch: (flow: SankeyFlow, thickness: CGFloat)?
        for ribbon in ribbons {
            guard let range = ribbon.yRange(at: point.x) else { continue }
            if point.y >= range.lowerBound - verticalTolerance,
               point.y <= range.upperBound + verticalTolerance
            {
                let thickness = range.upperBound - range.lowerBound
                if bestMatch == nil || thickness < (bestMatch?.thickness ?? .greatestFiniteMagnitude) {
                    bestMatch = (ribbon.flow, thickness)
                }
            }
        }
        return bestMatch?.flow
    }
}

private struct RibbonSliceContext {
    let graph: SankeyGraph
    let agentNodes: [SankeyNodeGeometry]
    let modelNodes: [SankeyNodeGeometry]
    let ribbonStartX: CGFloat
    let ribbonEndX: CGFloat
    let minThickness: CGFloat
}

/// Pure geometric layout engine computing non-overlapping node columns and proportional Bézier ribbons.
enum SankeyLayout {
    static func canvasHeight(
        for graph: SankeyGraph,
        metrics: SankeyLayoutMetrics = .default
    ) -> CGFloat {
        guard !graph.isEmpty else { return 0 }
        let maxCount = max(graph.agents.count, graph.models.count)
        let raw = 92 + CGFloat(maxCount) * 18.5
        return min(metrics.maxCanvasHeight, max(metrics.minCanvasHeight, raw.rounded()))
    }

    static func compute(
        graph: SankeyGraph,
        width: CGFloat,
        metrics: SankeyLayoutMetrics = .default
    ) -> SankeyLayoutResult {
        guard !graph.isEmpty, width > 0 else { return .empty }

        let height = canvasHeight(for: graph, metrics: metrics)
        let leftBarX = metrics.leftLabelWidth + metrics.labelToBarGap
        let rightSpan = metrics.rightLabelWidth + metrics.labelToBarGap + metrics.nodeBarWidth
        let rightBarX = max(leftBarX + metrics.nodeBarWidth + 24, width - rightSpan)
        let ribbonStartX = leftBarX + metrics.nodeBarWidth
        let ribbonEndX = rightBarX
        let rightLabelX = rightBarX + metrics.nodeBarWidth + metrics.labelToBarGap
        let rightLabelActualWidth = max(0, width - rightLabelX)

        let agentNodes = makeNodeGeometries(
            nodes: graph.agents,
            barRects: columnBarRects(nodes: graph.agents, barX: leftBarX, canvasHeight: height, metrics: metrics),
            labelX: 0,
            labelWidth: metrics.leftLabelWidth
        )
        let modelNodes = makeNodeGeometries(
            nodes: graph.models,
            barRects: columnBarRects(nodes: graph.models, barX: rightBarX, canvasHeight: height, metrics: metrics),
            labelX: rightLabelX,
            labelWidth: rightLabelActualWidth
        )

        let ribbons = buildRibbons(RibbonSliceContext(
            graph: graph,
            agentNodes: agentNodes,
            modelNodes: modelNodes,
            ribbonStartX: ribbonStartX,
            ribbonEndX: ribbonEndX,
            minThickness: metrics.minRibbonThickness
        ))

        return SankeyLayoutResult(
            graph: graph,
            width: width,
            height: height,
            ribbonZoneMinX: ribbonStartX,
            ribbonZoneMaxX: ribbonEndX,
            agentNodes: agentNodes,
            modelNodes: modelNodes,
            ribbons: ribbons
        )
    }

    private static func makeNodeGeometries(
        nodes: [SankeyNode],
        barRects: [CGRect],
        labelX: CGFloat,
        labelWidth: CGFloat
    ) -> [SankeyNodeGeometry] {
        zip(nodes, barRects).map { node, barRect in
            let labelRect = CGRect(x: labelX, y: barRect.minY, width: labelWidth, height: barRect.height)
            return SankeyNodeGeometry(node: node, barRect: barRect, labelRect: labelRect)
        }
    }

    private static func columnBarRects(
        nodes: [SankeyNode],
        barX: CGFloat,
        canvasHeight: CGFloat,
        metrics: SankeyLayoutMetrics
    ) -> [CGRect] {
        guard !nodes.isEmpty else { return [] }
        let usable = max(0, canvasHeight - metrics.verticalPadding * 2)
        if nodes.count == 1 {
            let barH = min(usable, max(metrics.minNodeHeight, metrics.singleFlowMaxBarHeight))
            let startY = (canvasHeight - barH) * 0.5
            return [CGRect(x: barX, y: startY, width: metrics.nodeBarWidth, height: barH)]
        }

        let totalGap = CGFloat(nodes.count - 1) * metrics.nodeGap
        let allocatable = max(0, usable - totalGap)
        let heights = proportionalHeights(
            values: nodes.map(\.tokens),
            totalHeight: allocatable,
            minHeight: metrics.minNodeHeight
        )
        var rects: [CGRect] = []
        var cursorY = metrics.verticalPadding
        for barHeight in heights {
            rects.append(CGRect(x: barX, y: cursorY, width: metrics.nodeBarWidth, height: barHeight))
            cursorY += barHeight + metrics.nodeGap
        }
        return rects
    }

    private static func proportionalHeights(
        values: [Int],
        totalHeight: CGFloat,
        minHeight: CGFloat
    ) -> [CGFloat] {
        guard !values.isEmpty, totalHeight > 0 else { return [] }
        if values.count == 1 { return [totalHeight] }

        let safeMin = min(minHeight, totalHeight / CGFloat(values.count))
        let totalValue = max(1, values.reduce(0, +))
        let raw = values.map { totalHeight * CGFloat($0) / CGFloat(totalValue) }
        let surpluses = raw.map { max(0, $0 - safeMin) }
        let surplusSum = surpluses.reduce(0, +)
        let extra = max(0, totalHeight - CGFloat(values.count) * safeMin)
        if surplusSum > 0 {
            return surpluses.map { safeMin + extra * ($0 / surplusSum) }
        }
        return Array(repeating: totalHeight / CGFloat(values.count), count: values.count)
    }

    private static func buildRibbons(_ context: RibbonSliceContext) -> [SankeyRibbonGeometry] {
        var agentRank: [String: Int] = [:]
        var agentBarByID: [String: CGRect] = [:]
        for (idx, geom) in context.agentNodes.enumerated() {
            agentRank[geom.id] = idx
            agentBarByID[geom.id] = geom.barRect
        }
        var modelRank: [String: Int] = [:]
        var modelBarByID: [String: CGRect] = [:]
        for (idx, geom) in context.modelNodes.enumerated() {
            modelRank[geom.id] = idx
            modelBarByID[geom.id] = geom.barRect
        }

        let sourceSlices = allocateSlices(
            flows: context.graph.flows,
            groupKey: \.agentID,
            orderKey: { modelRank[$0.modelID, default: 0] },
            bars: agentBarByID,
            minThickness: context.minThickness
        )
        let targetSlices = allocateSlices(
            flows: context.graph.flows,
            groupKey: \.modelID,
            orderKey: { agentRank[$0.agentID, default: 0] },
            bars: modelBarByID,
            minThickness: context.minThickness
        )

        return context.graph.flows.compactMap { flow in
            guard let source = sourceSlices[flow.id], let target = targetSlices[flow.id] else {
                return nil
            }
            return SankeyRibbonGeometry(
                flow: flow,
                startX: context.ribbonStartX,
                endX: context.ribbonEndX,
                sourceTopY: source.lowerBound,
                sourceBottomY: source.upperBound,
                targetTopY: target.lowerBound,
                targetBottomY: target.upperBound
            )
        }
    }

    private static func allocateSlices(
        flows: [SankeyFlow],
        groupKey: (SankeyFlow) -> String,
        orderKey: (SankeyFlow) -> Int,
        bars: [String: CGRect],
        minThickness: CGFloat
    ) -> [String: ClosedRange<CGFloat>] {
        var grouped: [String: [SankeyFlow]] = [:]
        for flow in flows {
            grouped[groupKey(flow), default: []].append(flow)
        }

        var slices: [String: ClosedRange<CGFloat>] = [:]
        for (nodeID, nodeFlows) in grouped {
            guard let barRect = bars[nodeID] else { continue }
            let ordered = nodeFlows.sorted { orderKey($0) < orderKey($1) }
            let thicknesses = proportionalHeights(
                values: ordered.map(\.tokens),
                totalHeight: barRect.height,
                minHeight: minThickness
            )
            var cursorY = barRect.minY
            for (flow, thickness) in zip(ordered, thicknesses) {
                slices[flow.id] = cursorY ... (cursorY + thickness)
                cursorY += thickness
            }
        }
        return slices
    }
}
