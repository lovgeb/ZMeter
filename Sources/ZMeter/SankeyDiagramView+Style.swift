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
    func agentIcon(for node: SankeyNode) -> some View {
        let ring = Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.12)
        if node.isTail {
            ZStack {
                Circle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.09))
                Image(systemName: node.id == SankeyGraph.unattributedAgentID
                    ? "questionmark"
                    : "square.grid.2x2.fill")
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 14, height: 14)
        } else {
            AgentIconView(clientID: node.id, size: 14, ringColor: ring)
        }
    }

    @ViewBuilder
    func modelLeadingBadge(for node: SankeyNode) -> some View {
        if node.isTail {
            Circle()
                .fill(Color.secondary.opacity(colorScheme == .dark ? 0.45 : 0.35))
                .frame(width: 5, height: 5)
        } else if let iconID = ModelColor.iconClientID(for: node.id) {
            let ring = Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
            AgentIconView(clientID: iconID, size: 11, ringColor: ring)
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
            if contrast == .increased { return colorScheme == .dark ? 0.60 : 0.56 }
            return colorScheme == .dark ? 0.44 : 0.38
        }
        if isHighlighted {
            if contrast == .increased { return 0.92 }
            if isDirect { return colorScheme == .dark ? 0.88 : 0.84 }
            return colorScheme == .dark ? 0.78 : 0.74
        }
        return contrast == .increased ? 0.14 : (colorScheme == .dark ? 0.10 : 0.09)
    }

    var dimmedNodeOpacity: Double {
        contrast == .increased ? 0.45 : 0.34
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

    func agentBarBorder(for node: SankeyNode, isSelected: Bool) -> Color {
        if isSelected { return Color.accentColor }
        if contrast == .increased { return Color.primary.opacity(0.45) }
        if node.isTail { return Color.primary.opacity(0.14) }
        return AgentStyle.swatchBorder(for: node.id, colorScheme: colorScheme)
    }

    func modelBarBorder(isPinned: Bool) -> Color {
        if isPinned { return Color.accentColor }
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
