import AppKit
import SwiftUI
import ZMeterCore

private struct AgentChipFramePreferenceKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

struct AgentFilterBar: View {
    let period: PeriodSnapshot
    let agentTotals: [ModelSegment]
    let activeAgent: String?
    let onSelectAgent: (String?) -> Void

    @State private var hoveredAgentID: String?
    @FocusState private var focusedAgentID: String?
    @State private var chipFrames: [String: CGRect] = [:]
    @State private var containerWidth: CGFloat = AgentFilterLayout.defaultAvailableWidth
    private let initialFocusedAgentID: String?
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
        self.initialFocusedAgentID = initialFocusedAgentID
    }

    var body: some View {
        let partition = AgentFilterLayout.partition(agentTotals: agentTotals, activeAgent: activeAgent)
        let allTokens = agentTotals.reduce(0) { $0 + $1.tokens }
        let resolvedFocus = focusedAgentID ?? initialFocusedAgentID
        let previewID = AgentFilterLayout.previewAgentID(
            hoveredAgentID: hoveredAgentID,
            focusedAgentID: resolvedFocus,
            activeAgent: activeAgent,
            visible: partition.visible
        )
        let previewSegment = previewID.flatMap { id in partition.visible.first { $0.model == id } }

        HStack(alignment: .center, spacing: AgentFilterLayout.itemSpacing) {
            allButton
            ForEach(partition.visible) { agentSeg in
                chipView(for: agentSeg, allTokens: allTokens, isFocused: resolvedFocus == agentSeg.model)
            }
            if !partition.overflow.isEmpty {
                overflowMenu(partition.overflow)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 1)
        .coordinateSpace(name: "AgentFilterBar")
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { containerWidth = max(proxy.size.width, AgentFilterLayout.defaultAvailableWidth) }
                    .onChange(of: proxy.size.width) { width in
                        if width > 0 { containerWidth = width }
                    }
            }
        }
        .onPreferenceChange(AgentChipFramePreferenceKey.self) { chipFrames = $0 }
        .overlay(alignment: .topLeading) {
            if let seg = previewSegment {
                floatingPreview(for: seg, partition: partition, allTokens: allTokens)
            }
        }
        .zIndex(previewSegment == nil ? 0 : 10)
        .animation(ZMotion.micro(reduceMotion: reduceMotion), value: previewID)
        .onChange(of: period.period) { _ in clearTransientState() }
        .onChange(of: period.offset) { _ in clearTransientState() }
        .onChange(of: partition.visible) { visible in
            if let hovered = hoveredAgentID, !visible.contains(where: { $0.model == hovered }) {
                hoveredAgentID = nil
            }
            if let focused = focusedAgentID, !visible.contains(where: { $0.model == focused }) {
                focusedAgentID = nil
            }
        }
    }

    private func clearTransientState() {
        hoveredAgentID = nil
        focusedAgentID = nil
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

    private func chipView(for agentSeg: ModelSegment, allTokens: Int, isFocused: Bool) -> some View {
        let isSelected = activeAgent == agentSeg.model
        let displayName = AgentStyle.displayName(for: agentSeg.model)
        return AgentFilterChip(
            clientID: agentSeg.model,
            displayName: displayName,
            isSelected: isSelected,
            isExpanded: isSelected,
            isHighlighted: isFocused && !isSelected,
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
                    key: AgentChipFramePreferenceKey.self,
                    value: [agentSeg.model: proxy.frame(in: .named("AgentFilterBar"))]
                )
            }
        }
    }

    private func floatingPreview(
        for agentSeg: ModelSegment,
        partition: AgentFilterLayout.Partition,
        allTokens: Int
    ) -> some View {
        let text = previewText(for: agentSeg, allTokens: allTokens)
        let effectiveWidth = containerWidth > 0 ? containerWidth : AgentFilterLayout.defaultAvailableWidth
        let measuredPillWidth = ceil(AgentFilterLayout.measureTextWidth(text, weight: .medium))
            + AgentFilterLayout.floatingPreviewHorizontalPadding * 2 + 2
        let pillWidth = min(measuredPillWidth, effectiveWidth)
        let fallbackFrames = AgentFilterLayout.chipFrames(partition: partition, activeAgent: activeAgent)
        let anchorRect = chipFrames[agentSeg.model] ?? fallbackFrames[agentSeg.model] ?? .zero
        let originX = AgentFilterLayout.clampedPreviewOriginX(
            anchorCenterX: anchorRect.midX,
            pillWidth: pillWidth,
            containerWidth: effectiveWidth
        )
        let fill: Color = colorScheme == .dark
            ? Color(white: 0.18).opacity(0.96)
            : Color(nsColor: .controlBackgroundColor).opacity(0.98)
        let border = Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.12)

        return Text(text)
            .font(ZType.microMedium.monospacedDigit())
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, AgentFilterLayout.floatingPreviewHorizontalPadding)
            .frame(height: AgentFilterLayout.floatingPreviewHeight)
            .frame(maxWidth: effectiveWidth)
            .background(fill, in: Capsule())
            .overlay { Capsule().strokeBorder(border, lineWidth: 0.5) }
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.12), radius: 6, y: 2)
            .fixedSize()
            .offset(x: originX, y: -(AgentFilterLayout.floatingPreviewHeight + AgentFilterLayout.floatingPreviewGap))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(
                ZMotion.shouldReduce(reduceMotion)
                    ? .identity
                    : .opacity.combined(with: .offset(y: 3))
            )
    }

    private func previewText(for agentSeg: ModelSegment, allTokens: Int) -> String {
        let displayName = AgentStyle.displayName(for: agentSeg.model)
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
        .accessibilityLabel(AgentFilterLayout.overflowAccessibilityLabel(count: overflow.count))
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
    var isHighlighted: Bool = false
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
        .buttonStyle(
            AgentFilterChipButtonStyle(
                isSelected: isSelected,
                isHighlighted: isHighlighted,
                onHoverChanged: onHoverChanged
            )
        )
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
    let isHighlighted: Bool
    let onHoverChanged: (Bool) -> Void

    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let activeHighlight = hovering || isHighlighted
        let restFill = colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.045)
        let hoverFill = colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.08)
        let fill: Color = isSelected
            ? Color.accentColor.opacity(configuration.isPressed ? 0.80 : 0.92)
            : (configuration.isPressed ? hoverFill : (activeHighlight ? hoverFill : restFill))
        let border: Color = isSelected
            ? Color.accentColor.opacity(0.55)
            : Color.primary.opacity(activeHighlight ? 0.22 : 0.08)

        configuration.label
            .foregroundStyle(isSelected ? Color.white : (activeHighlight ? Color.primary : Color.secondary))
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
