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
    @Published var selectedProjectKey: String?
    @Published var selectedProjectName: String?
    @Published var datePreset: SessionExplorerDatePreset = .all
    @Published var sortField: SessionSortField = .startTime
    @Published var sortAscending: Bool = false
    @Published var selectedSessionID: String?
    @Published var focusSearchTrigger: Int = 0

    func configureForSpikeDay(_ dayKey: String) {
        searchText = ""
        selectedAgentID = nil
        selectedModelID = nil
        selectedProjectKey = nil
        selectedProjectName = nil
        datePreset = .day(dayKey)
        sortField = .cost
        sortAscending = false
        selectedSessionID = nil
    }

    func configureForProject(key: String, name: String) {
        searchText = ""
        selectedAgentID = nil
        selectedModelID = nil
        selectedProjectKey = key
        selectedProjectName = name
        datePreset = .all
        sortField = .cost
        sortAscending = false
        selectedSessionID = nil
    }

    func clearProjectFilter() {
        selectedProjectKey = nil
        selectedProjectName = nil
    }

    func resetToAllSessions() {
        selectedProjectKey = nil
        selectedProjectName = nil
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
            projectFilter: selectedProjectKey,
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
/// Enforces the 900×560pt minimum window size, opens at 1200×740pt (clamped to the active screen),
/// and detaches the SwiftUI root view on close so background `Store` updates stop when closed.
@MainActor
final class SessionExplorerWindowController: NSObject, NSWindowDelegate {
    static let defaultMinSize = NSSize(width: 900, height: 560)
    static let defaultInitialSize = NSSize(width: 1200, height: 740)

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
        let initialSize = Self.resolvedInitialSize(visibleFrame: NSScreen.main?.visibleFrame)
        self.store = store
        self.state = resolvedState
        hostingWindowController = DetachedHostingWindowController(
            configuration: DetachedHostingWindowController.Configuration(
                title: { L("ZMeter · Session Explorer") },
                minSize: Self.defaultMinSize,
                initialSize: initialSize,
                detachesRootViewOnClose: true,
                usesContentMinSize: true,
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

    static func resolvedInitialSize(visibleFrame: NSRect?) -> NSSize {
        guard let visibleFrame, visibleFrame.width > 0, visibleFrame.height > 0 else {
            return defaultInitialSize
        }
        let maxWidth = max(defaultMinSize.width, floor(visibleFrame.width - 64))
        let maxHeight = max(defaultMinSize.height, floor(visibleFrame.height - 80))
        return NSSize(
            width: min(defaultInitialSize.width, maxWidth),
            height: min(defaultInitialSize.height, maxHeight)
        )
    }

    func show(
        dayKey: String? = nil,
        projectKey: String? = nil,
        projectName: String? = nil
    ) {
        if let projectKey, !projectKey.isEmpty {
            let resolvedName = (projectName?.isEmpty == false ? projectName : nil) ?? projectKey
            state.configureForProject(key: projectKey, name: resolvedName)
        } else if let dayKey, !dayKey.isEmpty {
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
