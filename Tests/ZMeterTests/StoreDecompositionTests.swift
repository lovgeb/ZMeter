import AppKit
import Combine
import Foundation
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore
import ZMeterShared

@MainActor
final class StoreDecompositionTests: XCTestCase {
    func testLiveActivityAndQuotaRefreshDoNotInvalidateSettingsOrSessionExplorer() throws {
        _ = NSApplication.shared
        let store = try makeIsolatedStore()
        var settingsRenders = 0
        var quotaSettingsBodies = 0
        var sessionExplorerBodies = 0

        let settingsState = SettingsWindowState(selectedTab: .providers)
        let settingsHost = makeHostedView(
            SettingsWindowView(state: settingsState, onRender: { settingsRenders += 1 })
                .environmentObjects(from: store)
        )
        let quotaSettingsHost = makeHostedView(
            QuotaSettingsView(selectedTab: .providers, onBodyEvaluation: { quotaSettingsBodies += 1 })
                .environmentObjects(from: store)
        )
        let (explorerViewModel, explorerHost) = makeBoundExplorerHost(
            store: store,
            onBodyEvaluation: { sessionExplorerBodies += 1 }
        )
        defer { explorerViewModel.unbind() }
        drainMainLoop(hosts: [settingsHost, quotaSettingsHost, explorerHost])

        let settingsBaseline = settingsRenders
        let quotaSettingsBaseline = quotaSettingsBodies
        let explorerBaseline = sessionExplorerBodies
        XCTAssertGreaterThan(settingsBaseline, 0)
        XCTAssertGreaterThan(quotaSettingsBaseline, 0)
        XCTAssertGreaterThan(explorerBaseline, 0)

        store.liveAgents = [makeLiveAgent()]
        store.localRuntimes = [LocalRuntimeSnapshot(kind: .ollama, port: 11434, isRunning: true)]
        store.isQuotaRefreshing = true
        store.isQuotaRefreshing = false
        drainMainLoop(hosts: [settingsHost, quotaSettingsHost, explorerHost])

        XCTAssertEqual(settingsRenders, settingsBaseline)
        XCTAssertEqual(quotaSettingsBodies, quotaSettingsBaseline)
        XCTAssertEqual(sessionExplorerBodies, explorerBaseline)
    }

    func testSettingsDraftTypingDoesNotInvalidateDashboardOrSubscriptionLedger() throws {
        _ = NSApplication.shared
        let store = try makeIsolatedStore()
        store.isShowingSettings = false
        var dashboardBodies = 0
        var ledgerBodies = 0

        let dashboardHost = makeHostedView(
            DashboardView(onBodyEvaluation: { dashboardBodies += 1 })
                .environmentObjects(from: store)
        )
        let ledgerState = SubscriptionLedgerWindowState(year: 2026)
        let ledgerHost = makeHostedView(
            SubscriptionLedgerWindowView(state: ledgerState, onBodyEvaluation: { ledgerBodies += 1 })
                .environmentObjects(from: store)
        )
        drainMainLoop(hosts: [dashboardHost, ledgerHost])

        let dashboardBaseline = dashboardBodies
        let ledgerBaseline = ledgerBodies
        XCTAssertGreaterThan(dashboardBaseline, 0)
        XCTAssertGreaterThan(ledgerBaseline, 0)

        store.settingsProviderKeyDrafts["openai"] = "sk-live-draft-1"
        store.settingsProviderKeyDrafts["openai"] = "sk-live-draft-12"
        store.settingsExtensionSecretDrafts["custom-ext"] = "secret-value"
        store.settingsAPIKeyInput = "zai-draft-key"
        drainMainLoop(hosts: [dashboardHost, ledgerHost])

        XCTAssertEqual(dashboardBodies, dashboardBaseline)
        XCTAssertEqual(ledgerBodies, ledgerBaseline)
    }

    func testSessionIndexMutationDoesNotInvalidateDashboard() throws {
        _ = NSApplication.shared
        let store = try makeIsolatedStore()
        var dashboardBodies = 0

        let dashboardHost = makeHostedView(
            DashboardView(onBodyEvaluation: { dashboardBodies += 1 })
                .environmentObjects(from: store)
        )
        drainMainLoop(hosts: [dashboardHost])

        let dashboardBaseline = dashboardBodies
        XCTAssertGreaterThan(dashboardBaseline, 0)

        store.isRefreshingSessionIndex = true
        store.indexedSessions = [makeIndexedSession()]
        store.isRefreshingSessionIndex = false
        drainMainLoop(hosts: [dashboardHost])

        XCTAssertEqual(dashboardBodies, dashboardBaseline)
    }

    private struct EvaluationCounts {
        var dashboard = 0
        var settings = 0
        var quotaSettings = 0
        var explorer = 0
        var ledger = 0
    }

    func testBackgroundRefreshCycleBenchmarkRecordsLowerInvalidationsPerPoll() throws {
        _ = NSApplication.shared
        let store = try makeIsolatedStore()
        var counts = EvaluationCounts()

        let (explorerViewModel, explorerHost) = makeBoundExplorerHost(
            store: store,
            onBodyEvaluation: { counts.explorer += 1 }
        )
        defer { explorerViewModel.unbind() }
        let hosts: [NSView] = [
            makeHostedView(
                DashboardView(onBodyEvaluation: { counts.dashboard += 1 })
                    .environmentObjects(from: store)
            ),
            makeHostedView(
                SettingsWindowView(
                    state: SettingsWindowState(selectedTab: .providers),
                    onRender: { counts.settings += 1 }
                ).environmentObjects(from: store)
            ),
            makeHostedView(
                QuotaSettingsView(selectedTab: .menuBar, onBodyEvaluation: { counts.quotaSettings += 1 })
                    .environmentObjects(from: store)
            ),
            explorerHost,
            makeHostedView(
                SubscriptionLedgerWindowView(
                    state: SubscriptionLedgerWindowState(year: 2026),
                    onBodyEvaluation: { counts.ledger += 1 }
                ).environmentObjects(from: store)
            )
        ]
        drainMainLoop(hosts: hosts)

        let before = counts
        let monolithicBroadcastBaseline = 5 * hosts.count

        store.liveAgents = [makeLiveAgent()]
        store.localRuntimes = [LocalRuntimeSnapshot(kind: .ollama, port: 11434, isRunning: true)]
        store.isQuotaRefreshing = true
        store.indexedSessions = [makeIndexedSession()]
        store.settingsProviderKeyDrafts["openai"] = "sk-typing"
        drainMainLoop(hosts: hosts)

        let dashboardDelta = counts.dashboard - before.dashboard
        let quotaSettingsDelta = counts.quotaSettings - before.quotaSettings
        let totalDelta = dashboardDelta
            + (counts.settings - before.settings)
            + quotaSettingsDelta
            + (counts.explorer - before.explorer)
            + (counts.ledger - before.ledger)

        // Adding a running local runtime legitimately reveals LocalRuntimesCardView inside the
        // ScrollView, updating DashboardViewState.scrollContentHeight via ContentHeightKey once.
        XCTAssertLessThanOrEqual(dashboardDelta, 1)
        XCTAssertEqual(quotaSettingsDelta, 0)
        XCTAssertLessThan(totalDelta, monolithicBroadcastBaseline)
    }

    func testSubStoreEmissionsAreDomainIsolatedAndKeepForwardingSync() throws {
        let store = try makeIsolatedStore()
        var rootEmissions = 0
        var usageEmissions = 0
        var quotaEmissions = 0
        var liveEmissions = 0
        var subEmissions = 0
        var explorerEmissions = 0
        var settingsEmissions = 0

        let cancellables: [AnyCancellable] = [
            store.objectWillChange.sink { _ in rootEmissions += 1 },
            store.usageStore.objectWillChange.sink { _ in usageEmissions += 1 },
            store.quotaStore.objectWillChange.sink { _ in quotaEmissions += 1 },
            store.liveActivityStore.objectWillChange.sink { _ in liveEmissions += 1 },
            store.subscriptionStore.objectWillChange.sink { _ in subEmissions += 1 },
            store.sessionExplorerStore.objectWillChange.sink { _ in explorerEmissions += 1 },
            store.settingsStore.objectWillChange.sink { _ in settingsEmissions += 1 }
        ]
        defer { cancellables.forEach { $0.cancel() } }

        store.errorMessage = "scan failed"
        XCTAssertEqual(store.lastError?.summary, "scan failed")
        XCTAssertEqual(usageEmissions, 2)
        XCTAssertEqual(rootEmissions, 0)

        store.isQuotaRefreshing = true
        XCTAssertEqual(quotaEmissions, 1)

        store.liveAgents = [makeLiveAgent()]
        XCTAssertEqual(liveEmissions, 1)

        store.subscriptions = [:]
        XCTAssertEqual(subEmissions, 1)

        store.indexedSessions = [makeIndexedSession()]
        XCTAssertEqual(explorerEmissions, 1)

        store.settingsAPIKeyInput = "zai-key"
        XCTAssertEqual(store.settingsProviderKeyDrafts["z.ai"], "zai-key")
        XCTAssertGreaterThan(settingsEmissions, 0)
        XCTAssertEqual(rootEmissions, 0)
    }
}

private extension StoreDecompositionTests {
    func makeBoundExplorerHost(
        store: Store,
        onBodyEvaluation: @escaping @MainActor () -> Void
    ) -> (SessionExplorerViewModel, NSView) {
        let state = SessionExplorerWindowState()
        let viewModel = SessionExplorerViewModel(state: state)
        viewModel.bind(to: store)
        let host = makeHostedView(
            SessionExplorerWindowView(
                viewModel: viewModel,
                state: state,
                onBodyEvaluation: onBodyEvaluation
            )
        )
        return (viewModel, host)
    }

    func makeHostedView<Content: View>(_ view: Content) -> NSHostingView<Content> {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 420, height: 600)
        host.layoutSubtreeIfNeeded()
        return host
    }

    private func drainMainLoop(hosts: [NSView]) {
        for host in hosts {
            host.layoutSubtreeIfNeeded()
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
        for host in hosts {
            host.layoutSubtreeIfNeeded()
        }
    }

    private func makeLiveAgent() -> LiveAgent {
        LiveAgent(
            id: "claude",
            hour: LiveAgent.HourStat(tokens: 1200, messages: 3),
            lastActivity: Date(timeIntervalSince1970: 1_760_000_100),
            today: Bucket(),
            models: ["claude-sonnet-4"]
        )
    }

    private func makeIndexedSession() -> IndexedSession {
        let base = Date(timeIntervalSince1970: 1_760_000_000)
        return IndexedSession(
            id: "session-1",
            agentID: "claude",
            dayKey: "2026-12-28",
            startedAt: base,
            endedAt: base.addingTimeInterval(300),
            primaryModel: "claude-sonnet-4-6",
            modelsUsed: ["claude-sonnet-4-6"],
            inputTokens: 5000,
            outputTokens: 1000,
            estimatedCostUSD: 1.25,
            turnCount: 2,
            projectKey: "proj-1",
            projectName: "ZMeter",
            gitBranch: "main"
        )
    }

    private func makeIsolatedStore() throws -> Store {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterStoreDecompTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "ZMeterTests.StoreDecomposition.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let service = TokscaleService(
            userDefaults: defaults,
            tokscaleCandidatePaths: ["/mock/tokscale"],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/mock/tokscale" },
            commandRunner: { _, _, _, _ in Data() }
        )
        return Store(
            service: service,
            defaults: defaults,
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "snapshot.json")),
            widgetSnapshotStore: WidgetSnapshotStore(fileURL: dir.appending(component: "widget.json")),
            widgetReloader: DebouncedWidgetReloader(debounceInterval: 0) {}
        )
    }
}
