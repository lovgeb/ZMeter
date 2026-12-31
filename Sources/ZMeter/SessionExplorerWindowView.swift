import AppKit
import SwiftUI
import ZMeterCore

/// Detached macOS Session Explorer window matching the approved dark utility design:
/// top search/filter toolbar, left high-density sortable session table, and right
/// persistent session inspector with token distribution and turn breakdown.
struct SessionExplorerWindowView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var state: SessionExplorerWindowState
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isSearchFocused: Bool

    private var activeCalendar: Calendar {
        store.snapshot?.calendar ?? .current
    }

    private var referenceDate: Date {
        store.snapshot?.generatedAt ?? Date()
    }

    var body: some View {
        let allSessions = store.indexedSessions
        let visibleSessions = state.filteredSessions(
            from: allSessions,
            referenceDate: referenceDate,
            calendar: activeCalendar
        )
        let selectedSession = resolvedSelection(in: visibleSessions)

        GeometryReader { geo in
            let contentWidth = max(0, geo.size.width - 28 - 12)
            let inspectorWidth = max(300, min(390, contentWidth * 0.34))
            let tableWidth = max(0, contentWidth - inspectorWidth)

            VStack(spacing: 0) {
                SessionExplorerToolbarView(
                    state: state,
                    isSearchFocused: $isSearchFocused,
                    visibleSessions: visibleSessions,
                    agentOptions: availableAgents(in: allSessions),
                    modelOptions: availableModels(in: allSessions),
                    paneBorder: paneBorder,
                    availableWidth: geo.size.width,
                    referenceDate: referenceDate,
                    calendar: activeCalendar
                )
                CardHairline()
                if state.mode == .compare {
                    SessionExplorerCompareView(
                        state: state,
                        snapshot: store.snapshot,
                        currencyContext: store.currencyDisplayContext,
                        paneBackground: paneBackground,
                        paneBorder: paneBorder
                    )
                } else {
                    splitBody(
                        totalIndexedCount: allSessions.count,
                        visibleSessions: visibleSessions,
                        selectedSession: selectedSession,
                        tableWidth: tableWidth,
                        inspectorWidth: inspectorWidth
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(
            minWidth: SessionExplorerWindowController.defaultMinSize.width,
            minHeight: SessionExplorerWindowController.defaultMinSize.height
        )
        .background(windowBackground)
        .onChange(of: state.focusSearchTrigger) { _ in
            isSearchFocused = true
        }
        .onChange(of: state.defocusSearchTrigger) { _ in
            isSearchFocused = false
        }
        .onAppear {
            store.refreshSessionIndexIfNeeded()
        }
    }

    private var windowBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.075, green: 0.075, blue: 0.082)
            : Color(nsColor: .windowBackgroundColor)
    }

    private var paneBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.122, green: 0.122, blue: 0.129)
            : Color(nsColor: .controlBackgroundColor)
    }

    private var paneBorder: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.09)
            : Color.black.opacity(0.09)
    }

    private func splitBody(
        totalIndexedCount: Int,
        visibleSessions: [IndexedSession],
        selectedSession: IndexedSession?,
        tableWidth: CGFloat,
        inspectorWidth: CGFloat
    ) -> some View {
        HStack(spacing: 12) {
            SessionExplorerTableView(
                state: state,
                totalIndexedCount: totalIndexedCount,
                visibleSessions: visibleSessions,
                selectedSessionID: selectedSession?.id,
                isRefreshing: store.isRefreshingSessionIndex,
                currencyContext: store.currencyDisplayContext,
                paneBackground: paneBackground,
                paneBorder: paneBorder,
                availableWidth: tableWidth,
                onRefreshIndex: { store.refreshSessionIndex(forceFullScan: true) }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            SessionExplorerInspectorView(
                session: selectedSession,
                currencyContext: store.currencyDisplayContext
            )
            .frame(width: inspectorWidth)
            .frame(maxHeight: .infinity)
        }
        .padding(14)
    }

    private func resolvedSelection(in visible: [IndexedSession]) -> IndexedSession? {
        if let selectedID = state.selectedSessionID,
           let match = visible.first(where: { $0.id == selectedID })
        {
            return match
        }
        return visible.first
    }

    private func availableAgents(in sessions: [IndexedSession]) -> [String] {
        var totals: [String: Double] = [:]
        for session in sessions {
            totals[session.agentID, default: 0] += session.estimatedCostUSD + Double(session.totalTokens) * 1e-9
        }
        return totals
            .sorted { $0.value > $1.value }
            .prefix(5)
            .map(\.key)
    }

    private func availableModels(in sessions: [IndexedSession]) -> [String] {
        var totals: [String: Int] = [:]
        for session in sessions {
            totals[session.primaryModel, default: 0] = totals[session.primaryModel, default: 0]
                .addingSaturating(session.totalTokens)
        }
        return totals
            .sorted { $0.value > $1.value }
            .prefix(12)
            .map(\.key)
    }
}
