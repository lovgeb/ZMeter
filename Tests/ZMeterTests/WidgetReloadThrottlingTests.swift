import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
@testable import ZMeterShared

final class WidgetReloadThrottlingTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterWidgetReloaderTests-\(UUID().uuidString)", directoryHint: .isDirectory)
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

    @MainActor
    func testStoreFlushUpdatesWithoutVisibleChangeTriggersZeroWritesAndZeroReloads() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
        let snapshotStore = WidgetSnapshotStore(fileURL: fileURL)
        var reloadCount = 0
        let reloader = DebouncedWidgetReloader(debounceInterval: 0, minimumReloadInterval: 0) {
            reloadCount += 1
        }
        let store = Store(widgetSnapshotStore: snapshotStore, widgetReloader: reloader)

        store.flushUpdates()
        waitUntil { reloadCount == 1 }
        snapshotStore.waitForPendingWrites()
        XCTAssertEqual(snapshotStore.writeAttemptCount, 1)

        try FileManager.default.removeItem(at: fileURL)

        store.liveAgents = [
            LiveAgent(
                id: "claude",
                hour: LiveAgent.HourStat(tokens: 1200, messages: 3),
                lastActivity: Date(timeIntervalSince1970: 1_760_000_100),
                today: Bucket(),
                models: ["claude-sonnet-4"]
            )
        ]
        store.installedAgentInventory = InstalledAgentInventory(
            installedKnownIDs: ["claude"],
            checkedDynamicIDs: [:],
            installedAppNames: [],
            applicationsDirectoryMtimes: [:],
            scannedAt: Date(timeIntervalSince1970: 1_760_000_100)
        )
        store.flushUpdates()
        store.flushUpdates()
        snapshotStore.waitForPendingWrites()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

        XCTAssertEqual(snapshotStore.writeAttemptCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)))
        XCTAssertEqual(reloadCount, 1)
    }

    @MainActor
    func testNonWidgetSettingsEditsTriggerZeroWidgetWritesAndZeroReloads() throws {
        let originalSettings = QuotaDisplayPersistence.load()
        addTeardownBlock {
            QuotaDisplayPersistence.save(originalSettings)
        }

        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
        let snapshotStore = WidgetSnapshotStore(fileURL: fileURL)
        var reloadCount = 0
        let reloader = DebouncedWidgetReloader(debounceInterval: 0, minimumReloadInterval: 0) {
            reloadCount += 1
        }
        let store = Store(widgetSnapshotStore: snapshotStore, widgetReloader: reloader)

        let nextReadout: StatusBarReadoutMode = store.quotaSettings.readoutMode == .tokens ? .percent : .tokens
        store.setStatusBarReadoutMode(nextReadout)
        store.toggleTodayCardProvider("copilot")
        store.setQuotaAlertsEnabled(!store.quotaSettings.alertsEnabled)
        let nextThreshold = store.quotaSettings.lowThresholdPercent == 15 ? 25 : 15
        store.setQuotaAlertThreshold(nextThreshold)
        store.setQuotaAlertNotifyOnReset(!store.quotaSettings.notifyOnReset)
        let nextRefresh: RefreshInterval = store.quotaSettings.refreshInterval == .auto ? .fiveMinutes : .auto
        store.setRefreshInterval(nextRefresh)

        snapshotStore.waitForPendingWrites()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

        XCTAssertEqual(snapshotStore.writeAttemptCount, 0)
        XCTAssertNil(snapshotStore.load())
        XCTAssertEqual(reloadCount, 0)
    }

    @MainActor
    func testWidgetDisplaySettingsEditsPersistAsyncAndBypassRoutineThrottle() throws {
        let originalSettings = QuotaDisplayPersistence.load()
        addTeardownBlock {
            QuotaDisplayPersistence.save(originalSettings)
        }

        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
        let snapshotStore = WidgetSnapshotStore(fileURL: fileURL)
        var reloadCount = 0
        let reloader = DebouncedWidgetReloader(debounceInterval: 0, minimumReloadInterval: 900) {
            reloadCount += 1
        }
        let store = Store(widgetSnapshotStore: snapshotStore, widgetReloader: reloader)

        store.flushUpdates()
        waitUntil { reloadCount == 1 }
        XCTAssertEqual(reloadCount, 1)

        let firstStyle: StatusBarProviderStyle = store.quotaSettings.providerStyles["codex"] == .monochromeBars
            ? .bars
            : .monochromeBars
        store.setStatusBarProviderStyle(firstStyle, forProvider: "codex")
        waitUntil { reloadCount == 2 }
        XCTAssertEqual(snapshotStore.load()?.displaySettings.providerStyles["codex"], firstStyle)
        XCTAssertEqual(reloadCount, 2)

        let secondStyle: StatusBarProviderStyle = firstStyle == .monochromeBars ? .bars : .monochromeBars
        store.setStatusBarProviderStyle(secondStyle, forProvider: "codex")
        waitUntil { reloadCount == 3 }
        XCTAssertEqual(snapshotStore.load()?.displaySettings.providerStyles["codex"], secondStyle)
        XCTAssertEqual(reloadCount, 3)

        if store.quotaSettings.hiddenProviderKeys.contains("codex") {
            store.unhideQuotaProvider("codex")
            waitUntil { reloadCount == 4 }
            XCTAssertEqual(snapshotStore.load()?.displaySettings.hiddenProviderKeys.contains("codex"), false)
            XCTAssertEqual(reloadCount, 4)
        } else {
            store.hideQuotaProvider("codex")
            waitUntil { reloadCount == 4 }
            XCTAssertEqual(snapshotStore.load()?.displaySettings.hiddenProviderKeys.contains("codex"), true)
            XCTAssertEqual(reloadCount, 4)
        }
    }

    @MainActor
    func testCoalescedImmediateAndRoutineSyncDoesNotScheduleRedundantDelayedReload() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
        let snapshotStore = WidgetSnapshotStore(fileURL: fileURL)
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        var reloadCount = 0
        let reloader = DebouncedWidgetReloader(
            debounceInterval: 0,
            minimumReloadInterval: 0.1,
            now: { baseDate },
            reloadHandler: { reloadCount += 1 }
        )
        defer { reloader.cancel() }

        let store = Store(widgetSnapshotStore: snapshotStore, widgetReloader: reloader)

        let gate = DispatchSemaphore(value: 0)
        snapshotStore.writeQueue.async {
            gate.wait()
        }

        store.syncWidgetSnapshot(now: baseDate, immediateReload: true)
        store.quotas = [
            ProviderQuota(
                provider: "Z.ai",
                canonicalKey: "z.ai",
                plan: "GLM Coding Plan",
                sessionRemainingPercent: 72.0,
                sessionResetsAt: baseDate.addingTimeInterval(3600),
                sessionWindowDuration: QuotaWindowDuration.session,
                weeklyRemainingPercent: 50.0,
                weeklyResetsAt: baseDate.addingTimeInterval(86400),
                weeklyWindowDuration: QuotaWindowDuration.weekly,
                metrics: []
            )
        ]
        store.syncWidgetSnapshot(now: baseDate.addingTimeInterval(5), immediateReload: false)

        gate.signal()
        snapshotStore.waitForPendingWrites()
        waitUntil { reloadCount == 1 }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))

        XCTAssertEqual(snapshotStore.writeAttemptCount, 1)
        XCTAssertEqual(reloadCount, 1)
    }
}

final class DebouncedWidgetReloaderTests: XCTestCase {
    @MainActor
    func testDebouncedWidgetReloaderThrottlesRoutineUpdatesAndAllowsPriorityBypass() {
        var currentTime = Date(timeIntervalSince1970: 1_760_000_000)
        var reloadCount = 0
        let reloader = DebouncedWidgetReloader(
            debounceInterval: 0,
            minimumReloadInterval: 60,
            now: { currentTime },
            reloadHandler: { reloadCount += 1 }
        )
        defer { reloader.cancel() }

        reloader.scheduleReload()
        XCTAssertEqual(reloadCount, 1)

        currentTime = currentTime.addingTimeInterval(10)
        reloader.scheduleReload()
        reloader.scheduleReload()
        XCTAssertEqual(reloadCount, 1)

        currentTime = currentTime.addingTimeInterval(5)
        reloader.scheduleReload(immediate: true)
        XCTAssertEqual(reloadCount, 2)

        currentTime = currentTime.addingTimeInterval(10)
        reloader.scheduleReload()
        XCTAssertEqual(reloadCount, 2)

        currentTime = currentTime.addingTimeInterval(60)
        reloader.scheduleReload()
        XCTAssertEqual(reloadCount, 3)
    }

    @MainActor
    func testDebouncedWidgetReloaderCoalescesBurstToEndOfThrottleWindow() {
        let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)
        let coalescedReload = expectation(description: "Coalesced throttled reload fires once")
        var timedReloadCount = 0
        let timedReloader = DebouncedWidgetReloader(
            debounceInterval: 0,
            minimumReloadInterval: 0.15,
            now: { fixedNow },
            reloadHandler: {
                timedReloadCount += 1
                if timedReloadCount == 2 {
                    coalescedReload.fulfill()
                }
            }
        )
        defer { timedReloader.cancel() }

        timedReloader.scheduleReload()
        XCTAssertEqual(timedReloadCount, 1)

        timedReloader.scheduleReload()
        timedReloader.scheduleReload()
        timedReloader.scheduleReload()
        wait(for: [coalescedReload], timeout: 2.0)
        XCTAssertEqual(timedReloadCount, 2)
    }
}
