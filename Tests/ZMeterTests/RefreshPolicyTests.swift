import AppKit
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
import ZMeterShared

private final class RefreshPolicyMockClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    private var recordedArgvs: [[String]] = []
    private var installedScanCount = 0

    init(_ initial: Date) {
        current = initial
    }

    func now() -> Date { lock.withLock { current } }
    func advance(by interval: TimeInterval) { lock.withLock { current = current.addingTimeInterval(interval) } }
    func record(_ argv: [String]) { lock.withLock { recordedArgvs.append(argv) } }
    func recordInstalledScan() { lock.withLock { installedScanCount += 1 } }
    func graphCallCount() -> Int { lock.withLock { recordedArgvs.filter { $0.contains("graph") }.count } }
    func quotaCallCount() -> Int { lock.withLock { recordedArgvs.filter { $0.contains("usage") }.count } }
    func hourlyCallCount() -> Int { lock.withLock { recordedArgvs.filter { $0.contains("hourly") }.count } }
    func installedScans() -> Int { lock.withLock { installedScanCount } }
}

private enum RefreshPolicyTestSupport {
    static func makeHourKey(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar.current
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = Calendar.current.timeZone
        formatter.dateFormat = "yyyy-MM-dd'T'HH"
        return formatter.string(from: date)
    }

    static func makeHourlyPayload(hour: String, clients: [String]) -> Data {
        let clientList = clients.map { "\"\($0)\"" }.joined(separator: ",")
        let json = """
        {"entries":[{"hour":"\(hour)","clients":[\(clientList)],"models":["claude-opus-4-6"],
        "input":500,"output":0,"cacheRead":0,"cacheWrite":0,"messageCount":2}]}
        """
        return Data(json.utf8)
    }

    static func makeMockService(
        clock: RefreshPolicyMockClock,
        defaults: UserDefaults,
        commandHandler: (([String], Date) -> Data)? = nil
    ) -> TokscaleService {
        TokscaleService(
            userDefaults: defaults,
            now: { clock.now() },
            tokscaleCandidatePaths: ["/mock/tokscale"],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/mock/tokscale" },
            commandRunner: { argv, _, _, _ in
                clock.record(argv)
                let current = clock.now()
                if let commandHandler { return commandHandler(argv, current) }
                if argv.contains("graph") {
                    return Data(#"{"summary":{"totalTokens":0},"contributions":[]}"#.utf8)
                }
                if argv.contains("usage") { return Data("[]".utf8) }
                if argv.contains("hourly") {
                    return makeHourlyPayload(hour: makeHourKey(for: current), clients: ["claude", "codex"])
                }
                return Data()
            }
        )
    }
}

final class RefreshPolicyTests: XCTestCase {
    @MainActor
    private func makeTestStore(
        clock: RefreshPolicyMockClock,
        commandHandler: (([String], Date) -> Data)? = nil
    ) throws -> Store {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterRefreshPolicyTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "ZMeterTests.RefreshPolicy.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let service = RefreshPolicyTestSupport.makeMockService(
            clock: clock,
            defaults: defaults,
            commandHandler: commandHandler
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

    func testRefreshIntervalDerivesCacheTTLsAndAutomaticPolicy() {
        XCTAssertEqual(RefreshInterval.oneMinute.quotaCacheTTL, 60)
        XCTAssertEqual(RefreshInterval.oneMinute.hourlyCacheTTL, 60)
        XCTAssertTrue(RefreshInterval.oneMinute.allowsAutomaticRefresh)

        for interval in [RefreshInterval.auto, .fiveMinutes, .fifteenMinutes, .thirtyMinutes] {
            XCTAssertEqual(interval.quotaCacheTTL, 300)
            XCTAssertEqual(interval.hourlyCacheTTL, 120)
            XCTAssertTrue(interval.allowsAutomaticRefresh)
        }

        XCTAssertEqual(RefreshInterval.manual.quotaCacheTTL, 300)
        XCTAssertEqual(RefreshInterval.manual.hourlyCacheTTL, 120)
        XCTAssertFalse(RefreshInterval.manual.allowsAutomaticRefresh)

        XCTAssertEqual(Store.nextRefreshInterval(for: .auto, onBattery: false, isIdle: false), 60)
        XCTAssertEqual(Store.nextRefreshInterval(for: .auto, onBattery: false, isIdle: true), 180)
        XCTAssertEqual(Store.nextRefreshInterval(for: .auto, onBattery: true, isIdle: false), 180)
        XCTAssertEqual(Store.nextRefreshInterval(for: .auto, onBattery: true, isIdle: true), 540)
        XCTAssertNil(Store.nextRefreshInterval(for: .manual, onBattery: false, isIdle: false))
    }

    @MainActor
    func testOneMinuteIntervalRefreshesQuotaAndHourlyEvery60Seconds() throws {
        let clock = RefreshPolicyMockClock(Date(timeIntervalSince1970: 1_760_000_000))
        let store = try makeTestStore(clock: clock)
        store.setRefreshInterval(.oneMinute)
        XCTAssertEqual(store.quotaTTL, 60)
        XCTAssertEqual(store.hourlyTTL, 60)

        store.refresh()
        waitUntil {
            clock.graphCallCount() == 1 && clock.quotaCallCount() == 1 && clock.hourlyCallCount() == 1
                && !store.loading && !store.isQuotaRefreshing && !store.hourlyInflight
        }

        clock.advance(by: 30)
        store.refresh()
        waitUntil { clock.graphCallCount() == 2 && !store.loading }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(clock.quotaCallCount(), 1)
        XCTAssertEqual(clock.hourlyCallCount(), 1)

        clock.advance(by: 30)
        store.refresh()
        waitUntil {
            clock.graphCallCount() == 3 && clock.quotaCallCount() == 2 && clock.hourlyCallCount() == 2
                && !store.loading && !store.isQuotaRefreshing && !store.hourlyInflight
        }
        XCTAssertEqual(clock.quotaCallCount(), 2)
        XCTAssertEqual(clock.hourlyCallCount(), 2)
    }

    @MainActor
    func testAutoIntervalKeeps300sQuotaAnd120sHourlyTTLs() throws {
        let clock = RefreshPolicyMockClock(Date(timeIntervalSince1970: 1_760_000_000))
        let store = try makeTestStore(clock: clock)
        store.setRefreshInterval(.auto)
        XCTAssertEqual(store.quotaTTL, 300)
        XCTAssertEqual(store.hourlyTTL, 120)

        store.refresh()
        waitUntil {
            clock.graphCallCount() == 1 && clock.quotaCallCount() == 1 && clock.hourlyCallCount() == 1
                && !store.loading && !store.isQuotaRefreshing && !store.hourlyInflight
        }

        clock.advance(by: 60)
        store.refresh()
        waitUntil { clock.graphCallCount() == 2 && !store.loading }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(clock.quotaCallCount(), 1)
        XCTAssertEqual(clock.hourlyCallCount(), 1)

        clock.advance(by: 60)
        store.refresh()
        waitUntil {
            clock.graphCallCount() == 3 && clock.hourlyCallCount() == 2 && !store.loading && !store.hourlyInflight
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(clock.quotaCallCount(), 1)
        XCTAssertEqual(clock.hourlyCallCount(), 2)

        clock.advance(by: 180)
        store.refresh()
        waitUntil {
            clock.graphCallCount() == 4 && clock.quotaCallCount() == 2 && clock.hourlyCallCount() == 3
                && !store.loading && !store.isQuotaRefreshing && !store.hourlyInflight
        }
        XCTAssertEqual(clock.quotaCallCount(), 2)
        XCTAssertEqual(clock.hourlyCallCount(), 3)
    }

    @MainActor
    func testManualModePerformsZeroScansOnPopoverOpenButAllowsForcedRefresh() throws {
        let clock = RefreshPolicyMockClock(Date(timeIntervalSince1970: 1_760_000_000))
        let store = try makeTestStore(clock: clock)
        let delegate = AppDelegate(store: store, now: { clock.now() }, activateApp: {})
        store.setRefreshInterval(.manual)
        XCTAssertFalse(store.allowsAutomaticRefresh)
        XCTAssertNil(store.refreshTimer)

        let payload = RefreshPolicyTestSupport.makeHourlyPayload(
            hour: RefreshPolicyTestSupport.makeHourKey(for: clock.now()),
            clients: ["claude", "codex"]
        )
        let decoded = try JSONDecoder().decode(HourlyJSON.self, from: payload)
        let sharedEntry = try XCTUnwrap(decoded.entries.first)
        store.currentHourByClient = ["claude": sharedEntry, "codex": sharedEntry]

        store.performPopoverRefreshIfAllowed(.show)
        delegate.popoverWillShow(Notification(name: NSPopover.willShowNotification))
        store.isPopoverOpen = false
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))

        XCTAssertEqual(clock.graphCallCount(), 0)
        XCTAssertEqual(clock.quotaCallCount(), 0)
        XCTAssertEqual(clock.hourlyCallCount(), 0)
        XCTAssertEqual(clock.installedScans(), 0)
        XCTAssertNil(store.refreshTimer)

        store.refresh(force: true)
        waitUntil {
            clock.graphCallCount() == 1 && clock.quotaCallCount() == 1 && clock.hourlyCallCount() == 1
                && clock.installedScans() > 0 && !store.loading && !store.isQuotaRefreshing && !store.hourlyInflight
        }
        XCTAssertNil(store.refreshTimer)
    }

    @MainActor
    func testForcedRefreshResetsActiveRefreshTimer() throws {
        let clock = RefreshPolicyMockClock(Date(timeIntervalSince1970: 1_760_000_000))
        let store = try makeTestStore(clock: clock)
        store.setRefreshInterval(.oneMinute)

        let originalTimer = try XCTUnwrap(store.refreshTimer)
        let originalFireDate = originalTimer.fireDate
        XCTAssertTrue(originalTimer.isValid)

        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        store.refresh(force: true)

        XCTAssertFalse(originalTimer.isValid)
        let replacementTimer = try XCTUnwrap(store.refreshTimer)
        XCTAssertTrue(replacementTimer !== originalTimer)
        XCTAssertTrue(replacementTimer.isValid)
        XCTAssertGreaterThanOrEqual(replacementTimer.fireDate, originalFireDate)

        waitUntil { !store.loading && !store.isQuotaRefreshing && !store.hourlyInflight }
    }

    @MainActor
    func testIsQuotaRefreshingTracksInflightQuotaFetchAndStaleTitleAdvances() throws {
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let clock = RefreshPolicyMockClock(baseDate)
        let quotaStarted = DispatchSemaphore(value: 0)
        let allowQuotaFinish = DispatchSemaphore(value: 0)

        let store = try makeTestStore(clock: clock) { argv, current in
            if argv.contains("usage") {
                quotaStarted.signal()
                _ = allowQuotaFinish.wait(timeout: .now() + 5)
                return Data("[]".utf8)
            }
            if argv.contains("graph") {
                return Data(#"{"summary":{"totalTokens":0},"contributions":[]}"#.utf8)
            }
            return RefreshPolicyTestSupport.makeHourlyPayload(
                hour: RefreshPolicyTestSupport.makeHourKey(for: current),
                clients: ["claude"]
            )
        }

        XCTAssertFalse(store.isQuotaRefreshing)
        store.refresh(force: true)
        XCTAssertEqual(quotaStarted.wait(timeout: .now() + 2), .success)
        XCTAssertTrue(store.isQuotaRefreshing)

        allowQuotaFinish.signal()
        waitUntil { !store.isQuotaRefreshing && !store.loading && !store.hourlyInflight }
        XCTAssertFalse(store.isQuotaRefreshing)

        let oneMinTitle = DashboardView.quotaStaleTitle(
            lastSuccessfulQuotaFetch: baseDate,
            now: baseDate.addingTimeInterval(65),
            chinese: false
        )
        let fiveMinTitle = DashboardView.quotaStaleTitle(
            lastSuccessfulQuotaFetch: baseDate,
            now: baseDate.addingTimeInterval(305),
            chinese: false
        )
        XCTAssertNotEqual(oneMinTitle, fiveMinTitle)
        XCTAssertTrue(oneMinTitle.contains("1m"))
        XCTAssertTrue(fiveMinTitle.contains("5m"))
        XCTAssertEqual(L("Refreshing…", chinese: false), "Refreshing…")
        XCTAssertEqual(L("Refreshing…", chinese: true), "正在刷新…")
    }
}
