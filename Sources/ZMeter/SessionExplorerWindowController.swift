import AppKit
import SwiftUI
import ZMeterCore

/// Date range selector options inside the Session Explorer toolbar.
enum SessionExplorerDatePreset: Equatable, Hashable {
    case all
    case day(String)
    case last7Days
    case last30Days
}

/// Shared observable filter, sort, and selection state for the detached Session Explorer window.
@MainActor
final class SessionExplorerWindowState: ObservableObject {
    @Published var searchText: String = ""
    @Published var selectedAgentID: String?
    @Published var selectedModelID: String?
    @Published var datePreset: SessionExplorerDatePreset = .all
    @Published var sortField: SessionSortField = .startTime
    @Published var sortAscending: Bool = false
    @Published var selectedSessionID: String?
    @Published var focusSearchTrigger: Int = 0

    func configureForSpikeDay(_ dayKey: String) {
        searchText = ""
        selectedAgentID = nil
        selectedModelID = nil
        datePreset = .day(dayKey)
        sortField = .cost
        sortAscending = false
        selectedSessionID = nil
    }

    func resetToAllSessions() {
        datePreset = .all
        sortField = .startTime
        sortAscending = false
    }

    func requestSearchFocus() {
        focusSearchTrigger &+= 1
    }

    func toggleSort(_ field: SessionSortField) {
        if sortField == field {
            sortAscending.toggle()
        } else {
            sortField = field
            sortAscending = (field == .agent || field == .model)
        }
    }

    func buildQuery(referenceDate: Date, calendar: Calendar) -> SessionQuery {
        SessionQuery(
            dateFilter: resolvedDateFilter(referenceDate: referenceDate, calendar: calendar),
            agentFilter: selectedAgentID,
            modelFilter: selectedModelID,
            searchText: searchText,
            sortField: sortField,
            sortAscending: sortAscending
        )
    }

    func filteredSessions(
        from sessions: [IndexedSession],
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> [IndexedSession] {
        let query = buildQuery(referenceDate: referenceDate, calendar: calendar)
        return SessionQueryEngine.filterAndSort(sessions: sessions, query: query)
    }

    private func resolvedDateFilter(referenceDate: Date, calendar: Calendar) -> SessionDateFilter {
        switch datePreset {
        case .all:
            .all
        case let .day(dayKey):
            .day(dayKey)
        case .last7Days:
            trailingRange(days: 7, referenceDate: referenceDate, calendar: calendar)
        case .last30Days:
            trailingRange(days: 30, referenceDate: referenceDate, calendar: calendar)
        }
    }

    private func trailingRange(days: Int, referenceDate: Date, calendar: Calendar) -> SessionDateFilter {
        let dates = ReaderDateParsers()
        dates.syncTimeZone(calendar.timeZone)
        let endKey = dates.dayKey(for: referenceDate)
        let startDate = calendar.date(byAdding: .day, value: -(days - 1), to: referenceDate) ?? referenceDate
        let startKey = dates.dayKey(for: startDate)
        return .range(startDayKey: startKey, endDayKey: endKey)
    }
}

/// Reusable `NSWindow` + `NSHostingController` manager for the detached Session Explorer window.
/// Enforces the 720×520pt minimum window size and detaches the SwiftUI root view on close so
/// background `Store` updates stop when the window is closed.
@MainActor
final class SessionExplorerWindowController: NSObject, NSWindowDelegate {
    let state: SessionExplorerWindowState
    private weak var store: Store?
    private let hostingWindowController: DetachedHostingWindowController

    var window: NSWindow? { hostingWindowController.window }
    var isRootViewAttached: Bool { hostingWindowController.isRootViewAttached }

    init(
        store: Store,
        state: SessionExplorerWindowState? = nil
    ) {
        let resolvedState = state ?? SessionExplorerWindowState()
        self.store = store
        self.state = resolvedState
        hostingWindowController = DetachedHostingWindowController(
            configuration: DetachedHostingWindowController.Configuration(
                title: { L("ZMeter · Session Explorer") },
                minSize: NSSize(
                    width: ZMetrics.ledgerWindowMinWidth,
                    height: ZMetrics.ledgerWindowMinHeight
                ),
                initialSize: NSSize(
                    width: max(ZMetrics.ledgerWindowMinWidth, 1080),
                    height: max(ZMetrics.ledgerWindowMinHeight, 640)
                ),
                detachesRootViewOnClose: true,
                makeRootView: {
                    AnyView(
                        SessionExplorerWindowView(state: resolvedState)
                            .environmentObject(store)
                    )
                }
            )
        )
        super.init()
    }

    func show(dayKey: String? = nil) {
        if let dayKey, !dayKey.isEmpty {
            state.configureForSpikeDay(dayKey)
        }
        store?.refreshSessionIndexIfNeeded()
        hostingWindowController.show()
    }

    func close() {
        hostingWindowController.close()
    }

    func windowWillClose(_ notification: Notification) {
        hostingWindowController.windowWillClose(notification)
    }
}
