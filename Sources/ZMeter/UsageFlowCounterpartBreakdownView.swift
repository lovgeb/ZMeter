import SwiftUI
import ZMeterCore

/// Compact counterpart breakdown list revealed inside `UsageFlowInspectorFooterView`
/// when an Agent or Model with `>= 2` connected counterparts is selected/pinned.
struct UsageFlowCounterpartBreakdownView: View {
    let rows: [SankeyCounterpartRow]
    let modelColors: [String: Color]
    let activeTarget: SankeyInteractionTarget?
    var pinnedTarget: SankeyInteractionTarget?
    var pinnedContextLabel: String?
    var isPreviewingOther: Bool = false
    var chinese: Bool = prefersChinese
    let onHoverFlow: (SankeyFlow) -> Void
    let onEndHoverFlow: (SankeyFlow) -> Void
    let onTapFlow: (SankeyFlow) -> Void
    var onUnpin: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let pinnedContextLabel {
                HStack(alignment: .center, spacing: 4) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 7.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text("\(L("Pinned", chinese: chinese)) · \(pinnedContextLabel)")
                        .font(ZType.microMedium)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if let onUnpin {
                        TreemapUnpinButton(action: onUnpin)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 1)
            }
            ForEach(rows) { row in
                rowView(row)
            }
            .opacity(isPreviewingOther ? 0.62 : 1.0)
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private func rowView(_ row: SankeyCounterpartRow) -> some View {
        if let flow = row.flow {
            let flowTarget = SankeyInteractionTarget.flow(agentID: flow.agentID, modelID: flow.modelID)
            let isPinned = pinnedTarget == flowTarget
            let isHovered = activeTarget == flowTarget
            let descriptor = SankeyAccessibility.counterpartRowDescriptor(
                row: row,
                isSelected: isPinned,
                chinese: chinese
            )
            Button {
                onTapFlow(flow)
            } label: {
                rowContent(row, isHovered: isHovered, isPinned: isPinned)
            }
            .buttonStyle(.plain)
            .onHover { inside in
                if inside {
                    onHoverFlow(flow)
                } else {
                    onEndHoverFlow(flow)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(descriptor.label)
            .accessibilityValue(descriptor.value)
            .accessibilityHint(descriptor.hint)
            .accessibilityAddTraits(isPinned ? [.isButton, .isSelected] : [.isButton])
        } else {
            let descriptor = SankeyAccessibility.overflowRowDescriptor(row: row, chinese: chinese)
            rowContent(row, isHovered: false, isPinned: false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(descriptor.label)
                .accessibilityValue(descriptor.value)
        }
    }

    private func rowContent(_ row: SankeyCounterpartRow, isHovered: Bool, isPinned: Bool) -> some View {
        let accent = rowColor(for: row)
        let clampedShare = min(max(row.share, 0), 1)
        let trackFill = Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07)
        let barOpacity: Double = isPinned ? 1.0 : (isHovered ? 0.95 : 0.78)
        let labelFont = isPinned ? ZType.microSemibold : (isHovered ? ZType.microMedium : ZType.micro)

        return HStack(alignment: .center, spacing: 5) {
            if showsRowBadge(for: row) {
                rowBadge(for: row, color: accent)
            } else if isPinned {
                Circle()
                    .fill(accent)
                    .frame(width: 5, height: 5)
            }
            Text(row.label)
                .font(labelFont)
                .foregroundStyle(row.flow == nil ? Color.secondary : Color.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(trackFill)
                Capsule()
                    .fill(accent.opacity(barOpacity))
                    .frame(width: max(2, 50 * clampedShare))
            }
            .frame(width: 50, height: 3.5)
            Text(Fmt.tokens(row.tokens))
                .font(ZType.microMedium.monospacedDigit())
                .foregroundStyle(row.flow == nil ? Color.secondary : Color.primary)
                .frame(minWidth: 34, alignment: .trailing)
                .fixedSize()
            Text(SankeyFlowReadout.formatShare(row.share))
                .font(ZType.microMedium.monospacedDigit())
                .foregroundStyle(isPinned ? accent : .secondary)
                .frame(minWidth: 26, alignment: .trailing)
                .fixedSize()
        }
        .padding(.horizontal, 4)
        .padding(.vertical, isPinned ? 2.5 : 1.5)
        .background {
            rowBackground(accent: accent, isHovered: isHovered, isPinned: isPinned)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func rowBackground(accent: Color, isHovered: Bool, isPinned: Bool) -> some View {
        let hoverFill = Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05)
        let activeFill = accent.opacity(colorScheme == .dark ? 0.16 : 0.11)
        let activeBorder = accent.opacity(colorScheme == .dark ? 0.34 : 0.28)
        if isPinned {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(activeFill)
                .overlay {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(activeBorder, lineWidth: 0.75)
                }
        } else {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(isHovered ? hoverFill : Color.clear)
        }
    }

    private var hasAgentRows: Bool {
        rows.contains {
            if case .agent = $0.kind {
                true
            } else {
                false
            }
        }
    }

    private func showsRowBadge(for row: SankeyCounterpartRow) -> Bool {
        switch row.kind {
        case .agent:
            true
        case .model:
            false
        case .overflow:
            hasAgentRows
        }
    }

    @ViewBuilder
    private func rowBadge(for row: SankeyCounterpartRow, color: Color) -> some View {
        let ring = Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
        switch row.kind {
        case let .agent(id, isTail):
            if isTail {
                Circle().fill(color).frame(width: 6, height: 6)
                    .frame(width: 11, height: 11)
            } else {
                AgentIconView(clientID: id, size: 11, ringColor: ring)
            }
        case .model:
            EmptyView()
        case .overflow:
            Circle().fill(color).frame(width: 5, height: 5)
                .frame(width: 11, height: 11)
        }
    }

    private func rowColor(for row: SankeyCounterpartRow) -> Color {
        switch row.kind {
        case let .agent(id, isTail):
            isTail ? .secondary : AgentStyle.color(for: id)
        case let .model(id, isTail):
            isTail ? .secondary : (modelColors[id] ?? ModelColor.color(for: id))
        case .overflow:
            Color.secondary.opacity(0.65)
        }
    }
}
