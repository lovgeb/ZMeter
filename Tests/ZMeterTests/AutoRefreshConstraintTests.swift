import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private struct ConstraintSpyCounts: Equatable {
    let graph: Int
    let quota: Int
    let installed: Int
}

private final class ConstraintTestSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var graphCount = 0
    private var quotaCount = 0
    private var installedScans = 0

    func recordCommand(_ argv: [String]) {
        lock.lock()
        defer { lock.unlock() }
        if argv.contains("graph") { graphCount += 1 }
        if argv.contains("usage") { quotaCount += 1 }
    }

    func recordInstalledScan() {
        lock.lock()
        defer { lock.unlock() }
        installedScans += 1
    }

    func snapshot() -> ConstraintSpyCounts {
        lock.lock()
        defer { lock.unlock() }
        return ConstraintSpyCounts(graph: graphCount, quota: quotaCount, installed: installedScans)
    }
}

final class AutoRefreshConstraintTests: XCTestCase {
    private var isolatedSuites: [String] = []

    override func tearDown() {
        for suite in isolatedSuites {
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        isolatedSuites.removeAll()
        super.tearDown()
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 2.0, condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
    }

    @MainActor
    private func makeConstrainedStore(
        spy: ConstraintTestSpy,
        isLowPowerModeEnabled: @escaping () -> Bool,
        thermalStateProvider: @escaping () -> ProcessInfo.ThermalState
    ) throws -> Store {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterThrottleRefresh-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "com.zmeter.tests.throttle.refresh.\(UUID().uuidString)"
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
                spy.recordCommand(argv)
                if argv.contains("graph") {
                    return Data(#"{"summary":{"totalTokens":0},"contributions":[]}"#.utf8)
                }
                if argv.contains("usage") { return Data("[]".utf8) }
                return Data(#"{"entries":[]}"#.utf8)
            }
        )
        let detector = InstalledAgentDetector(
            appDirs: [],
            extraPathDirs: [],
            extensionDirs: [],
            useLoginShellPATH: false,
            useLaunchServices: true,
            launchServicesResolver: { _ in
                spy.recordInstalledScan()
                return nil
            }
        )
        return Store(
            service: service,
            defaults: defaults,
            installedAgentDetector: detector,
            snapshotCache: SnapshotCache(
                cacheURL: dir.appending(component: "snapshot.json", directoryHint: .notDirectory)
            ),
            widgetSnapshotStore: WidgetSnapshotStore(
                fileURL: dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
            ),
            widgetReloader: DebouncedWidgetReloader(debounceInterval: 0) {},
            isLowPowerModeEnabled: isLowPowerModeEnabled,
            thermalStateProvider: thermalStateProvider
        )
    }

    func testAutoRefreshConstraintReasonResolvesMatrix() {
        let resolve = AutoRefreshConstraintReason.resolve(
            refreshInterval:isLowPowerModeEnabled:thermalState:
        )
        XCTAssertNil(resolve(.auto, false, .nominal))
        XCTAssertNil(resolve(.auto, false, .fair))
        XCTAssertEqual(resolve(.auto, true, .nominal), .lowPowerMode)
        XCTAssertEqual(resolve(.auto, false, .serious), .thermalPressure)
        XCTAssertEqual(resolve(.auto, false, .critical), .thermalPressure)
        XCTAssertEqual(resolve(.auto, true, .critical), .lowPowerModeAndThermalPressure)

        for nonAuto in [RefreshInterval.oneMinute, .fiveMinutes, .fifteenMinutes, .thirtyMinutes, .manual] {
            XCTAssertNil(resolve(nonAuto, true, .critical))
        }
    }

    @MainActor
    func testStorePublishesConstraintChangesAndResetsDismissalAfterClearing() throws {
        var lowPower = false
        var thermal: ProcessInfo.ThermalState = .nominal

        let suiteName = "com.zmeter.tests.throttle.\(UUID().uuidString)"
        isolatedSuites.append(suiteName)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))

        let store = Store(
            defaults: defaults,
            isLowPowerModeEnabled: { lowPower },
            thermalStateProvider: { thermal }
        )
        XCTAssertNil(store.autoRefreshConstraintReason)
        XCTAssertFalse(store.showsAutoRefreshConstraintBanner)

        lowPower = true
        store.handlePowerOrThermalStateChanged()
        XCTAssertEqual(store.autoRefreshConstraintReason, .lowPowerMode)
        XCTAssertTrue(store.showsAutoRefreshConstraintBanner)

        store.dismissAutoRefreshConstraintBanner()
        XCTAssertFalse(store.showsAutoRefreshConstraintBanner)

        lowPower = false
        store.handlePowerOrThermalStateChanged()
        XCTAssertNil(store.autoRefreshConstraintReason)
        XCTAssertFalse(store.isAutoRefreshConstraintBannerDismissed)

        thermal = .serious
        store.handlePowerOrThermalStateChanged()
        XCTAssertEqual(store.autoRefreshConstraintReason, .thermalPressure)
        XCTAssertTrue(store.showsAutoRefreshConstraintBanner)

        store.setRefreshInterval(.fiveMinutes)
        XCTAssertNil(store.autoRefreshConstraintReason)
        XCTAssertFalse(store.showsAutoRefreshConstraintBanner)

        store.setRefreshInterval(.auto)
        XCTAssertEqual(store.autoRefreshConstraintReason, .thermalPressure)
        XCTAssertTrue(store.showsAutoRefreshConstraintBanner)
    }

    @MainActor
    func testManualRefreshIsNotBlockedWhenLowPowerModeThrottlingIsActive() throws {
        let spy = ConstraintTestSpy()
        let store = try makeConstrainedStore(
            spy: spy,
            isLowPowerModeEnabled: { true },
            thermalStateProvider: { .nominal }
        )

        XCTAssertEqual(store.autoRefreshConstraintReason, .lowPowerMode)
        XCTAssertTrue(store.isAutoRefreshConstrained)

        store.refresh(force: true)
        waitUntil {
            let counts = spy.snapshot()
            return counts.graph == 1 && counts.quota == 1 && counts.installed > 0
                && !store.loading && !store.isQuotaRefreshing
        }
        let counts = spy.snapshot()
        XCTAssertEqual(counts.graph, 1)
        XCTAssertEqual(counts.quota, 1)
        XCTAssertGreaterThan(counts.installed, 0)
    }

    @MainActor
    func testThrottlingIndicatorsRenderWithinPopoverWidth() throws {
        _ = NSApplication.shared
        let suiteName = "com.zmeter.tests.throttle.ui.\(UUID().uuidString)"
        isolatedSuites.append(suiteName)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))

        let store = Store(
            defaults: defaults,
            isLowPowerModeEnabled: { true },
            thermalStateProvider: { .nominal }
        )
        XCTAssertEqual(store.autoRefreshConstraintReason, .lowPowerMode)

        let settingsHost = NSHostingView(
            rootView: QuotaSettingsView(selectedTab: .general)
                .environmentObjects(from: store)
                .frame(width: ZMetrics.popoverWidth)
        )
        settingsHost.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(settingsHost.fittingSize.width, ZMetrics.popoverWidth + 1)

        let dashboardHost = NSHostingView(
            rootView: DashboardView(isSnapshot: true)
                .environmentObjects(from: store)
                .frame(width: ZMetrics.popoverWidth)
        )
        dashboardHost.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(dashboardHost.fittingSize.width, ZMetrics.popoverWidth + 1)
    }
}
