import SwiftUI
import ZMeterCore

extension SankeyDiagramView {
    func nodeBar(color: Color, border: Color, height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 2.5, style: .continuous)
        return shape
            .fill(color)
            .overlay {
                shape.strokeBorder(border, lineWidth: contrast == .increased ? 1.0 : 0.6)
            }
            .frame(width: SankeyLayoutMetrics.default.nodeBarWidth, height: height)
    }

    @ViewBuilder
    func agentIcon(for node: SankeyNode, isEmphasized: Bool) -> some View {
        let ring = isEmphasized
            ? agentColor(for: node).opacity(colorScheme == .dark ? 0.85 : 0.72)
            : Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.12)
        if node.isTail {
            ZStack {
                Circle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.09))
                Circle()
                    .strokeBorder(ring, lineWidth: isEmphasized ? 1.0 : 0.6)
                if node.id == SankeyGraph.unattributedAgentID {
                    Image(systemName: "questionmark")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                } else if node.tailCount > 0 {
                    Text("+\(node.tailCount)")
                        .font(.system(size: 8, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Image(systemName: "square.grid.2x2.fill")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 18, height: 18)
        } else {
            AgentIconView(clientID: node.id, size: 18, ringColor: ring)
        }
    }

    @ViewBuilder
    var inlineAgentReadoutsLayer: some View {
        let readouts = SankeyFlowReadout.inlineAgentReadouts(for: activeTarget, layout: layout)
        if !readouts.isEmpty {
            let pillFill = colorScheme == .dark
                ? Color.black.opacity(0.66)
                : Color.white.opacity(0.88)
            let pillStroke = Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10)
            ForEach(readouts) { readout in
                Text(readout.text)
                    .font(.system(size: 8.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.primary.opacity(colorScheme == .dark ? 0.94 : 0.88))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1.5)
                    .background {
                        Capsule()
                            .fill(pillFill)
                            .overlay {
                                Capsule().strokeBorder(pillStroke, lineWidth: 0.5)
                            }
                    }
                    .frame(
                        width: max(0, layout.ribbonZoneMaxX - layout.ribbonZoneMinX - 10),
                        alignment: .leading
                    )
                    .position(
                        x: layout.ribbonZoneMinX + 5 + max(0, layout.ribbonZoneMaxX - layout.ribbonZoneMinX - 10) * 0.5,
                        y: readout.centerY
                    )
                    .allowsHitTesting(false)
            }
        }
    }

    func modelNodeContent(
        geom: SankeyNodeGeometry,
        isHighlighted: Bool,
        isDirectlyFocused: Bool,
        isPinned: Bool
    ) -> some View {
        let node = geom.node
        let isEmphasized = isDirectlyFocused || isPinned
        let totalWidth = geom.labelRect.maxX - geom.barRect.minX
        let hitHeight = max(geom.barRect.height, 24)
        let flowReadout = SankeyFlowReadout.modelSubtitleReadout(
            for: node.id,
            activeTarget: activeTarget,
            graph: layout.graph
        )
        return HStack(alignment: .center, spacing: SankeyLayoutMetrics.default.labelToBarGap) {
            nodeBar(
                color: modelColor(for: node),
                border: modelBarBorder(isPinned: isPinned, isFocused: isDirectlyFocused),
                height: geom.barRect.height
            )
            HStack(alignment: .center, spacing: 4) {
                modelLeadingBadge(for: node)
                modelLabelView(
                    node: node,
                    barHeight: geom.barRect.height,
                    isPinned: isPinned,
                    isActive: isEmphasized || (activeTarget != nil && isHighlighted),
                    flowReadout: flowReadout
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: totalWidth, height: hitHeight, alignment: .leading)
        .background {
            if isEmphasized {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(focusHaloColor(base: modelColor(for: node), isPinned: isPinned))
                    .padding(.horizontal, -2)
            }
        }
        .opacity(isHighlighted ? 1.0 : dimmedNodeOpacity)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    func modelLabelView(
        node: SankeyNode,
        barHeight: CGFloat,
        isPinned: Bool,
        isActive: Bool,
        flowReadout: String?
    ) -> some View {
        let split = SankeyModelLabel.forNode(node)
        let titleFont = isActive ? ZType.microSemibold : ZType.microMedium
        if let flowReadout, barHeight >= 21 {
            VStack(alignment: .leading, spacing: 0.5) {
                Text(split.primary)
                    .font(titleFont)
                    .foregroundStyle(isPinned ? Color.accentColor : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(flowReadout)
                    .font(.system(size: 8.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.accentColor.opacity(colorScheme == .dark ? 0.95 : 0.92))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if let subtitle = split.subtitle, barHeight >= 21 {
            VStack(alignment: .leading, spacing: 0.5) {
                Text(split.primary)
                    .font(titleFont)
                    .foregroundStyle(isPinned ? Color.accentColor : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(subtitle)
                    .font(.system(size: 8.5, weight: .regular))
                    .foregroundStyle(isPinned ? Color.accentColor.opacity(0.82) : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(node.label)
                .font(titleFont)
                .foregroundStyle(isPinned ? Color.accentColor : Color.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    func focusHaloColor(base: Color, isPinned: Bool) -> Color {
        if isPinned {
            return Color.accentColor.opacity(colorScheme == .dark ? 0.16 : 0.10)
        }
        return base.opacity(colorScheme == .dark ? 0.14 : 0.09)
    }

    @ViewBuilder
    func modelLeadingBadge(for node: SankeyNode) -> some View {
        if node.isTail {
            Circle()
                .fill(Color.secondary.opacity(colorScheme == .dark ? 0.45 : 0.35))
                .frame(width: 5, height: 5)
        } else if let iconID = ModelColor.iconClientID(for: node.id) {
            let ring = Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
            AgentIconView(clientID: iconID, size: 10, ringColor: ring)
        } else {
            Circle()
                .fill(modelColor(for: node))
                .frame(width: 5, height: 5)
        }
    }

    func ribbonPath(for ribbon: SankeyRibbonGeometry) -> Path {
        let ctrl1X = ribbon.startX + ribbon.controlOffsetX
        let ctrl2X = ribbon.endX - ribbon.controlOffsetX
        var bezier = Path()
        bezier.move(to: CGPoint(x: ribbon.startX, y: ribbon.sourceTopY))
        bezier.addCurve(
            to: CGPoint(x: ribbon.endX, y: ribbon.targetTopY),
            control1: CGPoint(x: ctrl1X, y: ribbon.sourceTopY),
            control2: CGPoint(x: ctrl2X, y: ribbon.targetTopY)
        )
        bezier.addLine(to: CGPoint(x: ribbon.endX, y: ribbon.targetBottomY))
        bezier.addCurve(
            to: CGPoint(x: ribbon.startX, y: ribbon.sourceBottomY),
            control1: CGPoint(x: ctrl2X, y: ribbon.targetBottomY),
            control2: CGPoint(x: ctrl1X, y: ribbon.sourceBottomY)
        )
        bezier.closeSubpath()
        return bezier
    }

    func ribbonOpacity(isHighlighted: Bool, isDirect: Bool) -> Double {
        if activeTarget == nil {
            if contrast == .increased { return colorScheme == .dark ? 0.62 : 0.58 }
            return colorScheme == .dark ? 0.46 : 0.40
        }
        if isHighlighted {
            if contrast == .increased { return 0.94 }
            if isDirect { return colorScheme == .dark ? 0.90 : 0.86 }
            return colorScheme == .dark ? 0.82 : 0.78
        }
        return contrast == .increased ? 0.13 : (colorScheme == .dark ? 0.08 : 0.07)
    }

    var dimmedNodeOpacity: Double {
        contrast == .increased ? 0.42 : 0.28
    }

    func agentColor(for node: SankeyNode) -> Color {
        node.isTail ? tailNeutralColor : AgentStyle.color(for: node.id)
    }

    func agentColor(forID id: String) -> Color {
        if id == SankeyGraph.otherAgentID || id == SankeyGraph.unattributedAgentID {
            return tailNeutralColor
        }
        return AgentStyle.color(for: id)
    }

    func modelColor(for node: SankeyNode) -> Color {
        node.isTail ? tailNeutralColor : (modelColors[node.id] ?? ModelColor.color(for: node.id))
    }

    func modelColor(forID id: String) -> Color {
        if id == SankeyGraph.otherModelID { return tailNeutralColor }
        return modelColors[id] ?? ModelColor.color(for: id)
    }

    var tailNeutralColor: Color {
        colorScheme == .dark
            ? Color(red: 0.48, green: 0.52, blue: 0.59)
            : Color(red: 0.52, green: 0.56, blue: 0.63)
    }

    func agentBarBorder(for node: SankeyNode, isSelected: Bool, isFocused: Bool) -> Color {
        if isSelected { return Color.accentColor }
        if isFocused { return Color.primary.opacity(colorScheme == .dark ? 0.55 : 0.42) }
        if contrast == .increased { return Color.primary.opacity(0.45) }
        if node.isTail { return Color.primary.opacity(0.14) }
        return AgentStyle.swatchBorder(for: node.id, colorScheme: colorScheme)
    }

    func modelBarBorder(isPinned: Bool, isFocused: Bool) -> Color {
        if isPinned { return Color.accentColor }
        if isFocused { return Color.primary.opacity(colorScheme == .dark ? 0.55 : 0.42) }
        if contrast == .increased { return Color.primary.opacity(0.45) }
        return .clear
    }

    func agentTooltip(_ node: SankeyNode) -> String {
        let share = DashboardView.shareText(node.tokens, of: layout.graph.totalTokens)
        let modelCount = node.connectedIDs.count
        let modelUnit = chinese ? "个模型" : (modelCount == 1 ? "model" : "models")
        let header = "\(node.label) · \(share) · \(modelCount) \(modelUnit)"
        let breakdown = DashboardView.formatTokenBreakdownTooltip(
            total: node.tokens,
            input: node.breakdown.input,
            output: node.breakdown.output,
            cacheRead: node.breakdown.cacheRead,
            cacheWrite: node.breakdown.cacheWrite,
            reasoning: node.breakdown.reasoning,
            chinese: chinese
        )
        return "\(header)\n\(breakdown)"
    }

    func modelTooltip(_ node: SankeyNode) -> String {
        let share = DashboardView.shareText(node.tokens, of: layout.graph.totalTokens)
        let agentNames = node.connectedIDs.prefix(4).map {
            layout.graph.agent(id: $0)?.label ?? AgentStyle.displayName(for: $0)
        }
        var lines = ["\(node.label) · \(share)"]
        if !agentNames.isEmpty {
            lines.append(agentNames.joined(separator: " · "))
        }
        lines.append(DashboardView.formatTokenBreakdownTooltip(
            total: node.tokens,
            input: node.breakdown.input,
            output: node.breakdown.output,
            cacheRead: node.breakdown.cacheRead,
            cacheWrite: node.breakdown.cacheWrite,
            reasoning: node.breakdown.reasoning,
            chinese: chinese
        ))
        return lines.joined(separator: "\n")
    }
}
