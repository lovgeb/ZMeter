import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private final class ProxyRefreshSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var graphCount = 0
    private var quotaCount = 0

    func record(_ argv: [String]) {
        lock.lock()
        defer { lock.unlock() }
        if argv.contains("graph") { graphCount += 1 }
        if argv.contains("usage") { quotaCount += 1 }
    }

    func counts() -> (graph: Int, quota: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (graphCount, quotaCount)
    }
}

private final class ProxyProbeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var startedContinuation: CheckedContinuation<Void, Never>?
    private var started = false
    private var cancelled = false

    func markStarted() {
        lock.lock()
        started = true
        let cont = startedContinuation
        startedContinuation = nil
        lock.unlock()
        cont?.resume()
    }

    func markCancelled() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func wasCancelled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func waitUntilStarted() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if started {
                lock.unlock()
                continuation.resume()
            } else {
                startedContinuation = continuation
                lock.unlock()
            }
        }
    }
}

final class NetworkProxyDraftAndProbeTests: XCTestCase {
    private var isolatedSuites: [String] = []

    override func tearDown() {
        NetworkProxyConfiguration.setActiveProxyURL(nil)
        for suite in isolatedSuites {
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        isolatedSuites.removeAll()
        super.tearDown()
    }

    @MainActor
    private func makeStore(spy: ProxyRefreshSpy? = nil) throws -> Store {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterProxyDraftTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "com.zmeter.tests.proxy.draft.\(UUID().uuidString)"
        isolatedSuites.append(suiteName)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))

        let service = TokscaleService(
            userDefaults: defaults,
            tokscaleCandidatePaths: ["/mock/tokscale"],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/mock/tokscale" },
            commandRunner: { argv, _, _, _ in
                spy?.record(argv)
                if argv.contains("graph") {
                    return Data(#"{"summary":{"totalTokens":0},"contributions":[]}"#.utf8)
                }
                if argv.contains("usage") { return Data("[]".utf8) }
                return Data(#"{"entries":[]}"#.utf8)
            }
        )
        return Store(
            service: service,
            defaults: defaults,
            snapshotCache: SnapshotCache(
                cacheURL: dir.appending(component: "snapshot.json", directoryHint: .notDirectory)
            ),
            widgetSnapshotStore: WidgetSnapshotStore(
                fileURL: dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
            ),
            widgetReloader: DebouncedWidgetReloader(debounceInterval: 0) {}
        )
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 2.0, condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
    }

    @MainActor
    func testProxyDraftSurvivesTabSwitchAndPopoverCloseAndShowsGeneralUnsavedDot() throws {
        let store = try makeStore()
        XCTAssertFalse(store.hasUnsavedNetworkProxyDraft)
        XCTAssertFalse(store.hasUnsavedGeneralDrafts)
        XCTAssertFalse(store.hasUnsavedSettingsDraft)
        XCTAssertFalse(
            SettingsNavigationHeader.showsUnsavedDot(
                for: .general,
                hasUnsavedGeneralDrafts: store.hasUnsavedGeneralDrafts,
                hasUnsavedProviderDrafts: false,
                hasUnsavedAdvancedDrafts: false
            )
        )

        store.openSettings(tab: .general)
        store.setNetworkProxyDraft("http://127.0.0.1:7890")

        XCTAssertTrue(store.hasUnsavedNetworkProxyDraft)
        XCTAssertTrue(store.hasUnsavedGeneralDrafts)
        XCTAssertTrue(store.hasUnsavedSettingsDraft)
        XCTAssertTrue(
            SettingsNavigationHeader.showsUnsavedDot(
                for: .general,
                hasUnsavedGeneralDrafts: store.hasUnsavedGeneralDrafts,
                hasUnsavedProviderDrafts: false,
                hasUnsavedAdvancedDrafts: false
            )
        )

        store.selectedSettingsTab = .providers
        store.isPopoverOpen = false
        store.selectedSettingsTab = .general
        XCTAssertEqual(store.networkProxyInput, "http://127.0.0.1:7890")
        XCTAssertTrue(store.hasUnsavedGeneralDrafts)

        store.clearNetworkProxyInput()
        XCTAssertEqual(store.networkProxyInput, "")
        XCTAssertFalse(store.hasUnsavedNetworkProxyDraft)
        XCTAssertFalse(store.hasUnsavedSettingsDraft)
    }

    @MainActor
    func testInlineProxyProbeReportsReachableAndUnreachableWithoutSaving() throws {
        let store = try makeStore()
        store.networkProxyProbeRunner = { endpoint in
            if endpoint.port == 7890 {
                return .reachable(latencyMilliseconds: 18)
            }
            return .unreachable(.connectionRefused)
        }

        store.setNetworkProxyDraft("http://127.0.0.1:7890")
        store.testNetworkProxyDraft()
        waitUntil { store.networkProxyProbeState == .reachable(latencyMilliseconds: 18) }
        XCTAssertEqual(store.networkProxyProbeState, .reachable(latencyMilliseconds: 18))
        XCTAssertEqual(store.networkProxyProbeState.reachableLabel(chinese: false), "Reachable · 18 ms")
        XCTAssertNil(store.quotaSettings.networkProxyURL)
        XCTAssertNil(NetworkProxyConfiguration.activeProxyURL)

        store.setNetworkProxyDraft("http://127.0.0.1:7899")
        XCTAssertEqual(store.networkProxyProbeState, .idle)
        store.testNetworkProxyDraft()
        waitUntil { store.networkProxyProbeState.isError }
        XCTAssertEqual(
            store.networkProxyProbeState,
            .failed(NetworkProxyProbeFailure.connectionRefused.localizedDescription())
        )
        XCTAssertNil(store.quotaSettings.networkProxyURL)

        store.setNetworkProxyDraft("ftp://127.0.0.1:21")
        store.testNetworkProxyDraft()
        XCTAssertEqual(
            store.networkProxyProbeState,
            .failed(NetworkProxyValidationError.unsupportedScheme.localizedDescription())
        )
    }

    func testEditingProxyDraftCancelsInFlightProbe() async throws {
        let gate = ProxyProbeGate()
        let store = try await MainActor.run {
            let store = try makeStore()
            store.networkProxyProbeRunner = { _ in
                gate.markStarted()
                return await withTaskCancellationHandler {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    return .reachable(latencyMilliseconds: 99)
                } onCancel: {
                    gate.markCancelled()
                }
            }
            store.setNetworkProxyDraft("http://127.0.0.1:7890")
            store.testNetworkProxyDraft()
            return store
        }

        await gate.waitUntilStarted()
        await MainActor.run {
            XCTAssertTrue(store.networkProxyProbeState.isProbing)
            store.setNetworkProxyDraft("http://127.0.0.1:7891")
            XCTAssertEqual(store.networkProxyProbeState, .idle)
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(gate.wasCancelled())
    }

    @MainActor
    func testSavingChangedProxyURLTriggersImmediateForcedRefresh() throws {
        let spy = ProxyRefreshSpy()
        let store = try makeStore(spy: spy)

        XCTAssertEqual(spy.counts().graph, 0)
        let firstSave = store.setNetworkProxyURL("http://127.0.0.1:7890")
        XCTAssertEqual(firstSave, .success("http://127.0.0.1:7890"))
        XCTAssertFalse(store.hasUnsavedNetworkProxyDraft)

        waitUntil { spy.counts().graph == 1 && !store.loading && !store.isQuotaRefreshing }
        XCTAssertEqual(spy.counts().graph, 1)

        let unchangedSave = store.setNetworkProxyURL("http://127.0.0.1:7890")
        XCTAssertEqual(unchangedSave, .success("http://127.0.0.1:7890"))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(spy.counts().graph, 1)

        let invalidSave = store.setNetworkProxyURL("not-a-proxy")
        XCTAssertEqual(invalidSave, .failure(.unsupportedScheme))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(spy.counts().graph, 1)
    }

    @MainActor
    func testNetworkProxySettingsRowFitsWithinPopoverWidthInDarkAndLightModes() throws {
        _ = NSApplication.shared
        let store = try makeStore()
        store.setNetworkProxyDraft("http://127.0.0.1:7890")
        store.networkProxyProbeState = .reachable(latencyMilliseconds: 18)

        for appearance in [NSAppearance.Name.darkAqua, NSAppearance.Name.aqua] {
            let hosting = NSHostingView(
                rootView: NetworkProxySettingsRow()
                    .environmentObjects(from: store)
                    .padding(.horizontal, ZMetrics.contentPadding)
                    .frame(width: ZMetrics.popoverWidth)
            )
            hosting.appearance = NSAppearance(named: appearance)
            hosting.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(hosting.fittingSize.width, ZMetrics.popoverWidth + 1)
        }
    }

    func testNewProxyAndThrottlingStringsAreLocalizedWithoutRegression() {
        let keys = [
            "Applies to app requests only; local addresses and CLI subprocesses bypass the proxy.",
            "Reachable · %d ms",
            "Proxy unreachable: connection refused.",
            "Proxy timed out after %d s.",
            "Proxy unreachable: host could not be reached.",
            "Could not resolve proxy host.",
            "Test proxy",
            "Auto: 1 min on power, 3 min on battery " +
                "(3× slower when idle, 30 min in Low Power Mode or thermal pressure)",
            "Low Power Mode active · Auto refresh slowed to 30 min, agent scans paused",
            "Thermal pressure active · Auto refresh slowed to 30 min, agent scans paused",
            "Low Power Mode & thermal pressure · Auto refresh slowed to 30 min, agent scans paused",
            "Auto refresh slowed to 30 min",
            "Low Power Mode is active. Background agent scans are paused.",
            "High thermal pressure detected. Background agent scans are paused.",
            "Low Power Mode and thermal pressure are active. Background agent scans are paused.",
            "Refresh now"
        ]
        for key in keys {
            let english = L(key, chinese: false)
            let chinese = L(key, chinese: true)
            XCTAssertFalse(english.isEmpty)
            XCTAssertFalse(chinese.isEmpty)
            XCTAssertNotEqual(english, chinese, "Missing Chinese translation for '\(key)'")
            XCTAssertFalse(chinese.contains("智能体"), "Use 'Agent' glossary term in '\(key)'")
        }
    }
}
