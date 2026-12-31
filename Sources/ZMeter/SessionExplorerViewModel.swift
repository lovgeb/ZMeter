import Combine
import Foundation
import ZMeterCore

/// Main-actor-confined reusable `"yyyy-MM-dd"` formatter whose `timeZone` updates
/// only when the active calendar time zone changes.
@MainActor
final class SessionExplorerDayKeyFormatter {
    private let formatter: DateFormatter
    private var cachedTimeZone: TimeZone?
    private(set) var timeZoneUpdateCount = 0

    init() {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        self.formatter = formatter
    }

    func dayKey(for date: Date, timeZone: TimeZone) -> String {
        if cachedTimeZone != timeZone {
            formatter.timeZone = timeZone
            cachedTimeZone = timeZone
            timeZoneUpdateCount += 1
        }
        return formatter.string(from: date)
    }
}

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
    @Published private(set) var snapshot: UsageSnapshot?

    private(set) var queryExecutionCount = 0
    private(set) var facetRecomputationCount = 0
    private(set) var isBound = false

    private let state: SessionExplorerWindowState
    private let searchDebounceInterval: TimeInterval
    private weak var store: Store?

    private var storeCancellables = Set<AnyCancellable>()
    private var stateCancellables = Set<AnyCancellable>()
    private var searchDebounceWorkItem: DispatchWorkItem?

    private var indexedSessions: [IndexedSession] = []
    private var indexedSessionsRevision = 0
    private var visibleSessionsByID: [String: IndexedSession] = [:]

    private(set) var activeCalendar: Calendar = .current
    private(set) var referenceDate: Date = .init()
    private var criteria = QueryCriteria()
    private var lastAppliedRevision: Int?
    private var lastAppliedQuery: SessionQuery?

    private struct QueryCriteria: Equatable {
        var datePreset: SessionExplorerDatePreset = .all
        var selectedAgentID: String?
        var selectedModelID: String?
        var selectedProjectKey: String?
        var debouncedSearchText = ""
        var sortField: SessionSortField = .startTime
        var sortAscending = false
    }

    init(
        state: SessionExplorerWindowState,
        searchDebounceInterval: TimeInterval = SessionExplorerViewModel.defaultSearchDebounceInterval
    ) {
        self.state = state
        self.searchDebounceInterval = searchDebounceInterval
    }

    func bind(to store: Store) {
        if isBound, self.store === store {
            syncCriteriaFromState()
            recomputeVisibleSessionsIfNeeded()
            return
        }

        unbind()
        self.store = store
        isBound = true

        syncStoreSnapshot(store.snapshot, fallbackDate: store.now())
        isRefreshingSessionIndex = store.isRefreshingSessionIndex
        currencyDisplayContext = store.currencyDisplayContext
        syncCriteriaFromState()
        applyIndexedSessions(store.indexedSessions, forceFacetUpdate: facetRecomputationCount == 0)

        installStoreSubscriptions(for: store)
        installStateSubscriptions()
    }

    func unbind() {
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil
        storeCancellables.removeAll()
        stateCancellables.removeAll()
        state.onBatchUpdateComplete = nil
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

    private func installStoreSubscriptions(for store: Store) {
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
    }

    private func installStateSubscriptions() {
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

        state.$sortField.dropFirst().removeDuplicates()
            .sink { [weak self] value in self?.updateCriteria { $0.sortField = value } }
            .store(in: &stateCancellables)

        state.$sortAscending.dropFirst().removeDuplicates()
            .sink { [weak self] value in self?.updateCriteria { $0.sortAscending = value } }
            .store(in: &stateCancellables)

        state.$searchText.dropFirst().removeDuplicates()
            .sink { [weak self] value in self?.handleSearchTextChange(value) }
            .store(in: &stateCancellables)

        state.onBatchUpdateComplete = { [weak self] in
            self?.recomputeVisibleSessionsIfNeeded()
        }
    }

    private func syncStoreSnapshot(_ snapshot: UsageSnapshot?, fallbackDate: Date) {
        self.snapshot = snapshot
        activeCalendar = snapshot?.calendar ?? .current
        referenceDate = snapshot?.generatedAt ?? fallbackDate
    }

    private func syncCriteriaFromState() {
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil
        criteria = QueryCriteria(
            datePreset: state.datePreset,
            selectedAgentID: state.selectedAgentID,
            selectedModelID: state.selectedModelID,
            selectedProjectKey: state.selectedProjectKey,
            debouncedSearchText: state.searchText,
            sortField: state.sortField,
            sortAscending: state.sortAscending
        )
    }

    private func updateCriteria(_ mutate: (inout QueryCriteria) -> Void) {
        mutate(&criteria)
        guard !state.isBatchUpdating else { return }
        recomputeVisibleSessionsIfNeeded()
    }

    private func handleSearchTextChange(_ newValue: String) {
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

    private func applyIndexedSessions(_ sessions: [IndexedSession], forceFacetUpdate: Bool) {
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

    private func recomputeFacets(from sessions: [IndexedSession]) {
        facetRecomputationCount += 1
        agentOptions = Self.computeAvailableAgents(in: sessions)
        modelOptions = Self.computeAvailableModels(in: sessions)
    }

    private func recomputeVisibleSessionsIfNeeded() {
        let query = SessionQuery(
            dateFilter: SessionExplorerWindowState.resolvedDateFilter(
                for: criteria.datePreset,
                referenceDate: referenceDate,
                calendar: activeCalendar
            ),
            agentFilter: criteria.selectedAgentID,
            modelFilter: criteria.selectedModelID,
            projectFilter: criteria.selectedProjectKey,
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

    private static func computeAvailableAgents(in sessions: [IndexedSession]) -> [String] {
        var totals: [String: Double] = [:]
        for session in sessions {
            totals[session.agentID, default: 0] += session.estimatedCostUSD + Double(session.totalTokens) * 1e-9
        }
        return totals
            .sorted { $0.value > $1.value }
            .prefix(5)
            .map(\.key)
    }

    private static func computeAvailableModels(in sessions: [IndexedSession]) -> [String] {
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
