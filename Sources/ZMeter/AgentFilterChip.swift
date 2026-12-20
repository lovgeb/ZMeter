import SwiftUI

extension AgentFilterLayout {
    static func floatingPreviewWidth(
        for text: String,
        maxWidth: CGFloat = defaultAvailableWidth,
        measureWidth: (String) -> CGFloat = { measureTextWidth($0, weight: .medium) }
    ) -> CGFloat {
        let rawWidth = ceil(measureWidth(text)) + floatingPreviewHorizontalPadding * 2 + 2
        return min(rawWidth, maxWidth)
    }

    static func floatingPreviewOffsetX(
        anchorMidX: CGFloat,
        pillWidth: CGFloat,
        containerWidth: CGFloat
    ) -> CGFloat {
        let clampedWidth = min(pillWidth, containerWidth)
        let maxOriginX = max(0, containerWidth - clampedWidth)
        let idealOriginX = anchorMidX - clampedWidth / 2
        return min(max(idealOriginX, 0), maxOriginX)
    }
}

enum AgentFilterPreview {
    static func resolvedAgentID(
        hoveredAgentID: String?,
        focusedAgentID: String?,
        activeAgent: String?,
        visibleAgentIDs: [String]
    ) -> String? {
        let candidate = hoveredAgentID ?? focusedAgentID
        guard let candidate, candidate != activeAgent, visibleAgentIDs.contains(candidate) else {
            return nil
        }
        return candidate
    }
}

struct AgentFilterChipFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct AgentFilterBarWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = AgentFilterLayout.defaultAvailableWidth

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 {
            value = next
        }
    }
}

struct AgentFilterFloatingPreview: View {
    let text: String
    let originX: CGFloat
    let containerWidth: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let fill: Color = colorScheme == .dark
            ? Color(white: 0.19).opacity(0.96)
            : Color.white.opacity(0.96)
        let border: Color = colorScheme == .dark
            ? Color.white.opacity(0.16)
            : Color.black.opacity(0.12)
        let shadowColor: Color = colorScheme == .dark
            ? Color.black.opacity(0.35)
            : Color.black.opacity(0.14)

        Text(text)
            .font(ZType.microMedium.monospacedDigit())
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, AgentFilterLayout.floatingPreviewHorizontalPadding)
            .frame(maxWidth: containerWidth)
            .frame(height: AgentFilterLayout.floatingPreviewHeight)
            .background(fill, in: Capsule())
            .overlay {
                Capsule().strokeBorder(border, lineWidth: 0.5)
            }
            .shadow(color: shadowColor, radius: 6, y: 2)
            .offset(
                x: originX,
                y: -(AgentFilterLayout.floatingPreviewHeight + AgentFilterLayout.floatingPreviewSpacing)
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(
                ZMotion.shouldReduce(reduceMotion)
                    ? .identity
                    : .opacity.combined(with: .offset(y: 3))
            )
    }
}

struct AgentFilterChip: View {
    let clientID: String
    let displayName: String
    let isSelected: Bool
    let isFocused: Bool
    let tooltip: String
    let onTap: () -> Void
    let onHoverChanged: (Bool) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        clientID: String,
        displayName: String,
        isSelected: Bool,
        isFocused: Bool = false,
        tooltip: String,
        onTap: @escaping () -> Void,
        onHoverChanged: @escaping (Bool) -> Void
    ) {
        self.clientID = clientID
        self.displayName = displayName
        self.isSelected = isSelected
        self.isFocused = isFocused
        self.tooltip = tooltip
        self.onTap = onTap
        self.onHoverChanged = onHoverChanged
    }

    var body: some View {
        let ringColor = isSelected
            ? Color.white.opacity(0.35)
            : Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.12)
        let trailingPadding = isSelected
            ? AgentFilterLayout.expandedTrailingPadding
            : AgentFilterLayout.iconLeadingPadding

        Button(action: onTap) {
            HStack(alignment: .center, spacing: AgentFilterLayout.iconLabelSpacing) {
                AgentIconView(
                    clientID: clientID,
                    size: AgentFilterLayout.iconSize,
                    ringColor: ringColor
                )
                if isSelected {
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
            FilterPillButtonStyle(
                isSelected: isSelected,
                isFocused: isFocused,
                horizontalPadding: 0,
                verticalPadding: 0,
                clipToCapsule: true,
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
            .font(ZType.microSemibold)
            .lineLimit(1)
            .truncationMode(.tail)
        if needsCap {
            base.frame(maxWidth: AgentFilterLayout.maxExpandedLabelWidth, alignment: .leading)
        } else {
            base.fixedSize()
        }
    }
}
