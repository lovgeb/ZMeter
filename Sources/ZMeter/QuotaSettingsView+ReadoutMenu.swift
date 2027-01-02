import SwiftUI
import ZMeterCore
import ZMeterShared

/// Wrapping horizontal flow layout for preset pills, active token chips, and palette items.
struct TokenFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 5
    var verticalSpacing: CGFloat = 5

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache _: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0, currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            totalWidth = max(totalWidth, currentX + size.width)
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(totalWidth, maxWidth), height: currentY + rowHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal _: ProposedViewSize,
        subviews: Subviews,
        cache _: inout ()
    ) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX, currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                proposal: ProposedViewSize(size)
            )
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// Compact per-provider readout override menu pill shown next to `StatusBarStyleMenuButton`.
struct StatusBarReadoutMenuButton: View {
    let providerName: String
    let customLayout: StatusBarReadoutLayout?
    let globalLayout: StatusBarReadoutLayout
    let onSelect: (StatusBarReadoutLayout?) -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var pillLabel: String {
        customLayout?.summaryTitle() ?? L("Global")
    }

    private var tooltipText: String {
        let activeSummary = (customLayout ?? globalLayout).summaryTitle()
        return prefersChinese
            ? "\(providerName)：\(activeSummary)"
            : "\(providerName): \(activeSummary)"
    }

    var body: some View {
        let tooltip = tooltipText
        NativeMenuPill(
            items: { menuItems() },
            yOffset: 4,
            animateHover: true,
            capsuleHitShape: true,
            accessibilityLabel: tooltip,
            label: { hovering in
                HStack(alignment: .center, spacing: 3.5) {
                    Text(pillLabel)
                        .font(ZType.microMedium)
                        .foregroundStyle(customLayout == nil && !hovering ? Color.secondary : Color.primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 6.5, weight: .semibold))
                        .foregroundStyle(Color.secondary.opacity(0.75))
                }
                .padding(.horizontal, 7)
                .frame(height: 20, alignment: .center)
                .background(pillFillColor(hovering: hovering), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(pillBorderColor(hovering: hovering), lineWidth: 0.5)
                }
            }
        )
        .fixedSize()
        .help(tooltip)
    }

    private func pillFillColor(hovering: Bool) -> Color {
        let opacity = colorScheme == .dark ? (hovering ? 0.13 : 0.08) : (hovering ? 0.09 : 0.055)
        return Color.primary.opacity(opacity)
    }

    private func pillBorderColor(hovering: Bool) -> Color {
        let opacity = colorScheme == .dark ? (hovering ? 0.16 : 0.09) : (hovering ? 0.12 : 0.07)
        return Color.primary.opacity(opacity)
    }

    @MainActor
    private func menuItems() -> [NativeMenuItem] {
        var items: [NativeMenuItem] = [
            NativeMenuItem(
                title: String(format: L("Global (%@)"), globalLayout.summaryTitle()),
                isSelected: customLayout == nil
            ) {
                onSelect(nil)
            },
            .separator
        ]
        for mode in StatusBarReadoutMode.allCases {
            let preset = StatusBarReadoutLayout.preset(for: mode)
            items.append(
                NativeMenuItem(title: mode.shortTitle, isSelected: customLayout == preset) {
                    onSelect(preset)
                }
            )
        }
        items.append(.separator)
        if globalLayout.matchingReadoutMode == nil {
            items.append(
                NativeMenuItem(
                    title: L("Use Current Layout"),
                    isSelected: customLayout == globalLayout
                ) {
                    onSelect(globalLayout)
                }
            )
        }
        items.append(
            NativeMenuItem(
                title: L("5h % · Weekly %"),
                isSelected: customLayout == .compactDualPercentPreset
            ) {
                onSelect(.compactDualPercentPreset)
            }
        )
        items.append(
            NativeMenuItem(
                title: L("5h % · Pace ETA · Reset"),
                isSelected: customLayout == .paceAndResetPreset
            ) {
                onSelect(.paceAndResetPreset)
            }
        )
        return items
    }
}
