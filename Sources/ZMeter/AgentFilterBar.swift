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
    static let floatingPreviewHeight: CGFloat = 20
    static let floatingPreviewSpacing: CGFloat = 5
    static let floatingPreviewHorizontalPadding: CGFloat = 8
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
            activeAgent: activeAgent,
            allLabel: allLabel,
            availableWidth: availableWidth,
            measureWidth: measureWidth
        )
        let ordered: [ModelSegment]
        let finalCount: Int
        let activeIndex = activeAgent.flatMap { active in
            agentTotals.firstIndex { $0.model == active }
        }
        if let idx = activeIndex, idx >= initialCount {
            var reordered = agentTotals
            let chosen = reordered.remove(at: idx)
            reordered.insert(chosen, at: 0)
            ordered = reordered
            finalCount = fitCount(
                for: reordered,
                activeAgent: activeAgent,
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

    /// Reserves static horizontal space for one expanded active chip within `availableWidth`
    /// so selecting any visible chip pins its label open without changing visible membership
    /// or reflowing on pointer hover.
    private static func fitCount(
        for ordered: [ModelSegment],
        activeAgent: String?,
        allLabel: String,
        availableWidth: CGFloat,
        measureWidth: (String) -> CGFloat
    ) -> Int {
        guard !ordered.isEmpty else { return 0 }
        let allWidth = allPillWidth(label: allLabel, measureWidth: measureWidth)
        let activeExpansionReserve = activeAgent.map {
            expansionDelta(for: AgentStyle.displayName(for: $0), measureWidth: measureWidth)
        } ?? 0
        for count in stride(from: ordered.count, through: 1, by: -1) {
            let visibleSlice = ordered.prefix(count)
            let overflowCount = ordered.count - count
            let overflowSlot = overflowCount > 0
                ? (itemSpacing + overflowPillWidth(count: overflowCount, measureWidth: measureWidth))
                : 0
            let collapsedTotal = allWidth + CGFloat(count) * (itemSpacing + collapsedChipWidth) + overflowSlot
            let maxVisibleDelta = visibleSlice.map {
                expansionDelta(for: AgentStyle.displayName(for: $0.model), measureWidth: measureWidth)
            }.max() ?? 0
            let staticActiveReserve = visibleSlice.contains { $0.model == activeAgent }
                ? max(maxVisibleDelta, activeExpansionReserve)
                : maxVisibleDelta
            if collapsedTotal + staticActiveReserve <= availableWidth {
                return count
            }
        }
        return 1
    }
}

struct AgentFilterBar: View {
    private static let coordinateSpaceName = "AgentFilterBarSpace"

    let period: PeriodSnapshot
    let agentTotals: [ModelSegment]
    let activeAgent: String?
    let onSelectAgent: (String?) -> Void

    @State private var hoveredAgentID: String?
    @State private var previewFocusedAgentID: String?
    @State private var chipFrames: [String: CGRect] = [:]
    @State private var barWidth: CGFloat = AgentFilterLayout.defaultAvailableWidth
    @FocusState private var focusedAgentID: String?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        period: PeriodSnapshot,
        agentTotals: [ModelSegment],
        activeAgent: String?,
        onSelectAgent: @escaping (String?) -> Void,
        initialHoveredAgentID: String? = nil,
        initialFocusedAgentID: String? = nil
    ) {
        self.period = period
        self.agentTotals = agentTotals
        self.activeAgent = activeAgent
        self.onSelectAgent = onSelectAgent
        _hoveredAgentID = State(initialValue: initialHoveredAgentID)
        _previewFocusedAgentID = State(initialValue: initialFocusedAgentID)
    }

    static func overflowAccessibilityLabel(count: Int, chinese: Bool = prefersChinese) -> String {
        if chinese {
            return "更多 \(count) 个 Agent"
        }
        return count == 1 ? "1 more agent" : "\(count) more agents"
    }

    var body: some View {
        let partition = AgentFilterLayout.partition(agentTotals: agentTotals, activeAgent: activeAgent)
        let allTokens = agentTotals.reduce(0) { $0 + $1.tokens }
        let previewAgentID = AgentFilterPreview.resolvedAgentID(
            hoveredAgentID: hoveredAgentID,
            focusedAgentID: previewFocusedAgentID,
            activeAgent: activeAgent,
            visibleAgentIDs: partition.visible.map(\.model)
        )
        let previewSegment = previewAgentID.flatMap { id in
            partition.visible.first { $0.model == id }
        }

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
        .coordinateSpace(name: Self.coordinateSpaceName)
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: AgentFilterBarWidthKey.self, value: proxy.size.width)
            }
        }
        .onPreferenceChange(AgentFilterChipFramesKey.self) { chipFrames = $0 }
        .onPreferenceChange(AgentFilterBarWidthKey.self) { barWidth = $0 }
        .overlay(alignment: .topLeading) {
            if let previewSegment {
                floatingPreviewOverlay(
                    for: previewSegment,
                    in: partition.visible,
                    allTokens: allTokens
                )
            }
        }
        .zIndex(previewSegment != nil ? 10 : 0)
        .onChange(of: focusedAgentID) { newValue in
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                previewFocusedAgentID = newValue
            }
        }
        .onChange(of: period.period) { _ in
            hoveredAgentID = nil
            previewFocusedAgentID = nil
            focusedAgentID = nil
        }
        .onChange(of: period.offset) { _ in
            hoveredAgentID = nil
            previewFocusedAgentID = nil
            focusedAgentID = nil
        }
        .onChange(of: partition.visible) { visible in
            if let hovered = hoveredAgentID, !visible.contains(where: { $0.model == hovered }) {
                hoveredAgentID = nil
            }
            if let focused = previewFocusedAgentID, !visible.contains(where: { $0.model == focused }) {
                previewFocusedAgentID = nil
            }
        }
    }

    private var allButton: some View {
        let isSelected = activeAgent == nil
        return Button {
            onSelectAgent(nil)
        } label: {
            Text(L("All"))
                .font(isSelected ? ZType.microSemibold : ZType.microMedium)
                .lineLimit(1)
                .frame(height: AgentFilterLayout.pillHeight - 7)
        }
        .buttonStyle(FilterPillButtonStyle(isSelected: isSelected))
        .fixedSize()
        .accessibilityLabel(L("All"))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    private func chipView(for agentSeg: ModelSegment, allTokens: Int) -> some View {
        let isSelected = activeAgent == agentSeg.model
        let isFocused = previewFocusedAgentID == agentSeg.model
        let displayName = AgentStyle.displayName(for: agentSeg.model)
        return AgentFilterChip(
            clientID: agentSeg.model,
            displayName: displayName,
            isSelected: isSelected,
            isFocused: isFocused,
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
        .focused($focusedAgentID, equals: agentSeg.model)
        .background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: AgentFilterChipFramesKey.self,
                    value: [agentSeg.model: proxy.frame(in: .named(Self.coordinateSpaceName))]
                )
            }
        }
    }

    private func floatingPreviewOverlay(
        for agentSeg: ModelSegment,
        in visible: [ModelSegment],
        allTokens: Int
    ) -> some View {
        let displayName = AgentStyle.displayName(for: agentSeg.model)
        let previewText = floatingPreviewText(for: agentSeg, displayName: displayName, allTokens: allTokens)
        let containerWidth = barWidth > 0 ? barWidth : AgentFilterLayout.defaultAvailableWidth
        let pillWidth = AgentFilterLayout.floatingPreviewWidth(for: previewText, maxWidth: containerWidth)
        let anchorMidX = chipFrames[agentSeg.model]?.midX ?? fallbackAnchorMidX(for: agentSeg.model, in: visible)
        let originX = AgentFilterLayout.floatingPreviewOffsetX(
            anchorMidX: anchorMidX,
            pillWidth: pillWidth,
            containerWidth: containerWidth
        )
        return AgentFilterFloatingPreview(
            text: previewText,
            originX: originX,
            containerWidth: containerWidth
        )
    }

    private func fallbackAnchorMidX(for agentID: String, in visible: [ModelSegment]) -> CGFloat {
        var cursorX = AgentFilterLayout.allPillWidth(label: L("All")) + AgentFilterLayout.itemSpacing
        for seg in visible {
            let chipWidth: CGFloat = activeAgent == seg.model
                ? AgentFilterLayout.collapsedChipWidth
                + AgentFilterLayout.expansionDelta(for: AgentStyle.displayName(for: seg.model))
                : AgentFilterLayout.collapsedChipWidth
            if seg.model == agentID {
                return cursorX + chipWidth / 2
            }
            cursorX += chipWidth + AgentFilterLayout.itemSpacing
        }
        return cursorX
    }

    private func floatingPreviewText(for agentSeg: ModelSegment, displayName: String, allTokens: Int) -> String {
        guard allTokens > 0 else { return displayName }
        let share = DashboardView.shareText(agentSeg.tokens, of: allTokens)
        return "\(displayName) · \(Fmt.tokens(agentSeg.tokens)) (\(share))"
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
        .accessibilityLabel(Self.overflowAccessibilityLabel(count: overflow.count))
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
