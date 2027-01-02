import AppKit
import SwiftUI
import ZMeterCore

/// Active workspace mode inside the detached Session Explorer window.
enum SessionExplorerMode: String, CaseIterable, Equatable, Sendable {
    case sessions
    case compare
    case optimize
}

/// Date range selector options inside the Session Explorer toolbar.
enum SessionExplorerDatePreset: Equatable, Hashable {
    case all
    case day(String)
    case customRange(startKey: String, endKey: String)
    case last7Days
    case last30Days
}

/// Shared observable filter, sort, and selection state for the detached Session Explorer window.
@MainActor
final class SessionExplorerWindowState: ObservableObject {
    static let dayKeyFormatter = SessionExplorerDayKeyFormatter()

    @Published var mode: SessionExplorerMode = .sessions
    @Published var comparePreset: ComparisonPreset = .last7VsPrior7
    @Published var compareRangeA: ComparisonDateRange
    @Published var compareRangeB: ComparisonDateRange
    @Published var compareMetric: ComparisonMetric = .cost
    @Published var selectedCompareDayIndex: Int?
    @Published var optimizeTimeWindow: TokenWasteTimeWindow = .last30Days
    @Published var optimizeCategoryFilter: TokenWasteCategoryFilter = .all
    @Published var searchText: String = ""
    @Published var selectedAgentID: String?
    @Published var selectedModelID: String?
    @Published var selectedProjectKey: String?
    @Published var selectedProjectName: String?
    @Published var selectedSessionIDsFilter: Set<String>?
    @Published var selectedSessionIDsFilterLabel: String?
    @Published var datePreset: SessionExplorerDatePreset = .all
    @Published var sortField: SessionSortField = .startTime
    @Published var sortAscending: Bool = false
    @Published var selectedSessionID: String?
    @Published var focusSearchTrigger: Int = 0
    @Published var defocusSearchTrigger: Int = 0

    private(set) var isBatchUpdating = false
    var onBatchUpdateComplete: (@MainActor () -> Void)?

    init(referenceDate: Date = Date(), calendar: Calendar = .current) {
        let initial = ComparisonPreset.last7VsPrior7.resolveRanges(
            referenceDate: referenceDate,
            calendar: calendar
        )
        compareRangeA = initial.rangeA
        compareRangeB = initial.rangeB
    }

    var hasNonDateFilters: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || selectedAgentID != nil
            || selectedModelID != nil
            || selectedProjectKey != nil
            || selectedSessionIDsFilter != nil
    }

    var hasActiveFilters: Bool {
        hasNonDateFilters || datePreset != .all
    }

    func configureForSpikeDay(_ dayKey: String) {
        performBatchUpdate {
            mode = .sessions
            searchText = ""
            selectedAgentID = nil
            selectedModelID = nil
            selectedProjectKey = nil
            selectedProjectName = nil
            selectedSessionIDsFilter = nil
            selectedSessionIDsFilterLabel = nil
            datePreset = .day(dayKey)
            sortField = .cost
            sortAscending = false
            selectedSessionID = nil
        }
    }

    func configureForProject(key: String, name: String) {
        performBatchUpdate {
            mode = .sessions
            searchText = ""
            selectedAgentID = nil
            selectedModelID = nil
            selectedProjectKey = key
            selectedProjectName = name
            selectedSessionIDsFilter = nil
            selectedSessionIDsFilterLabel = nil
            datePreset = .all
            sortField = .cost
            sortAscending = false
            selectedSessionID = nil
        }
    }

    func clearProjectFilter() {
        selectedProjectKey = nil
        selectedProjectName = nil
    }

    func resetToAllSessions() {
        performBatchUpdate {
            mode = .sessions
            searchText = ""
            selectedAgentID = nil
            selectedModelID = nil
            selectedProjectKey = nil
            selectedProjectName = nil
            selectedSessionIDsFilter = nil
            selectedSessionIDsFilterLabel = nil
            datePreset = .all
            sortField = .startTime
            sortAscending = false
            selectedSessionID = nil
        }
    }

    func clearFilters() {
        performBatchUpdate {
            searchText = ""
            selectedAgentID = nil
            selectedModelID = nil
            selectedProjectKey = nil
            selectedProjectName = nil
            selectedSessionIDsFilter = nil
            selectedSessionIDsFilterLabel = nil
            datePreset = .all
        }
    }

    func performBatchUpdate(_ updates: () -> Void) {
        let wasBatchUpdating = isBatchUpdating
        isBatchUpdating = true
        updates()
        isBatchUpdating = wasBatchUpdating
        if !wasBatchUpdating {
            onBatchUpdateComplete?()
        }
    }

    func requestSearchFocus() {
        focusSearchTrigger &+= 1
    }

    func requestSearchDefocus() {
        defocusSearchTrigger &+= 1
    }

    func moveSelection(by delta: Int, in visibleSessions: [IndexedSession]) {
        guard !visibleSessions.isEmpty else { return }
        if let selectedID = selectedSessionID,
           let currentIndex = visibleSessions.firstIndex(where: { $0.id == selectedID })
        {
            let nextIndex = max(0, min(visibleSessions.count - 1, currentIndex + delta))
            selectedSessionID = visibleSessions[nextIndex].id
            return
        }
        if delta > 0 {
            selectedSessionID = visibleSessions.count > 1 ? visibleSessions[1].id : visibleSessions[0].id
        } else {
            selectedSessionID = visibleSessions[0].id
        }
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
            sessionIDsFilter: selectedSessionIDsFilter,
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

    static func resolvedDateFilter(
        for datePreset: SessionExplorerDatePreset,
        referenceDate: Date,
        calendar: Calendar
    ) -> SessionDateFilter {
        switch datePreset {
        case .all:
            .all
        case let .day(dayKey):
            .day(dayKey)
        case let .customRange(startKey, endKey):
            .range(startDayKey: startKey, endDayKey: endKey)
        case .last7Days:
            trailingRange(days: 7, referenceDate: referenceDate, calendar: calendar)
        case .last30Days:
            trailingRange(days: 30, referenceDate: referenceDate, calendar: calendar)
        }
    }

    private func resolvedDateFilter(referenceDate: Date, calendar: Calendar) -> SessionDateFilter {
        Self.resolvedDateFilter(for: datePreset, referenceDate: referenceDate, calendar: calendar)
    }

    private static func trailingRange(
        days: Int,
        referenceDate: Date,
        calendar: Calendar
    ) -> SessionDateFilter {
        let endKey = dayKeyFormatter.dayKey(for: referenceDate, timeZone: calendar.timeZone)
        let startDate = calendar.date(byAdding: .day, value: -(days - 1), to: referenceDate) ?? referenceDate
        let startKey = dayKeyFormatter.dayKey(for: startDate, timeZone: calendar.timeZone)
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
    let viewModel: SessionExplorerViewModel
    weak var store: Store?
    private let hostingWindowController: DetachedHostingWindowController
    var keyMonitor: Any?

    var window: NSWindow? { hostingWindowController.window }
    var isRootViewAttached: Bool { hostingWindowController.isRootViewAttached }
    var hasKeyMonitor: Bool { keyMonitor != nil }

    init(
        store: Store,
        state: SessionExplorerWindowState? = nil,
        searchDebounceInterval: TimeInterval = SessionExplorerViewModel.defaultSearchDebounceInterval
    ) {
        let resolvedState = state ?? SessionExplorerWindowState()
        let resolvedViewModel = SessionExplorerViewModel(
            state: resolvedState,
            searchDebounceInterval: searchDebounceInterval
        )
        let initialSize = Self.resolvedInitialSize(visibleFrame: NSScreen.main?.visibleFrame)
        self.store = store
        self.state = resolvedState
        viewModel = resolvedViewModel
        var onCloseCallback: (@MainActor () -> Void)?
        hostingWindowController = DetachedHostingWindowController(
            configuration: DetachedHostingWindowController.Configuration(
                title: { L("ZMeter · Session Explorer") },
                minSize: Self.defaultMinSize,
                initialSize: initialSize,
                detachesRootViewOnClose: true,
                usesContentMinSize: true,
                onWillClose: { onCloseCallback?() },
                makeRootView: {
                    AnyView(
                        SessionExplorerWindowView(
                            viewModel: resolvedViewModel,
                            state: resolvedState
                        )
                    )
                }
            )
        )
        super.init()
        onCloseCallback = { [weak self] in
            self?.removeKeyMonitor()
            self?.viewModel.unbind()
        }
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
        projectName: String? = nil,
        mode: SessionExplorerMode = .sessions
    ) {
        if mode == .compare {
            let referenceDate = store?.snapshot?.generatedAt ?? store?.now() ?? Date()
            let calendar = store?.snapshot?.calendar ?? .current
            state.configureForCompare(referenceDate: referenceDate, calendar: calendar)
        } else if mode == .optimize {
            state.configureForOptimize()
        } else if let projectKey, !projectKey.isEmpty {
            let resolvedName = (projectName?.isEmpty == false ? projectName : nil) ?? projectKey
            state.configureForProject(key: projectKey, name: resolvedName)
        } else if let dayKey, !dayKey.isEmpty {
            state.configureForSpikeDay(dayKey)
        } else {
            state.resetToAllSessions()
        }
        if let store {
            viewModel.bind(to: store)
            store.refreshSessionIndexIfNeeded()
        }
        hostingWindowController.show()
        // Keep initial focus off the toolbar search field so `/` and `↑↓` triage work immediately.
        window?.makeFirstResponder(nil)
        installKeyMonitorIfNeeded()
    }

    func close() {
        removeKeyMonitor()
        viewModel.unbind()
        hostingWindowController.close()
    }

    func windowWillClose(_ notification: Notification) {
        removeKeyMonitor()
        viewModel.unbind()
        hostingWindowController.windowWillClose(notification)
    }
}
