import AppKit
import SwiftUI
import ZMeterCore

enum AgentFilterLayout {
    static let pillHeight: CGFloat = 22
    static let iconSize: CGFloat = 14
    static let iconLeadingPadding: CGFloat = 4
    static let expandedTrailingPadding: CGFloat = 8
    static let iconLabelSpacing: CGFloat = 4
    static let itemSpacing: CGFloat = 5
    static let maxExpandedLabelWidth: CGFloat = 112
    static let collapsedChipWidth: CGFloat = iconSize + iconLeadingPadding * 2
    static let defaultAvailableWidth: CGFloat =
        ZMetrics.popoverWidth - ZMetrics.contentPadding * 2 - ZMetrics.cardPadding * 2

    struct Partition: Equatable {
        let visible: [ModelSegment]
        let overflow: [ModelSegment]
    }

    static func measureTextWidth(_ text: String, weight: NSFont.Weight = .semibold) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 10, weight: weight)
        return NSAttributedString(string: text, attributes: [.font: font]).size().width
    }

    static func expansionDelta(
        for displayName: String,
        measureWidth: (String) -> CGFloat = { measureTextWidth($0) }
    ) -> CGFloat {
        let labelWidth = min(ceil(measureWidth(displayName)) + 2, maxExpandedLabelWidth)
        return iconLabelSpacing + labelWidth + (expandedTrailingPadding - iconLeadingPadding)
    }

    static func allPillWidth(
        label: String,
        measureWidth: (String) -> CGFloat = { measureTextWidth($0) }
    ) -> CGFloat {
        ceil(measureWidth(label)) + 18
    }

    static func overflowPillWidth(
        count: Int,
        measureWidth: (String) -> CGFloat = { measureTextWidth($0) }
    ) -> CGFloat {
        ceil(measureWidth("+\(count)")) + 30
    }

    static func partition(
        agentTotals: [ModelSegment],
        activeAgent: String?,
        allLabel: String = L("All"),
        availableWidth: CGFloat = defaultAvailableWidth,
        measureWidth: (String) -> CGFloat = { measureTextWidth($0) }
    ) -> Partition {
        let initialCount = fitCount(
            for: agentTotals,
            allLabel: allLabel,
            availableWidth: availableWidth,
            measureWidth: measureWidth
        )
        let ordered: [ModelSegment]
        let finalCount: Int
        if let active = activeAgent,
           let idx = agentTotals.firstIndex(where: { $0.model == active }),
           idx >= initialCount
        {
            var reordered = agentTotals
            let chosen = reordered.remove(at: idx)
            reordered.insert(chosen, at: 0)
            ordered = reordered
            finalCount = fitCount(
                for: reordered,
                allLabel: allLabel,
                availableWidth: availableWidth,
                measureWidth: measureWidth
            )
        } else {
            ordered = agentTotals
            finalCount = initialCount
        }
        return Partition(
            visible: Array(ordered.prefix(finalCount)),
            overflow: Array(ordered.dropFirst(finalCount))
        )
    }

    private static func fitCount(
        for ordered: [ModelSegment],
        allLabel: String,
        availableWidth: CGFloat,
        measureWidth: (String) -> CGFloat
    ) -> Int {
        guard !ordered.isEmpty else { return 0 }
        let allWidth = allPillWidth(label: allLabel, measureWidth: measureWidth)
        for count in stride(from: ordered.count, through: 1, by: -1) {
            let visibleSlice = ordered.prefix(count)
            let overflowCount = ordered.count - count
            let overflowSlot = overflowCount > 0
                ? (itemSpacing + overflowPillWidth(count: overflowCount, measureWidth: measureWidth))
                : 0
            let collapsedTotal = allWidth + CGFloat(count) * (itemSpacing + collapsedChipWidth) + overflowSlot
            let maxDelta = visibleSlice.map {
                expansionDelta(for: AgentStyle.displayName(for: $0.model), measureWidth: measureWidth)
            }.max() ?? 0
            if collapsedTotal + maxDelta <= availableWidth {
                return count
            }
        }
        return 1
    }
}

struct AgentFilterBar: View {
    let period: PeriodSnapshot
    let agentTotals: [ModelSegment]
    let activeAgent: String?
    let onSelectAgent: (String?) -> Void

    @State private var hoveredAgentID: String?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        period: PeriodSnapshot,
        agentTotals: [ModelSegment],
        activeAgent: String?,
        onSelectAgent: @escaping (String?) -> Void,
        initialHoveredAgentID: String? = nil
    ) {
        self.period = period
        self.agentTotals = agentTotals
        self.activeAgent = activeAgent
        self.onSelectAgent = onSelectAgent
        _hoveredAgentID = State(initialValue: initialHoveredAgentID)
    }

    var body: some View {
        let partition = AgentFilterLayout.partition(agentTotals: agentTotals, activeAgent: activeAgent)
        let allTokens = agentTotals.reduce(0) { $0 + $1.tokens }

        HStack(alignment: .center, spacing: AgentFilterLayout.itemSpacing) {
            allButton
            ForEach(partition.visible) { agentSeg in
                chipView(for: agentSeg, allTokens: allTokens)
            }
            if !partition.overflow.isEmpty {
                overflowMenu(partition.overflow)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 1)
        .onChange(of: period.period) { _ in hoveredAgentID = nil }
        .onChange(of: period.offset) { _ in hoveredAgentID = nil }
        .onChange(of: partition.visible) { visible in
            if let hovered = hoveredAgentID, !visible.contains(where: { $0.model == hovered }) {
                hoveredAgentID = nil
            }
        }
    }

    private var allButton: some View {
        Button {
            onSelectAgent(nil)
        } label: {
            Text(L("All"))
                .font(activeAgent == nil ? ZType.microSemibold : ZType.microMedium)
                .lineLimit(1)
                .frame(height: AgentFilterLayout.pillHeight - 7)
        }
        .buttonStyle(FilterPillButtonStyle(isSelected: activeAgent == nil))
        .fixedSize()
    }

    private func chipView(for agentSeg: ModelSegment, allTokens: Int) -> some View {
        let isSelected = activeAgent == agentSeg.model
        let isExpanded = hoveredAgentID == agentSeg.model
        let displayName = AgentStyle.displayName(for: agentSeg.model)
        return AgentFilterChip(
            clientID: agentSeg.model,
            displayName: displayName,
            isSelected: isSelected,
            isExpanded: isExpanded,
            tooltip: chipTooltip(for: agentSeg, displayName: displayName, allTokens: allTokens),
            onTap: {
                onSelectAgent(isSelected ? nil : agentSeg.model)
            },
            onHoverChanged: { inside in
                withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                    if inside {
                        hoveredAgentID = agentSeg.model
                    } else if hoveredAgentID == agentSeg.model {
                        hoveredAgentID = nil
                    }
                }
            }
        )
    }

    private func chipTooltip(for agentSeg: ModelSegment, displayName: String, allTokens: Int) -> String {
        let modelCount = period.modelsByAgent[agentSeg.model]?.count ?? 0
        let share = DashboardView.shareText(agentSeg.tokens, of: allTokens)
        let modelUnit = prefersChinese ? "个模型" : (modelCount == 1 ? "model" : "models")
        return "\(displayName) · \(Fmt.tokens(agentSeg.tokens)) (\(share)) · \(modelCount) \(modelUnit)"
    }

    private func overflowMenu(_ overflow: [ModelSegment]) -> some View {
        let overflowActive = activeAgent.map { id in overflow.contains { $0.model == id } } ?? false
        let fill: Color = overflowActive
            ? Color.accentColor.opacity(0.92)
            : (colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.045))
        return Menu {
            if activeAgent != nil {
                Button { onSelectAgent(nil) } label: { Text(L("All")) }
                Divider()
            }
            ForEach(overflow) { agentSeg in
                overflowMenuItem(for: agentSeg)
            }
        } label: {
            HStack(spacing: 3) {
                Text("+\(overflow.count)")
                    .font(ZType.microMedium.monospacedDigit())
                Image(systemName: "chevron.down")
                    .font(.system(size: 7.5, weight: .semibold))
            }
            .foregroundStyle(overflowActive ? Color.white : Color.secondary)
            .padding(.horizontal, 8)
            .frame(height: AgentFilterLayout.pillHeight)
            .background(fill, in: Capsule())
            .overlay {
                Capsule().strokeBorder(Color.primary.opacity(overflowActive ? 0.25 : 0.08), lineWidth: 0.5)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(overflow.map { AgentStyle.displayName(for: $0.model) }.joined(separator: " · "))
    }

    @ViewBuilder
    private func overflowMenuItem(for agentSeg: ModelSegment) -> some View {
        let labelText = "\(AgentStyle.displayName(for: agentSeg.model)) · \(Fmt.tokens(agentSeg.tokens))"
        Button {
            onSelectAgent(agentSeg.model)
        } label: {
            if activeAgent == agentSeg.model {
                Label(labelText, systemImage: "checkmark")
            } else {
                Text(labelText)
            }
        }
    }
}

struct AgentFilterChip: View {
    let clientID: String
    let displayName: String
    let isSelected: Bool
    let isExpanded: Bool
    let tooltip: String
    let onTap: () -> Void
    let onHoverChanged: (Bool) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let ringColor = isSelected
            ? Color.white.opacity(0.35)
            : Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.12)
        let trailingPadding = isExpanded
            ? AgentFilterLayout.expandedTrailingPadding
            : AgentFilterLayout.iconLeadingPadding

        Button(action: onTap) {
            HStack(alignment: .center, spacing: AgentFilterLayout.iconLabelSpacing) {
                AgentIconView(
                    clientID: clientID,
                    size: AgentFilterLayout.iconSize,
                    ringColor: ringColor
                )
                if isExpanded {
                    expandedLabel
                        .transition(
                            ZMotion.shouldReduce(reduceMotion)
                                ? .identity
                                : .opacity.combined(with: .move(edge: .leading))
                        )
                }
            }
            .padding(.leading, AgentFilterLayout.iconLeadingPadding)
            .padding(.trailing, trailingPadding)
            .frame(height: AgentFilterLayout.pillHeight)
        }
        .buttonStyle(AgentFilterChipButtonStyle(isSelected: isSelected, onHoverChanged: onHoverChanged))
        .fixedSize()
        .help(tooltip)
        .accessibilityLabel(displayName)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    @ViewBuilder
    private var expandedLabel: some View {
        let needsCap = AgentFilterLayout.measureTextWidth(displayName) + 2 > AgentFilterLayout.maxExpandedLabelWidth
        let base = Text(displayName)
            .font(isSelected ? ZType.microSemibold : ZType.microMedium)
            .lineLimit(1)
            .truncationMode(.tail)
        if needsCap {
            base.frame(maxWidth: AgentFilterLayout.maxExpandedLabelWidth, alignment: .leading)
        } else {
            base.fixedSize()
        }
    }
}

private struct AgentFilterChipButtonStyle: ButtonStyle {
    let isSelected: Bool
    let onHoverChanged: (Bool) -> Void

    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let restFill = colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.045)
        let hoverFill = colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.08)
        let fill: Color = isSelected
            ? Color.accentColor.opacity(configuration.isPressed ? 0.80 : 0.92)
            : (configuration.isPressed ? hoverFill : (hovering ? hoverFill : restFill))
        let border: Color = isSelected
            ? Color.accentColor.opacity(0.55)
            : Color.primary.opacity(hovering ? 0.16 : 0.08)

        configuration.label
            .foregroundStyle(isSelected ? Color.white : (hovering ? Color.primary : Color.secondary))
            .background(fill, in: Capsule())
            .overlay { Capsule().strokeBorder(border, lineWidth: 0.5) }
            .clipShape(Capsule())
            .contentShape(Capsule())
            .onHover { inside in
                withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                    hovering = inside
                }
                onHoverChanged(inside)
            }
    }
}
