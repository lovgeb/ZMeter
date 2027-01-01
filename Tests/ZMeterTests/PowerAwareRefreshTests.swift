import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
import ZMeterShared

private final class PowerRefreshTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    private var installedScanCount = 0

    init(_ initial: Date) {
        current = initial
    }

    func now() -> Date { lock.withLock { current } }
    func recordInstalledScan() { lock.withLock { installedScanCount += 1 } }
    func installedScans() -> Int { lock.withLock { installedScanCount } }
}

private final class PowerRefreshTestState: @unchecked Sendable {
    private let lock = NSLock()
    private var battery = false
    private var lowPower = false
    private var thermal: ProcessInfo.ThermalState = .nominal

    func onBattery() -> Bool { lock.withLock { battery } }
    func isLowPowerModeEnabled() -> Bool { lock.withLock { lowPower } }
    func thermalState() -> ProcessInfo.ThermalState { lock.withLock { thermal } }

    func set(
        onBattery: Bool? = nil,
        lowPowerMode: Bool? = nil,
        thermalState: ProcessInfo.ThermalState? = nil
    ) {
        lock.lock()
        if let onBattery { battery = onBattery }
        if let lowPowerMode { lowPower = lowPowerMode }
        if let thermalState { thermal = thermalState }
        lock.unlock()
    }
}

final class PowerAwareRefreshTests: XCTestCase {
    private func makeIsolatedDefaults() throws -> UserDefaults {
        let suiteName = "ZMeterTests.PowerAwareRefresh.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        return defaults
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterPowerRefreshTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 2.0, condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
    }

    @MainActor
    private func makeStore(
        clock: PowerRefreshTestClock,
        powerState: PowerRefreshTestState
    ) throws -> Store {
        let defaults = try makeIsolatedDefaults()
        let dir = try makeTempDir()
        let service = TokscaleService(
            userDefaults: defaults,
            now: { clock.now() },
            tokscaleCandidatePaths: ["/mock/tokscale"],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/mock/tokscale" },
            commandRunner: { argv, _, _, _ in
                if argv.contains("graph") {
                    return Data(#"{"summary":{"totalTokens":0},"contributions":[]}"#.utf8)
                }
                return argv.contains("usage") ? Data("[]".utf8) : Data()
            }
        )
        let detector = InstalledAgentDetector(
            appDirs: [],
            extraPathDirs: [],
            extensionDirs: [],
            useLoginShellPATH: false,
            useLaunchServices: true,
            launchServicesResolver: { _ in
                clock.recordInstalledScan()
                return nil
            }
        )
        return Store(
            service: service,
            defaults: defaults,
            installedAgentDetector: detector,
            now: { clock.now() },
            snapshotCache: SnapshotCache(
                cacheURL: dir.appending(component: "snapshot.json", directoryHint: .notDirectory)
            ),
            widgetSnapshotStore: WidgetSnapshotStore(
                fileURL: dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
            ),
            widgetReloader: DebouncedWidgetReloader(debounceInterval: 0) {},
            onBatteryProvider: { powerState.onBattery() },
            isLowPowerModeEnabled: { powerState.isLowPowerModeEnabled() },
            thermalStateProvider: { powerState.thermalState() }
        )
    }

    func testAutoIntervalThrottlesUnderLowPowerAndHighThermalStates() {
        XCTAssertEqual(
            Store.nextRefreshInterval(
                for: .auto, onBattery: false, isIdle: false, isLowPowerModeEnabled: true, thermalState: .nominal
            ),
            1800
        )
        XCTAssertEqual(
            Store.nextRefreshInterval(
                for: .auto, onBattery: false, isIdle: false, isLowPowerModeEnabled: false, thermalState: .serious
            ),
            1800
        )
        XCTAssertEqual(
            Store.nextRefreshInterval(
                for: .auto, onBattery: false, isIdle: false, isLowPowerModeEnabled: false, thermalState: .critical
            ),
            1800
        )
        XCTAssertEqual(
            Store.nextRefreshInterval(
                for: .auto, onBattery: false, isIdle: false, isLowPowerModeEnabled: false, thermalState: .nominal
            ),
            60
        )
        XCTAssertEqual(
            Store.nextRefreshInterval(
                for: .auto, onBattery: false, isIdle: false, isLowPowerModeEnabled: false, thermalState: .fair
            ),
            60
        )
        XCTAssertEqual(
            Store.nextRefreshInterval(
                for: .auto, onBattery: true, isIdle: true, isLowPowerModeEnabled: false, thermalState: .fair
            ),
            540
        )
    }

    func testFixedAndManualIntervalsUnaffectedByPowerOrThermalState() {
        XCTAssertEqual(
            Store.nextRefreshInterval(
                for: .oneMinute, onBattery: true, isIdle: true, isLowPowerModeEnabled: true, thermalState: .critical
            ),
            60
        )
        XCTAssertEqual(
            Store.nextRefreshInterval(
                for: .fiveMinutes, onBattery: true, isIdle: true, isLowPowerModeEnabled: true, thermalState: .critical
            ),
            300
        )
        XCTAssertEqual(
            Store.nextRefreshInterval(
                for: .fifteenMinutes, onBattery: true, isIdle: true, isLowPowerModeEnabled: true,
                thermalState: .critical
            ),
            900
        )
        XCTAssertEqual(
            Store.nextRefreshInterval(
                for: .thirtyMinutes, onBattery: true, isIdle: true, isLowPowerModeEnabled: true, thermalState: .critical
            ),
            1800
        )
        XCTAssertNil(
            Store.nextRefreshInterval(
                for: .manual, onBattery: true, isIdle: true, isLowPowerModeEnabled: true, thermalState: .critical
            )
        )
    }

    @MainActor
    func testPowerAndThermalNotificationsRescheduleTimerAndSkipNonForcedLocalScans() throws {
        let clock = PowerRefreshTestClock(Date(timeIntervalSince1970: 1_760_000_000))
        let powerState = PowerRefreshTestState()
        let store = try makeStore(clock: clock, powerState: powerState)

        store.setRefreshInterval(.auto)
        store.installLifecycleObservers()
        XCTAssertEqual(store.scheduledRefreshInterval, 60)

        powerState.set(lowPowerMode: true)
        NotificationCenter.default.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        waitUntil { store.scheduledRefreshInterval == 1800 }
        XCTAssertEqual(store.scheduledRefreshInterval, 1800)

        store.refresh(force: false)
        waitUntil { !store.loading && !store.isQuotaRefreshing }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(clock.installedScans(), 0)

        store.refresh(force: true)
        waitUntil { !store.loading && !store.isQuotaRefreshing && clock.installedScans() > 0 }
        XCTAssertGreaterThan(clock.installedScans(), 0)

        powerState.set(lowPowerMode: false, thermalState: .nominal)
        NotificationCenter.default.post(name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        waitUntil { store.scheduledRefreshInterval == 60 }
        XCTAssertEqual(store.scheduledRefreshInterval, 60)
    }
}
