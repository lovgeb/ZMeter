import SwiftUI
import ZMeterCore

/// High-density sortable session table pane for the detached Session Explorer window.
struct SessionExplorerTableView: View {
    @ObservedObject var state: SessionExplorerWindowState
    let totalIndexedCount: Int
    let visibleSessions: [IndexedSession]
    let selectedSessionID: String?
    let isRefreshing: Bool
    let currencyContext: CurrencyDisplayContext
    let paneBackground: Color
    let paneBorder: Color
    var availableWidth: CGFloat = 760
    var onRefreshIndex: () -> Void = {}

    @Environment(\.colorScheme) var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var showsModelColumn: Bool {
        availableWidth >= 590
    }

    var body: some View {
        VStack(spacing: 0) {
            tableHeaderRow
            CardHairline()
            tableContent
            CardHairline()
            keyboardHintFooter
        }
        .background(paneBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(paneBorder, lineWidth: 0.75)
        }
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    @ViewBuilder
    private var tableContent: some View {
        if isRefreshing, visibleSessions.isEmpty {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L("Indexing local sessions…"))
                    .font(ZType.rowTitle)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let emptyKind = SessionExplorerEmptyStateKind.resolve(
            totalIndexedCount: totalIndexedCount,
            visibleCount: visibleSessions.count,
            state: state
        ) {
            contextualEmptyState(for: emptyKind)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleSessions) { session in
                            VStack(spacing: 0) {
                                sessionRow(session: session, isSelected: session.id == selectedSessionID)
                                Divider().opacity(0.25)
                            }
                            .id(session.id)
                        }
                    }
                }
                .onChange(of: selectedSessionID) { targetID in
                    guard let targetID else { return }
                    if ZMotion.shouldReduce(reduceMotion) {
                        proxy.scrollTo(targetID)
                    } else {
                        withAnimation(.easeInOut(duration: 0.12)) {
                            proxy.scrollTo(targetID)
                        }
                    }
                }
            }
        }
    }

    private var tableHeaderRow: some View {
        HStack(spacing: 8) {
            columnHeader(L("TIME"), field: .startTime, width: 78, alignment: .leading)
            columnHeader(
                L("AGENT"),
                field: .agent,
                width: showsModelColumn ? 112 : nil,
                alignment: .leading
            )
            if showsModelColumn {
                columnHeader(L("MODEL"), field: .model, width: nil, alignment: .leading)
            }
            columnHeader(L("TOKENS"), field: .tokens, width: 64, alignment: .trailing)
            columnHeader(L("CACHE %"), field: .cacheShare, width: 58, alignment: .trailing)
            columnHeader(L("TURNS"), field: .turns, width: 46, alignment: .trailing)
            columnHeader(L("COST"), field: .cost, width: 68, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            colorScheme == .dark ? Color.black.opacity(0.22) : Color.black.opacity(0.03)
        )
    }

    private func columnHeader(
        _ title: String,
        field: SessionSortField,
        width: CGFloat?,
        alignment: Alignment
    ) -> some View {
        let isActive = state.sortField == field
        let suffix = isActive ? (state.sortAscending ? " ↑" : " ↓") : ""
        let direction = AccessibilitySortDirection(isActive: isActive, ascending: state.sortAscending)
        return Button {
            state.toggleSort(field)
        } label: {
            Text("\(title)\(suffix)")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.4)
                .foregroundStyle(isActive ? .primary : .secondary)
                .lineLimit(1)
                .frame(width: width, alignment: alignment)
                .frame(maxWidth: width == nil ? .infinity : nil, alignment: alignment)
        }
        .buttonStyle(.plain)
        .accessibleSortableHeader(title, direction: direction)
    }

    private func sessionRow(session: IndexedSession, isSelected: Bool) -> some View {
        let selectionFill = rowSelectionFill(isSelected: isSelected)
        let costText = Fmt.currency(
            session.estimatedCostUSD,
            currency: currencyContext.currency,
            exchangeRates: currencyContext.exchangeRates
        )
        let cachePct = session.cacheShare.map { Int(($0 * 100).rounded()) }
        let cacheText = cachePct.map { "\($0)%" } ?? "—"
        let descriptor = AccessibilityDescriptors.sessionRow(
            AccessibilityDescriptors.SessionRowInput(
                timeText: formattedStartTime(session),
                agentName: session.agentDisplayName,
                modelName: showsModelColumn ? session.primaryModel : nil,
                tokensText: Fmt.tokens(session.totalTokens),
                cacheText: cacheText,
                turnCount: session.turnCount,
                costText: costText,
                isSelected: isSelected
            )
        )
        return Button {
            state.selectedSessionID = session.id
        } label: {
            sessionRowColumns(session: session, isSelected: isSelected)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(selectionFill)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(isSelected ? Color(red: 1.0, green: 0.624, blue: 0.039) : Color.clear)
                        .frame(width: 2.5)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityDescriptor(descriptor)
        .accessibilityAddTraits(.isButton)
        .accessibleSelectablePill(isSelected: isSelected)
    }

    private func sessionRowColumns(session: IndexedSession, isSelected: Bool) -> some View {
        let costText = Fmt.currency(
            session.estimatedCostUSD,
            currency: currencyContext.currency,
            exchangeRates: currencyContext.exchangeRates
        )
        let cachePct = session.cacheShare.map { Int(($0 * 100).rounded()) }
        let cacheText = cachePct.map { "\($0)%" } ?? "—"
        let isHighCache = (cachePct ?? 0) >= 70

        return HStack(spacing: 8) {
            Text(formattedStartTime(session))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(isSelected ? .primary : .secondary)
                .frame(width: 78, alignment: .leading)
                .lineLimit(1)

            HStack(spacing: 6) {
                Circle()
                    .fill(AgentStyle.color(for: session.agentID))
                    .frame(width: 7, height: 7)
                Text(session.agentDisplayName)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(width: showsModelColumn ? 112 : nil, alignment: .leading)
            .frame(maxWidth: showsModelColumn ? nil : .infinity, alignment: .leading)

            if showsModelColumn {
                Text(session.primaryModel)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            numericCell(Fmt.tokens(session.totalTokens), width: 64, color: .primary)
            numericCell(cacheText, width: 58, color: isHighCache ? Color.orange : .secondary)
            numericCell("\(session.turnCount)", width: 46, color: .secondary)
            numericCell(costText, width: 68, color: .primary, weight: .semibold)
        }
    }

    private func numericCell(
        _ text: String,
        width: CGFloat,
        color: Color,
        weight: Font.Weight = .regular
    ) -> some View {
        Text(text)
            .font(.system(size: 12, weight: weight).monospacedDigit())
            .foregroundStyle(color)
            .frame(width: width, alignment: .trailing)
            .lineLimit(1)
    }

    private func rowSelectionFill(isSelected: Bool) -> Color {
        guard isSelected else { return .clear }
        return colorScheme == .dark ? Color.white.opacity(0.08) : Color.accentColor.opacity(0.10)
    }

    private func formattedStartTime(_ session: IndexedSession) -> String {
        if case .day = state.datePreset {
            return Fmt.timeHHMM(session.startedAt)
        }
        return "\(Fmt.shortDay(session.dayKey)) \(Fmt.timeHHMM(session.startedAt))"
    }
}
