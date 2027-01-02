import SwiftUI
import ZMeterCore

/// Bottom two-column Biggest Movers pane (`By Model` and `By Project`) with one-click session drill-down.
struct SessionExplorerCompareMoversView: View {
    let modelMovers: [ComparisonMover]
    let projectMovers: [ComparisonMover]
    let metric: ComparisonMetric
    let currencyContext: CurrencyDisplayContext
    var hidePersonalInfo: Bool = false
    let paneBackground: Color
    let paneBorder: Color
    let onSelectModel: (String) -> Void
    let onSelectProject: (String, String) -> Void

    @Environment(\.colorScheme) private var colorScheme

    static func displayedProjectMoverName(
        _ mover: ComparisonMover,
        position: Int,
        hidePersonalInfo: Bool,
        chinese: Bool = prefersChinese
    ) -> String {
        PersonalInfoRedaction.projectLabel(
            mover.displayName,
            isUnattributed: mover.id == ProjectPeriodUsage.unattributedID,
            position: position,
            hidePersonalInfo: hidePersonalInfo,
            chinese: chinese
        )
    }

    static func headerBackground(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.black.opacity(0.22) : Color.black.opacity(0.03)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                Text(L("Biggest Movers"))
                    .font(ZType.subStat)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(L("Click any row to inspect sessions"))
                    .font(ZType.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)

            HStack(alignment: .top, spacing: 12) {
                moverCard(
                    title: L("By Model"),
                    movers: modelMovers,
                    emptyMessage: L("No model activity in selected ranges")
                ) { mover in
                    onSelectModel(mover.id)
                }
                moverCard(
                    title: L("By Project"),
                    movers: projectMovers,
                    emptyMessage: L("No attributed project activity in selected ranges"),
                    masksProjectNames: hidePersonalInfo
                ) { mover in
                    onSelectProject(mover.id, mover.displayName)
                }
            }
        }
    }

    private func moverCard(
        title: String,
        movers: [ComparisonMover],
        emptyMessage: String,
        masksProjectNames: Bool = false,
        onSelect: @escaping (ComparisonMover) -> Void
    ) -> some View {
        VStack(spacing: 0) {
            cardHeader(title: title)
            CardHairline()
            if movers.isEmpty {
                Text(emptyMessage)
                    .font(ZType.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 92)
                    .padding(.horizontal, 12)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(movers.enumerated()), id: \.element.id) { idx, mover in
                        let displayedName = masksProjectNames
                            ? Self.displayedProjectMoverName(mover, position: idx + 1, hidePersonalInfo: true)
                            : mover.displayName
                        CompareMoverRowButton(
                            mover: mover,
                            displayName: displayedName,
                            metric: metric,
                            currencyContext: currencyContext,
                            onSelect: { onSelect(mover) }
                        )
                        if idx < movers.count - 1 {
                            CardHairline()
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .background(paneBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(paneBorder, lineWidth: 0.75)
        }
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func cardHeader(title: String) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(ZType.rowTitleBold)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(L("Range A"))
                .font(ZType.captionMedium)
                .foregroundStyle(.secondary)
                .frame(width: 68, alignment: .trailing)
            Text(L("Range B"))
                .font(ZType.captionMedium)
                .foregroundStyle(.secondary)
                .frame(width: 68, alignment: .trailing)
            Text(L("Delta"))
                .font(ZType.captionMedium)
                .foregroundStyle(.secondary)
                .frame(width: 78, alignment: .trailing)
            Color.clear.frame(width: 12, height: 1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Self.headerBackground(for: colorScheme))
    }
}

private struct CompareMoverRowButton: View {
    let mover: ComparisonMover
    let displayName: String
    let metric: ComparisonMetric
    let currencyContext: CurrencyDisplayContext
    let onSelect: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    private var valueAText: String {
        switch metric {
        case .cost:
            ComparePalette.formatCost(mover.costA, context: currencyContext)
        case .tokens:
            Fmt.tokens(mover.tokensA)
        }
    }

    private var valueBText: String {
        switch metric {
        case .cost:
            ComparePalette.formatCost(mover.costB, context: currencyContext)
        case .tokens:
            Fmt.tokens(mover.tokensB)
        }
    }

    private var deltaText: String {
        switch metric {
        case .cost:
            ComparePalette.formatSignedCost(mover.costDelta, context: currencyContext)
        case .tokens:
            ComparePalette.formatSignedTokens(mover.tokenDelta)
        }
    }

    private var deltaValue: Double {
        switch metric {
        case .cost:
            mover.costDelta
        case .tokens:
            Double(mover.tokenDelta)
        }
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                Text(displayName)
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Text(valueAText)
                    .font(ZType.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 68, alignment: .trailing)
                    .lineLimit(1)
                Text(valueBText)
                    .font(ZType.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 68, alignment: .trailing)
                    .lineLimit(1)
                Text(deltaText)
                    .font(ZType.rowTitleBold.monospacedDigit())
                    .foregroundStyle(ComparePalette.deltaForeground(delta: deltaValue, colorScheme: colorScheme))
                    .frame(width: 78, alignment: .trailing)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(hovering ? .primary : .secondary)
                    .frame(width: 12)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                hovering
                    ? (colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.04))
                    : Color.clear
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityDescriptor(
            AccessibilityDescriptors.compareMoverRow(
                name: displayName,
                valueAText: valueAText,
                valueBText: valueBText,
                deltaText: deltaText
            )
        )
        .accessibilityAddTraits(.isButton)
    }
}
