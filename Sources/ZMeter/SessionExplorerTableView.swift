import SwiftUI
import ZMeterCore

/// High-density sortable session table pane for the detached Session Explorer window.
struct SessionExplorerTableView: View {
    @ObservedObject var state: SessionExplorerWindowState
    let visibleSessions: [IndexedSession]
    let selectedSessionID: String?
    let isRefreshing: Bool
    let currencyContext: CurrencyDisplayContext
    let paneBackground: Color
    let paneBorder: Color

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            tableHeaderRow
            CardHairline()
            tableContent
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
        } else if visibleSessions.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "tray")
                    .font(.system(size: 20))
                    .foregroundStyle(.secondary)
                Text(L("No matching sessions"))
                    .font(ZType.rowTitleBold)
                    .foregroundStyle(.primary)
                Text(L("Try clearing search or date filters, or run an agent session."))
                    .font(ZType.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(visibleSessions) { session in
                        sessionRow(session: session, isSelected: session.id == selectedSessionID)
                        Divider().opacity(0.25)
                    }
                }
            }
        }
    }

    private var tableHeaderRow: some View {
        HStack(spacing: 8) {
            columnHeader(L("TIME"), field: .startTime, width: 72, alignment: .leading)
            columnHeader(L("AGENT"), field: .agent, width: 114, alignment: .leading)
            columnHeader(L("MODEL"), field: .model, width: nil, alignment: .leading)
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
        return Button {
            state.toggleSort(field)
        } label: {
            Text("\(title)\(suffix)")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.4)
                .foregroundStyle(isActive ? .primary : .secondary)
                .frame(width: width, alignment: alignment)
                .frame(maxWidth: width == nil ? .infinity : nil, alignment: alignment)
        }
        .buttonStyle(.plain)
    }

    private func sessionRow(session: IndexedSession, isSelected: Bool) -> some View {
        let selectionFill = rowSelectionFill(isSelected: isSelected)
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
                .frame(width: 72, alignment: .leading)
                .lineLimit(1)

            HStack(spacing: 6) {
                Circle()
                    .fill(AgentStyle.color(for: session.agentID))
                    .frame(width: 7, height: 7)
                Text(session.agentDisplayName)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .frame(width: 114, alignment: .leading)

            Text(session.primaryModel)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(Fmt.tokens(session.totalTokens))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.primary)
                .frame(width: 64, alignment: .trailing)

            Text(cacheText)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(isHighCache ? Color.orange : .secondary)
                .frame(width: 58, alignment: .trailing)

            Text("\(session.turnCount)")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 46, alignment: .trailing)

            Text(costText)
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .frame(width: 68, alignment: .trailing)
        }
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
