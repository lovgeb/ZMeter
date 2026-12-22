import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
@testable import ZMeterShared

final class WidgetManualRefreshThrottlingTests: XCTestCase {
    private final class LockedInt: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int

        init(_ value: Int) {
            self.value = value
        }

        func get() -> Int {
            lock.withLock { value }
        }

        func set(_ newValue: Int) {
            lock.withLock { value = newValue }
        }
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterWidgetManualRefreshTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 2.0, condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
    }

    private func makeIsolatedDefaults(prefix: String) throws -> UserDefaults {
        let suiteName = "\(prefix).\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        return defaults
    }

    private func makeMockService(
        now: Date,
        defaults: UserDefaults,
        quotaRemainingPercent: @escaping @Sendable () -> Int
    ) -> TokscaleService {
        TokscaleService(
            userDefaults: defaults,
            now: { now },
            tokscaleCandidatePaths: ["/mock/tokscale"],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/mock/tokscale" },
            commandRunner: { argv, _, _, _ in
                if argv.contains("graph") {
                    return Data(#"{"summary":{"totalTokens":0},"contributions":[]}"#.utf8)
                }
                if argv.contains("usage") {
                    let remaining = quotaRemainingPercent()
                    let payload = """
                    [{"provider":"Z.ai","plan":"GLM","metrics":[{"label":"5h","remaining_percent":\(remaining)}]}]
                    """
                    return Data(payload.utf8)
                }
                return Data()
            }
        )
    }

    @MainActor
    private func makeStore(
        dir: URL,
        baseDate: Date,
        snapshotStore: WidgetSnapshotStore,
        reloader: DebouncedWidgetReloader,
        currentRemaining: LockedInt
    ) throws -> Store {
        let serviceDefaults = try makeIsolatedDefaults(prefix: "ZMeterTests.WidgetReloadThrottle")
        let storeDefaults = try makeIsolatedDefaults(prefix: "ZMeterTests.ManualRefreshDefaults")
        let service = makeMockService(now: baseDate, defaults: serviceDefaults) {
            currentRemaining.get()
        }
        return Store(
            service: service,
            defaults: storeDefaults,
            now: { baseDate },
            snapshotCache: SnapshotCache(
                cacheURL: dir.appending(component: "snapshot.json", directoryHint: .notDirectory)
            ),
            snapshotBuilder: { baseJSON, _, _, _, _ in
                SnapshotBuilder.build(
                    from: baseJSON,
                    autoclaw: nil,
                    deveco: nil,
                    t3: nil,
                    antigravity: nil
                )
            },
            widgetSnapshotStore: snapshotStore,
            widgetReloader: reloader
        )
    }

    @MainActor
    func testManualForcedRefreshBypassesRoutineWidgetReloadThrottle() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
        let snapshotStore = WidgetSnapshotStore(fileURL: fileURL)
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        var reloadCount = 0
        let reloader = DebouncedWidgetReloader(
            debounceInterval: 0,
            minimumReloadInterval: 900,
            now: { baseDate },
            reloadHandler: { reloadCount += 1 }
        )
        defer { reloader.cancel() }

        let currentRemaining = LockedInt(80)
        let store = try makeStore(
            dir: dir,
            baseDate: baseDate,
            snapshotStore: snapshotStore,
            reloader: reloader,
            currentRemaining: currentRemaining
        )

        store.refresh()
        waitUntil {
            !store.loading
                && store.snapshot != nil
                && store.quotas.first?.sessionRemainingPercent == 80.0
                && snapshotStore.load()?.tokenTotals != nil
                && snapshotStore.load()?.statusBarQuotaMode.displayedQuotas.first?.sessionRemainingPercent == 80.0
                && reloadCount == 1
        }
        snapshotStore.waitForPendingWrites()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(reloadCount, 1)

        currentRemaining.set(65)
        store.refresh(force: true)
        waitUntil {
            !store.loading
                && reloadCount == 2
                && snapshotStore.load()?.statusBarQuotaMode.displayedQuotas.first?.sessionRemainingPercent == 65.0
        }
        snapshotStore.waitForPendingWrites()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertEqual(reloadCount, 2)
        XCTAssertEqual(
            snapshotStore.load()?.statusBarQuotaMode.displayedQuotas.first?.sessionRemainingPercent,
            65.0
        )
    }
}
