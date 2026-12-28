import SwiftUI
import ZMeterCore

/// Interactive Sankey diagram rendering left agent nodes, center cubic Bézier
/// gradient ribbons, and right model nodes inside the 316pt dashboard card width.
struct SankeyDiagramView: View {
    let layout: SankeyLayoutResult
    let modelColors: [String: Color]
    let activeTarget: SankeyInteractionTarget?
    let pinnedTarget: SankeyInteractionTarget?
    let selectedAgentID: String?
    let chinese: Bool
    let onHover: (SankeyInteractionTarget) -> Void
    let onEndHover: (SankeyInteractionTarget) -> Void
    let onTapAgent: (SankeyNode) -> Void
    let onTapModel: (SankeyNode) -> Void
    let onTapFlow: (SankeyFlow) -> Void
    let onTapBackground: () -> Void

    @Environment(\.colorScheme) var colorScheme
    @Environment(\.colorSchemeContrast) var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredRibbonTarget: SankeyInteractionTarget?

    var body: some View {
        ZStack(alignment: .topLeading) {
            ribbonCanvasLayer
            ribbonAccessibilityLayer
            inlineReadoutsLayer(
                SankeyFlowReadout.inlineAgentReadouts(for: activeTarget, layout: layout),
                alignment: .leading
            )
            inlineReadoutsLayer(
                SankeyFlowReadout.inlineModelReadouts(for: activeTarget, layout: layout),
                alignment: .trailing
            )
            agentNodesLayer
            modelNodesLayer
        }
        .frame(width: layout.width, height: layout.height, alignment: .topLeading)
        .animation(ZMotion.micro(reduceMotion: reduceMotion), value: activeTarget)
    }

    private var ribbonCanvasLayer: some View {
        Canvas { context, _ in
            let sortedRibbons = layout.ribbons.sorted { lhs, rhs in
                let lhsActive = SankeySelectionState.isFlowHighlighted(lhs.flow, activeTarget: activeTarget)
                let rhsActive = SankeySelectionState.isFlowHighlighted(rhs.flow, activeTarget: activeTarget)
                if lhsActive != rhsActive { return !lhsActive }
                return lhs.flow.tokens > rhs.flow.tokens
            }
            for ribbon in sortedRibbons {
                drawRibbon(ribbon, in: &context)
            }
        }
        .frame(width: layout.width, height: layout.height)
        .contentShape(Rectangle())
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case let .active(location):
                if let flow = layout.hitTestRibbon(at: location) {
                    let target = SankeyInteractionTarget.flow(agentID: flow.agentID, modelID: flow.modelID)
                    if hoveredRibbonTarget != target {
                        hoveredRibbonTarget = target
                        onHover(target)
                    }
                } else if let prev = hoveredRibbonTarget {
                    hoveredRibbonTarget = nil
                    onEndHover(prev)
                }
            case .ended:
                if let prev = hoveredRibbonTarget {
                    hoveredRibbonTarget = nil
                    onEndHover(prev)
                }
            }
        }
        .gesture(
            SpatialTapGesture()
                .onEnded { value in
                    if let flow = layout.hitTestRibbon(at: value.location) {
                        onTapFlow(flow)
                    } else {
                        onTapBackground()
                    }
                }
        )
    }

    private var ribbonAccessibilityLayer: some View {
        ForEach(layout.ribbons) { ribbon in
            let flow = ribbon.flow
            let target = SankeyInteractionTarget.flow(agentID: flow.agentID, modelID: flow.modelID)
            let isPinned = pinnedTarget == target
            let descriptor = SankeyAccessibility.flowDescriptor(
                flow: flow,
                graph: layout.graph,
                isPinned: isPinned,
                chinese: chinese
            )
            Color.clear
                .frame(width: 16, height: 12)
                .allowsHitTesting(false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(descriptor.label)
                .accessibilityValue(descriptor.value)
                .accessibilityHint(descriptor.hint)
                .accessibilityAddTraits(isPinned ? [.isButton, .isSelected] : [.isButton])
                .accessibilityAction {
                    onTapFlow(flow)
                }
                .offset(x: ribbon.midPoint.x - 8, y: ribbon.midPoint.y - 6)
        }
    }

    private var agentNodesLayer: some View {
        ForEach(layout.agentNodes) { geom in
            agentNodeButton(geom)
        }
    }

    private var modelNodesLayer: some View {
        ForEach(layout.modelNodes) { geom in
            modelNodeButton(geom)
        }
    }

    private func handleNodeHover(_ target: SankeyInteractionTarget, inside: Bool) {
        if inside {
            hoveredRibbonTarget = nil
            onHover(target)
        } else {
            onEndHover(target)
        }
    }

    private func agentNodeButton(_ geom: SankeyNodeGeometry) -> some View {
        let node = geom.node
        let isHighlighted = SankeySelectionState.isAgentHighlighted(
            node.id,
            activeTarget: activeTarget,
            graph: layout.graph
        )
        let isDirectlyFocused = SankeySelectionState.isAgentDirectlyFocused(node.id, activeTarget: activeTarget)
        let isSelected = selectedAgentID == node.id || pinnedTarget == .agent(node.id)
        let isEmphasized = isDirectlyFocused || isSelected
        let totalWidth = geom.barRect.maxX - geom.labelRect.minX
        let hitHeight = max(geom.barRect.height, 24)
        let descriptor = SankeyAccessibility.agentDescriptor(
            node: node,
            totalTokens: layout.graph.totalTokens,
            isSelected: isSelected,
            chinese: chinese
        )

        return Button {
            onTapAgent(node)
        } label: {
            HStack(alignment: .center, spacing: SankeyLayoutMetrics.default.labelToBarGap) {
                agentIcon(for: node, isEmphasized: isEmphasized)
                    .frame(width: geom.labelRect.width, height: hitHeight, alignment: .center)
                nodeBar(
                    color: agentColor(for: node),
                    border: agentBarBorder(for: node),
                    height: geom.barRect.height,
                    roundedSide: .leading
                )
            }
            .frame(width: totalWidth, height: hitHeight, alignment: .trailing)
            .background {
                if isEmphasized {
                    focusHaloView(base: agentColor(for: node), isPinned: isSelected, roundedSide: .leading)
                }
            }
            .opacity(isHighlighted ? 1.0 : dimmedNodeOpacity)
        }
        .buttonStyle(.plain)
        .frame(width: totalWidth, height: hitHeight)
        .contentShape(Rectangle())
        .onHover { handleNodeHover(.agent(node.id), inside: $0) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(descriptor.label)
        .accessibilityValue(descriptor.value)
        .accessibilityHint(descriptor.hint)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        .offset(x: geom.labelRect.minX, y: geom.barRect.midY - hitHeight * 0.5)
    }

    private func modelNodeButton(_ geom: SankeyNodeGeometry) -> some View {
        let node = geom.node
        let isHighlighted = SankeySelectionState.isModelHighlighted(
            node.id,
            activeTarget: activeTarget,
            graph: layout.graph
        )
        let isDirectlyFocused = SankeySelectionState.isModelDirectlyFocused(node.id, activeTarget: activeTarget)
        let isPinned = pinnedTarget == .model(node.id)
        let totalWidth = geom.labelRect.maxX - geom.barRect.minX
        let hitHeight = max(geom.barRect.height, 24)
        let descriptor = SankeyAccessibility.modelDescriptor(
            node: node,
            totalTokens: layout.graph.totalTokens,
            isPinned: isPinned,
            chinese: chinese
        )

        return Button {
            onTapModel(node)
        } label: {
            modelNodeContent(
                geom: geom,
                isHighlighted: isHighlighted,
                isDirectlyFocused: isDirectlyFocused,
                isPinned: isPinned
            )
        }
        .buttonStyle(.plain)
        .frame(width: totalWidth, height: hitHeight)
        .contentShape(Rectangle())
        .onHover { handleNodeHover(.model(node.id), inside: $0) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(descriptor.label)
        .accessibilityValue(descriptor.value)
        .accessibilityHint(descriptor.hint)
        .accessibilityAddTraits(isPinned ? [.isButton, .isSelected] : [.isButton])
        .offset(x: geom.barRect.minX, y: geom.barRect.midY - hitHeight * 0.5)
    }

    private func drawRibbon(_ ribbon: SankeyRibbonGeometry, in context: inout GraphicsContext) {
        let isHighlighted = SankeySelectionState.isFlowHighlighted(ribbon.flow, activeTarget: activeTarget)
        let isDirect = activeTarget == .flow(agentID: ribbon.flow.agentID, modelID: ribbon.flow.modelID)
        let opacity = ribbonOpacity(isHighlighted: isHighlighted, isDirect: isDirect)

        let sourceColor = agentColor(forID: ribbon.flow.agentID)
        let targetColor = modelColor(forID: ribbon.flow.modelID)
        let gradient = Gradient(colors: [sourceColor.opacity(opacity), targetColor.opacity(opacity)])
        let shading = GraphicsContext.Shading.linearGradient(
            gradient,
            startPoint: CGPoint(x: ribbon.startX, y: ribbon.midPoint.y),
            endPoint: CGPoint(x: ribbon.endX, y: ribbon.midPoint.y)
        )

        let bezierShape = ribbonPath(for: ribbon)
        context.fill(bezierShape, with: shading)

        if contrast == .increased, isHighlighted {
            context.stroke(
                bezierShape,
                with: .color(Color.primary.opacity(0.65)),
                lineWidth: 1.0
            )
        }
    }
}
