import AppKit
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
import ZMeterShared

final class DeepLinkThrottleTests: XCTestCase {
    private final class MockClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current: Date
        private var recordedArgvs: [[String]] = []

        init(_ initial: Date) {
            current = initial
        }

        func now() -> Date {
            lock.withLock { current }
        }

        func advance(by interval: TimeInterval) {
            lock.withLock {
                current = current.addingTimeInterval(interval)
            }
        }

        func record(_ argv: [String]) {
            lock.withLock {
                recordedArgvs.append(argv)
            }
        }

        func graphCallCount() -> Int {
            lock.withLock {
                recordedArgvs.filter { $0.contains("graph") }.count
            }
        }

        func quotaCallCount() -> Int {
            lock.withLock {
                recordedArgvs.filter { $0.contains("usage") }.count
            }
        }
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterDeepLinkTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeMockService(clock: MockClock, defaults: UserDefaults) -> TokscaleService {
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
                if argv.contains("graph") {
                    return Data(#"{"summary":{"totalTokens":0},"contributions":[]}"#.utf8)
                }
                if argv.contains("usage") {
                    return Data("[]".utf8)
                }
                return Data()
            }
        )
    }

    @MainActor
    private func makeTestDelegate(
        clock: MockClock,
        activateApp: (@MainActor () -> Void)? = nil
    ) throws -> AppDelegate {
        let dir = try makeTempDir()
        let suiteName = "ZMeterTests.DeepLinkThrottle.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        let service = makeMockService(clock: clock, defaults: defaults)
        let snapshotCache = SnapshotCache(
            cacheURL: dir.appending(component: "snapshot.json", directoryHint: .notDirectory)
        )
        let widgetSnapshotStore = WidgetSnapshotStore(
            fileURL: dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
        )
        let widgetReloader = DebouncedWidgetReloader(debounceInterval: 0) {}
        let store = Store(
            service: service,
            defaults: defaults,
            now: { clock.now() },
            snapshotCache: snapshotCache,
            widgetSnapshotStore: widgetSnapshotStore,
            widgetReloader: widgetReloader
        )
        return AppDelegate(
            store: store,
            now: { clock.now() },
            activateApp: activateApp
        )
    }

    @MainActor
    private func waitUntil(
        timeout: TimeInterval = 2.0,
        condition: () -> Bool
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
    }

    @MainActor
    func testRefreshDeepLinkEnforcesCooldownAndQuotaThrottle() throws {
        let clock = MockClock(Date(timeIntervalSince1970: 1_760_000_000))
        let delegate = try makeTestDelegate(clock: clock, activateApp: {})
        let refreshURL = try XCTUnwrap(URL(string: "zmeter://refresh"))
        let reloadURL = try XCTUnwrap(URL(string: "zmeter://reload"))

        // First deep link triggers both graph and quota refresh.
        XCTAssertTrue(delegate.handleDeepLink(refreshURL))
        waitUntil {
            clock.graphCallCount() == 1
                && clock.quotaCallCount() == 1
                && delegate.store.lastRefresh == clock.now()
        }
        XCTAssertEqual(clock.graphCallCount(), 1)
        XCTAssertEqual(clock.quotaCallCount(), 1)

        // Second deep link within the 15-second cooldown is throttled.
        clock.advance(by: 5)
        XCTAssertTrue(delegate.handleDeepLink(refreshURL))
        XCTAssertTrue(delegate.handleDeepLink(reloadURL))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(clock.graphCallCount(), 1)
        XCTAssertEqual(clock.quotaCallCount(), 1)

        // After the 15-second cooldown (but before the 60-second quota cooldown),
        // graph refreshes while quota remains throttled.
        clock.advance(by: 11)
        XCTAssertTrue(delegate.handleDeepLink(refreshURL))
        waitUntil {
            clock.graphCallCount() == 2 && delegate.store.lastRefresh == clock.now()
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(clock.graphCallCount(), 2)
        XCTAssertEqual(clock.quotaCallCount(), 1)

        // After the 60-second quota cooldown, both graph and quota refresh.
        clock.advance(by: 45)
        XCTAssertTrue(delegate.handleDeepLink(refreshURL))
        waitUntil {
            clock.graphCallCount() == 3
                && clock.quotaCallCount() == 2
                && delegate.store.lastRefresh == clock.now()
        }
        XCTAssertEqual(clock.graphCallCount(), 3)
        XCTAssertEqual(clock.quotaCallCount(), 2)
    }

    @MainActor
    func testForcedManualRefreshBypassesDeepLinkCooldown() throws {
        let clock = MockClock(Date(timeIntervalSince1970: 1_760_000_000))
        let delegate = try makeTestDelegate(clock: clock, activateApp: {})
        let refreshURL = try XCTUnwrap(URL(string: "zmeter://refresh"))

        XCTAssertTrue(delegate.handleDeepLink(refreshURL))
        waitUntil {
            clock.graphCallCount() == 1
                && clock.quotaCallCount() == 1
                && delegate.store.lastRefresh == clock.now()
        }

        // Explicit forced refresh (e.g. menu bar "Refresh Now") still forces both.
        clock.advance(by: 2)
        delegate.store.refresh(force: true)
        waitUntil {
            clock.graphCallCount() == 2
                && clock.quotaCallCount() == 2
                && delegate.store.lastRefresh == clock.now()
        }
        XCTAssertEqual(clock.graphCallCount(), 2)
        XCTAssertEqual(clock.quotaCallCount(), 2)
    }

    @MainActor
    func testSilentRefreshDeepLinkRunsQuietlyWithoutActivatingOrOpeningPopover() throws {
        _ = NSApplication.shared
        let clock = MockClock(Date(timeIntervalSince1970: 1_760_000_000))
        var activationCount = 0
        let delegate = try makeTestDelegate(clock: clock) {
            activationCount += 1
        }
        delegate.setupStatusItem()
        delegate.setupPopover()
        delegate.popover.animates = false
        delegate.popover.behavior = .applicationDefined
        defer {
            delegate.popover.performClose(nil)
            if let item = delegate.statusItem {
                NSStatusBar.system.removeStatusItem(item)
                delegate.statusItem = nil
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }

        let silentURL = try XCTUnwrap(URL(string: "zmeter://refresh?silent=1"))
        let backgroundURL = try XCTUnwrap(URL(string: "zmeter://refresh?background=true"))
        let invalidURL = try XCTUnwrap(URL(string: "zmeter://unknown"))

        XCTAssertFalse(delegate.handleDeepLink(invalidURL))
        XCTAssertEqual(activationCount, 0)
        XCTAssertFalse(delegate.popover.isShown)

        XCTAssertTrue(delegate.handleDeepLink(silentURL))
        waitUntil {
            clock.graphCallCount() == 1
                && clock.quotaCallCount() == 1
                && delegate.store.lastRefresh == clock.now()
        }
        XCTAssertEqual(activationCount, 0)
        XCTAssertFalse(delegate.popover.isShown)

        // Throttled silent refresh within cooldown stays quiet and does not trigger duplicate fetch.
        clock.advance(by: 3)
        XCTAssertTrue(delegate.handleDeepLink(backgroundURL))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(clock.graphCallCount(), 1)
        XCTAssertEqual(activationCount, 0)
        XCTAssertFalse(delegate.popover.isShown)
    }

    @MainActor
    func testThrottledInteractiveRefreshActivatesAppAndShowsPopoverWithoutDuplicateFetch() throws {
        _ = NSApplication.shared
        let clock = MockClock(Date(timeIntervalSince1970: 1_760_000_000))
        var activationCount = 0
        let delegate = try makeTestDelegate(clock: clock) {
            activationCount += 1
        }
        delegate.setupStatusItem()
        delegate.setupPopover()
        delegate.popover.animates = false
        delegate.popover.behavior = .applicationDefined
        defer {
            delegate.popover.performClose(nil)
            if let item = delegate.statusItem {
                NSStatusBar.system.removeStatusItem(item)
                delegate.statusItem = nil
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }

        let refreshURL = try XCTUnwrap(URL(string: "zmeter://refresh?silent=0"))

        // Initial interactive refresh fetches data, activates app, and opens popover.
        XCTAssertTrue(delegate.handleDeepLink(refreshURL))
        waitUntil {
            clock.graphCallCount() == 1
                && clock.quotaCallCount() == 1
                && delegate.store.lastRefresh == clock.now()
        }
        XCTAssertEqual(activationCount, 1)
        XCTAssertTrue(delegate.popover.isShown)

        // Close popover and trigger interactive refresh within 15s cooldown.
        delegate.popover.performClose(nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertFalse(delegate.popover.isShown)

        clock.advance(by: 5)
        XCTAssertTrue(delegate.handleDeepLink(refreshURL))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(clock.graphCallCount(), 1)
        XCTAssertEqual(clock.quotaCallCount(), 1)
        XCTAssertEqual(activationCount, 2)
        XCTAssertTrue(delegate.popover.isShown)
    }
}

@MainActor
extension DeepLinkThrottleTests {
    func testWidgetRefreshSignalEnforcesSharedCooldownAndQuotaThrottle() throws {
        let clock = MockClock(Date(timeIntervalSince1970: 1_760_000_000))
        let delegate = try makeTestDelegate(clock: clock, activateApp: {})
        let refreshURL = try XCTUnwrap(URL(string: "zmeter://refresh"))

        // First Darwin signal triggers graph + quota refresh.
        delegate.handleWidgetRefreshSignal()
        waitUntil {
            clock.graphCallCount() == 1
                && clock.quotaCallCount() == 1
                && delegate.store.lastRefresh == clock.now()
        }
        XCTAssertEqual(clock.graphCallCount(), 1)
        XCTAssertEqual(clock.quotaCallCount(), 1)

        // Repeated Darwin signals or deep-link refreshes within 15s are throttled.
        clock.advance(by: 5)
        delegate.handleWidgetRefreshSignal()
        XCTAssertTrue(delegate.handleDeepLink(refreshURL))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(clock.graphCallCount(), 1)
        XCTAssertEqual(clock.quotaCallCount(), 1)

        // After 15s (before 60s quota cooldown), graph refreshes while quota stays throttled.
        clock.advance(by: 11)
        delegate.handleWidgetRefreshSignal()
        waitUntil {
            clock.graphCallCount() == 2 && delegate.store.lastRefresh == clock.now()
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(clock.graphCallCount(), 2)
        XCTAssertEqual(clock.quotaCallCount(), 1)

        // After 60s quota cooldown, both graph and quota refresh.
        clock.advance(by: 45)
        delegate.handleWidgetRefreshSignal()
        waitUntil {
            clock.graphCallCount() == 3
                && clock.quotaCallCount() == 2
                && delegate.store.lastRefresh == clock.now()
        }
        XCTAssertEqual(clock.graphCallCount(), 3)
        XCTAssertEqual(clock.quotaCallCount(), 2)
    }
}
