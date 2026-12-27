import SwiftUI
import ZMeterCore

/// Vertical Sankey node bar with rounded outer corners and crisp square ribbon-facing
/// corners so cubic Bézier ribbons fuse seamlessly into the bar with zero step or seam.
struct SankeyBarShape: InsettableShape {
    enum RoundedSide {
        case leading
        case trailing
    }

    let roundedSide: RoundedSide
    let cornerRadius: CGFloat
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> SankeyBarShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let insetRect = rect.insetBy(dx: insetAmount, dy: insetAmount)
        let radius = max(0, min(cornerRadius - insetAmount, min(insetRect.width, insetRect.height * 0.5)))
        var path = Path()
        switch roundedSide {
        case .leading:
            path.move(to: CGPoint(x: insetRect.maxX, y: insetRect.minY))
            path.addLine(to: CGPoint(x: insetRect.minX + radius, y: insetRect.minY))
            path.addQuadCurve(
                to: CGPoint(x: insetRect.minX, y: insetRect.minY + radius),
                control: CGPoint(x: insetRect.minX, y: insetRect.minY)
            )
            path.addLine(to: CGPoint(x: insetRect.minX, y: insetRect.maxY - radius))
            path.addQuadCurve(
                to: CGPoint(x: insetRect.minX + radius, y: insetRect.maxY),
                control: CGPoint(x: insetRect.minX, y: insetRect.maxY)
            )
            path.addLine(to: CGPoint(x: insetRect.maxX, y: insetRect.maxY))
        case .trailing:
            path.move(to: CGPoint(x: insetRect.minX, y: insetRect.minY))
            path.addLine(to: CGPoint(x: insetRect.maxX - radius, y: insetRect.minY))
            path.addQuadCurve(
                to: CGPoint(x: insetRect.maxX, y: insetRect.minY + radius),
                control: CGPoint(x: insetRect.maxX, y: insetRect.minY)
            )
            path.addLine(to: CGPoint(x: insetRect.maxX, y: insetRect.maxY - radius))
            path.addQuadCurve(
                to: CGPoint(x: insetRect.maxX - radius, y: insetRect.maxY),
                control: CGPoint(x: insetRect.maxX, y: insetRect.maxY)
            )
            path.addLine(to: CGPoint(x: insetRect.minX, y: insetRect.maxY))
        }
        path.closeSubpath()
        return path
    }
}

extension SankeyDiagramView {
    func nodeBar(
        color: Color,
        border: Color,
        height: CGFloat,
        roundedSide: SankeyBarShape.RoundedSide
    ) -> some View {
        let shape = SankeyBarShape(roundedSide: roundedSide, cornerRadius: 2.5)
        return shape
            .fill(color)
            .overlay {
                if border != .clear {
                    shape.strokeBorder(border, lineWidth: contrast == .increased ? 1.0 : 0.6)
                }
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
            let readoutZoneWidth = max(0, layout.ribbonZoneMaxX - layout.ribbonZoneMinX - 12)
            ForEach(readouts) { readout in
                inlineReadoutPill(
                    text: readout.text,
                    share: readout.share,
                    zoneWidth: readoutZoneWidth,
                    alignment: .leading,
                    centerY: readout.centerY
                )
            }
        }
    }

    @ViewBuilder
    var inlineModelReadoutsLayer: some View {
        let readouts = SankeyFlowReadout.inlineModelReadouts(for: activeTarget, layout: layout)
        if !readouts.isEmpty {
            let readoutZoneWidth = max(0, layout.ribbonZoneMaxX - layout.ribbonZoneMinX - 12)
            ForEach(readouts) { readout in
                inlineReadoutPill(
                    text: readout.text,
                    share: readout.share,
                    zoneWidth: readoutZoneWidth,
                    alignment: .trailing,
                    centerY: readout.centerY
                )
            }
        }
    }

    private func inlineReadoutPill(
        text: String,
        share: Double,
        zoneWidth: CGFloat,
        alignment: Alignment,
        centerY: CGFloat
    ) -> some View {
        let pillFill = colorScheme == .dark
            ? Color(red: 0.11, green: 0.12, blue: 0.14).opacity(0.84)
            : Color.white.opacity(0.90)
        let pillStroke = colorScheme == .dark
            ? Color.white.opacity(0.12)
            : Color.black.opacity(0.08)
        let shadowOpacity: Double = colorScheme == .dark ? 0.28 : 0.08
        let textOpacity: Double = share < 0.01 ? 0.72 : (colorScheme == .dark ? 0.94 : 0.88)
        return Text(text)
            .font(.system(size: 8.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(Color.primary.opacity(textOpacity))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background {
                Capsule()
                    .fill(pillFill)
                    .overlay {
                        Capsule().strokeBorder(pillStroke, lineWidth: 0.5)
                    }
                    .shadow(color: Color.black.opacity(shadowOpacity), radius: 2.5, y: 1)
            }
            .frame(width: zoneWidth, alignment: alignment)
            .position(
                x: layout.ribbonZoneMinX + 6 + zoneWidth * 0.5,
                y: centerY
            )
            .allowsHitTesting(false)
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
        return HStack(alignment: .center, spacing: SankeyLayoutMetrics.default.labelToBarGap) {
            nodeBar(
                color: modelColor(for: node),
                border: modelBarBorder(),
                height: geom.barRect.height,
                roundedSide: .trailing
            )
            modelLabelView(
                node: node,
                barHeight: geom.barRect.height,
                isPinned: isPinned,
                isActive: isEmphasized || (activeTarget != nil && isHighlighted)
            )
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(width: totalWidth, height: hitHeight, alignment: .leading)
        .background {
            if isEmphasized {
                focusHaloView(base: modelColor(for: node), isPinned: isPinned, roundedSide: .trailing)
                    .padding(.trailing, -4)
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
        isActive: Bool
    ) -> some View {
        let split = SankeyModelLabel.forNode(node)
        let titleFont = isActive ? ZType.microSemibold : ZType.microMedium
        if let subtitle = split.subtitle, barHeight >= 21 {
            VStack(alignment: .trailing, spacing: 1) {
                Text(split.primary)
                    .font(titleFont)
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(subtitle)
                    .font(.system(size: 8.5, weight: .regular))
                    .foregroundStyle(isPinned ? Color.primary.opacity(0.72) : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .multilineTextAlignment(.trailing)
        } else {
            Text(node.label)
                .font(titleFont)
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.86)
                .allowsTightening(true)
                .truncationMode(.middle)
                .multilineTextAlignment(.trailing)
        }
    }

    func focusHaloView(
        base: Color,
        isPinned: Bool,
        roundedSide: SankeyBarShape.RoundedSide
    ) -> some View {
        let shape = SankeyBarShape(roundedSide: roundedSide, cornerRadius: 7)
        let fillColor = isPinned
            ? Color.accentColor.opacity(colorScheme == .dark ? 0.13 : 0.08)
            : base.opacity(colorScheme == .dark ? 0.11 : 0.07)
        return shape
            .fill(fillColor)
            .padding(.vertical, -1.5)
    }

    func ribbonPath(for ribbon: SankeyRibbonGeometry) -> Path {
        let tuck: CGFloat = 0.75
        let ctrl1X = ribbon.startX + ribbon.controlOffsetX
        let ctrl2X = ribbon.endX - ribbon.controlOffsetX
        var bezier = Path()
        bezier.move(to: CGPoint(x: ribbon.startX - tuck, y: ribbon.sourceTopY))
        bezier.addLine(to: CGPoint(x: ribbon.startX, y: ribbon.sourceTopY))
        bezier.addCurve(
            to: CGPoint(x: ribbon.endX, y: ribbon.targetTopY),
            control1: CGPoint(x: ctrl1X, y: ribbon.sourceTopY),
            control2: CGPoint(x: ctrl2X, y: ribbon.targetTopY)
        )
        bezier.addLine(to: CGPoint(x: ribbon.endX + tuck, y: ribbon.targetTopY))
        bezier.addLine(to: CGPoint(x: ribbon.endX + tuck, y: ribbon.targetBottomY))
        bezier.addLine(to: CGPoint(x: ribbon.endX, y: ribbon.targetBottomY))
        bezier.addCurve(
            to: CGPoint(x: ribbon.startX, y: ribbon.sourceBottomY),
            control1: CGPoint(x: ctrl2X, y: ribbon.targetBottomY),
            control2: CGPoint(x: ctrl1X, y: ribbon.sourceBottomY)
        )
        bezier.addLine(to: CGPoint(x: ribbon.startX - tuck, y: ribbon.sourceBottomY))
        bezier.closeSubpath()
        return bezier
    }

    func ribbonOpacity(isHighlighted: Bool, isDirect: Bool) -> Double {
        if activeTarget == nil {
            if contrast == .increased { return colorScheme == .dark ? 0.62 : 0.58 }
            return colorScheme == .dark ? 0.48 : 0.40
        }
        if isHighlighted {
            if contrast == .increased { return 0.94 }
            if isDirect { return colorScheme == .dark ? 0.96 : 0.94 }
            return colorScheme == .dark ? 0.88 : 0.84
        }
        return contrast == .increased ? 0.13 : (colorScheme == .dark ? 0.06 : 0.055)
    }

    var dimmedNodeOpacity: Double {
        contrast == .increased ? 0.42 : 0.26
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

    func agentBarBorder(for node: SankeyNode) -> Color {
        if contrast == .increased { return Color.primary.opacity(0.45) }
        if node.isTail { return .clear }
        return AgentStyle.swatchBorder(for: node.id, colorScheme: colorScheme)
    }

    func modelBarBorder() -> Color {
        if contrast == .increased { return Color.primary.opacity(0.45) }
        return .clear
    }
}
