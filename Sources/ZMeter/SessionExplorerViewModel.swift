import Combine
import Foundation
import ZMeterCore

/// Narrow Combine-backed projection and memoized query/facet cache for Session Explorer.
/// Subscribes only to session-explorer-relevant `Store` publishers and tears down all
/// subscriptions when the detached window closes.
@MainActor
final class SessionExplorerViewModel: ObservableObject {
    nonisolated static let defaultSearchDebounceInterval: TimeInterval = 0.15

    @Published private(set) var totalIndexedCount = 0
    @Published private(set) var visibleSessions: [IndexedSession] = []
    @Published private(set) var agentOptions: [String] = []
    @Published private(set) var modelOptions: [String] = []
    @Published private(set) var isRefreshingSessionIndex = false
    @Published private(set) var currencyDisplayContext: CurrencyDisplayContext = .usdFallback
    @Published private(set) var hidePersonalInfo = false
    @Published private(set) var snapshot: UsageSnapshot?
    @Published private(set) var comparisonResult: PeriodComparisonResult?
    @Published private(set) var exportNotice: Store.ExportNotice?
    @Published var optimizeReport: TokenWasteDiagnosticsReport?
    @Published var isScanningOptimize = false

    private(set) var queryExecutionCount = 0
    private(set) var facetRecomputationCount = 0
    private(set) var comparisonExecutionCount = 0
    private(set) var isBound = false

    let state: SessionExplorerWindowState
    let diagnosticsScanner: TokenWasteDiagnosticsScanner
    private let searchDebounceInterval: TimeInterval
    weak var store: Store?
    var optimizeScanGeneration = 0

    private var storeCancellables = Set<AnyCancellable>()
    var stateCancellables = Set<AnyCancellable>()
    private var searchDebounceWorkItem: DispatchWorkItem?

    private var indexedSessions: [IndexedSession] = []
    private var indexedSessionsRevision = 0
    private var snapshotRevision = 0
    private var visibleSessionsByID: [String: IndexedSession] = [:]

    private(set) var activeCalendar: Calendar = .current
    private(set) var referenceDate: Date = .init()
    private var criteria = QueryCriteria()
    private var comparisonCriteria: ComparisonCriteria
    private var lastAppliedRevision: Int?
    private var lastAppliedQuery: SessionQuery?
    private var lastAppliedComparisonKey: ComparisonCacheKey?

    fileprivate struct QueryCriteria: Equatable {
        var datePreset: SessionExplorerDatePreset = .all
        var selectedAgentID: String?
        var selectedModelID: String?
        var selectedProjectKey: String?
        var selectedSessionIDsFilter: Set<String>?
        var debouncedSearchText = ""
        var sortField: SessionSortField = .startTime
        var sortAscending = false
    }

    fileprivate struct ComparisonCriteria: Equatable {
        var mode: SessionExplorerMode
        var rangeA: ComparisonDateRange
        var rangeB: ComparisonDateRange
    }

    private struct ComparisonCacheKey: Equatable {
        let snapshotRevision: Int
        let calendar: Calendar
        let rangeA: ComparisonDateRange
        let rangeB: ComparisonDateRange
    }

    init(
        state: SessionExplorerWindowState,
        searchDebounceInterval: TimeInterval = SessionExplorerViewModel.defaultSearchDebounceInterval,
        diagnosticsScanner: TokenWasteDiagnosticsScanner = .shared
    ) {
        self.state = state
        self.searchDebounceInterval = searchDebounceInterval
        self.diagnosticsScanner = diagnosticsScanner
        comparisonCriteria = ComparisonCriteria(
            mode: state.mode,
            rangeA: state.compareRangeA,
            rangeB: state.compareRangeB
        )
    }

    func bind(to store: Store) {
        if isBound, self.store === store {
            syncCriteriaFromState()
            recomputeVisibleSessionsIfNeeded()
            recomputeComparisonIfNeeded()
            scanOptimizeDiagnosticsIfNeeded()
            return
        }

        unbind()
        self.store = store
        isBound = true

        syncStoreSnapshot(store.snapshot, fallbackDate: store.now())
        isRefreshingSessionIndex = store.isRefreshingSessionIndex
        currencyDisplayContext = store.currencyDisplayContext
        hidePersonalInfo = store.quotaSettings.hidePersonalInfo
        exportNotice = store.exportNotice
        syncCriteriaFromState()
        applyIndexedSessions(store.indexedSessions, forceFacetUpdate: facetRecomputationCount == 0)
        recomputeComparisonIfNeeded()
        scanOptimizeDiagnosticsIfNeeded()

        installStoreSubscriptions(for: store)
        installStateSubscriptions()
    }

    func unbind() {
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil
        storeCancellables.removeAll()
        stateCancellables.removeAll()
        state.onBatchUpdateComplete = nil
        exportNotice = nil
        isBound = false
    }

    func resolvedSelection(for selectedSessionID: String?) -> IndexedSession? {
        if let selectedSessionID, let match = visibleSessionsByID[selectedSessionID] {
            return match
        }
        return visibleSessions.first
    }

    func refreshSessionIndexIfNeeded() {
        store?.refreshSessionIndexIfNeeded()
    }

    func refreshSessionIndex(forceFullScan: Bool) {
        store?.refreshSessionIndex(forceFullScan: forceFullScan)
    }

    func notifyExported(url: URL, sessionCount: Int) {
        let detail = SessionExplorerCSVExporter.exportNoticeDetail(sessionCount: sessionCount)
        store?.notifyExported(url: url, detail: detail)
    }

    func dismissExportNotice() {
        store?.dismissExportNotice()
        if store == nil { exportNotice = nil }
    }
}

private extension SessionExplorerViewModel {
    func installStoreSubscriptions(for store: Store) {
        store.sessionExplorerStore.$indexedSessions
            .dropFirst()
            .sink { [weak self] sessions in
                self?.applyIndexedSessions(sessions, forceFacetUpdate: false)
            }
            .store(in: &storeCancellables)

        store.sessionExplorerStore.$isRefreshingSessionIndex
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] isRefreshing in
                self?.isRefreshingSessionIndex = isRefreshing
            }
            .store(in: &storeCancellables)

        store.usageStore.$snapshot
            .dropFirst()
            .sink { [weak self, weak store] snapshot in
                guard let self else { return }
                syncStoreSnapshot(snapshot, fallbackDate: store?.now() ?? Date())
                recomputeVisibleSessionsIfNeeded()
                recomputeComparisonIfNeeded()
            }
            .store(in: &storeCancellables)

        store.quotaStore.$quotaSettings
            .map { $0.preferredCurrency.resolved() }
            .removeDuplicates()
            .combineLatest(store.usageStore.$exchangeRates.removeDuplicates())
            .map { CurrencyDisplayContext(currency: $0, exchangeRates: $1) }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] context in
                self?.currencyDisplayContext = context
            }
            .store(in: &storeCancellables)

        store.quotaStore.$quotaSettings.map(\.hidePersonalInfo).removeDuplicates().dropFirst()
            .sink { [weak self] in self?.hidePersonalInfo = $0 }
            .store(in: &storeCancellables)

        store.usageStore.$exportNotice
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] notice in
                self?.exportNotice = notice
            }
            .store(in: &storeCancellables)
    }

    func installStateSubscriptions() {
        state.$datePreset.dropFirst().removeDuplicates()
            .sink { [weak self] value in self?.updateCriteria { $0.datePreset = value } }
            .store(in: &stateCancellables)

        state.$selectedAgentID.dropFirst().removeDuplicates()
            .sink { [weak self] value in self?.updateCriteria { $0.selectedAgentID = value } }
            .store(in: &stateCancellables)

        state.$selectedModelID.dropFirst().removeDuplicates()
            .sink { [weak self] value in self?.updateCriteria { $0.selectedModelID = value } }
            .store(in: &stateCancellables)

        state.$selectedProjectKey.dropFirst().removeDuplicates()
            .sink { [weak self] value in self?.updateCriteria { $0.selectedProjectKey = value } }
            .store(in: &stateCancellables)

        state.$selectedSessionIDsFilter.dropFirst().removeDuplicates()
            .sink { [weak self] value in self?.updateCriteria { $0.selectedSessionIDsFilter = value } }
            .store(in: &stateCancellables)

        state.$sortField.dropFirst().removeDuplicates()
            .sink { [weak self] value in self?.updateCriteria { $0.sortField = value } }
            .store(in: &stateCancellables)

        state.$sortAscending.dropFirst().removeDuplicates()
            .sink { [weak self] value in self?.updateCriteria { $0.sortAscending = value } }
            .store(in: &stateCancellables)

        state.$searchText.dropFirst().removeDuplicates()
            .sink { [weak self] value in self?.handleSearchTextChange(value) }
            .store(in: &stateCancellables)

        state.$mode.dropFirst().removeDuplicates()
            .sink { [weak self] value in self?.updateComparisonCriteria { $0.mode = value } }
            .store(in: &stateCancellables)

        installOptimizeStateSubscriptions()

        state.$compareRangeA.dropFirst().removeDuplicates()
            .sink { [weak self] value in self?.updateComparisonCriteria { $0.rangeA = value } }
            .store(in: &stateCancellables)

        state.$compareRangeB.dropFirst().removeDuplicates()
            .sink { [weak self] value in self?.updateComparisonCriteria { $0.rangeB = value } }
            .store(in: &stateCancellables)

        state.onBatchUpdateComplete = { [weak self] in
            self?.recomputeVisibleSessionsIfNeeded()
            self?.recomputeComparisonIfNeeded()
            self?.scanOptimizeDiagnosticsIfNeeded()
        }
    }

    func syncStoreSnapshot(_ snapshot: UsageSnapshot?, fallbackDate: Date) {
        self.snapshot = snapshot
        snapshotRevision &+= 1
        activeCalendar = snapshot?.calendar ?? .current
        referenceDate = snapshot?.generatedAt ?? fallbackDate
    }

    func syncCriteriaFromState() {
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil
        criteria = QueryCriteria(
            datePreset: state.datePreset,
            selectedAgentID: state.selectedAgentID,
            selectedModelID: state.selectedModelID,
            selectedProjectKey: state.selectedProjectKey,
            selectedSessionIDsFilter: state.selectedSessionIDsFilter,
            debouncedSearchText: state.searchText,
            sortField: state.sortField,
            sortAscending: state.sortAscending
        )
        comparisonCriteria = ComparisonCriteria(
            mode: state.mode,
            rangeA: state.compareRangeA,
            rangeB: state.compareRangeB
        )
    }

    func updateCriteria(_ mutate: (inout QueryCriteria) -> Void) {
        mutate(&criteria)
        guard !state.isBatchUpdating else { return }
        recomputeVisibleSessionsIfNeeded()
    }

    func updateComparisonCriteria(_ mutate: (inout ComparisonCriteria) -> Void) {
        mutate(&comparisonCriteria)
        guard !state.isBatchUpdating else { return }
        recomputeComparisonIfNeeded()
    }

    func recomputeComparisonIfNeeded() {
        guard comparisonCriteria.mode == .compare else { return }
        let key = ComparisonCacheKey(
            snapshotRevision: snapshotRevision,
            calendar: activeCalendar,
            rangeA: comparisonCriteria.rangeA,
            rangeB: comparisonCriteria.rangeB
        )
        if lastAppliedComparisonKey == key, comparisonResult != nil {
            return
        }
        lastAppliedComparisonKey = key
        comparisonExecutionCount += 1
        comparisonResult = PeriodComparisonEngine.compare(
            dailyContributions: snapshot?.dailyContributions ?? [],
            projectUsage: snapshot?.projectUsage,
            rangeA: key.rangeA,
            rangeB: key.rangeB,
            calendar: key.calendar
        )
    }

    func handleSearchTextChange(_ newValue: String) {
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil

        if newValue.isEmpty || searchDebounceInterval <= 0 {
            criteria.debouncedSearchText = newValue
            if !state.isBatchUpdating {
                recomputeVisibleSessionsIfNeeded()
            }
            return
        }

        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isBound else { return }
                self.searchDebounceWorkItem = nil
                self.criteria.debouncedSearchText = newValue
                self.recomputeVisibleSessionsIfNeeded()
            }
        }
        searchDebounceWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + searchDebounceInterval, execute: workItem)
    }

    func applyIndexedSessions(_ sessions: [IndexedSession], forceFacetUpdate: Bool) {
        let didChange = forceFacetUpdate || sessions != indexedSessions
        guard didChange else {
            recomputeVisibleSessionsIfNeeded()
            return
        }
        indexedSessions = sessions
        indexedSessionsRevision &+= 1
        totalIndexedCount = sessions.count
        recomputeFacets(from: sessions)
        recomputeVisibleSessionsIfNeeded()
    }

    func recomputeFacets(from sessions: [IndexedSession]) {
        facetRecomputationCount += 1
        agentOptions = Self.computeAvailableAgents(in: sessions)
        modelOptions = Self.computeAvailableModels(in: sessions)
    }

    func recomputeVisibleSessionsIfNeeded() {
        let query = SessionQuery(
            dateFilter: SessionExplorerWindowState.resolvedDateFilter(
                for: criteria.datePreset,
                referenceDate: referenceDate,
                calendar: activeCalendar
            ),
            agentFilter: criteria.selectedAgentID,
            modelFilter: criteria.selectedModelID,
            projectFilter: criteria.selectedProjectKey,
            sessionIDsFilter: criteria.selectedSessionIDsFilter,
            searchText: criteria.debouncedSearchText,
            sortField: criteria.sortField,
            sortAscending: criteria.sortAscending
        )

        if lastAppliedRevision == indexedSessionsRevision, lastAppliedQuery == query {
            return
        }

        lastAppliedRevision = indexedSessionsRevision
        lastAppliedQuery = query
        queryExecutionCount += 1

        let results = SessionQueryEngine.filterAndSort(sessions: indexedSessions, query: query)
        var byID: [String: IndexedSession] = [:]
        byID.reserveCapacity(results.count)
        for session in results {
            byID[session.id] = session
        }
        visibleSessionsByID = byID
        visibleSessions = results
    }
}
