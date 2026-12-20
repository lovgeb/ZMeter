import Foundation
import XCTest
@testable import ZMeter
import ZMeterCore
@testable import ZMeterShared

final class WidgetPersistenceThrottlingTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterWidgetThrottleTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeSampleSnapshot(now: Date) -> WidgetSnapshot {
        let sessionReset = now.addingTimeInterval(7200)
        let weeklyReset = now.addingTimeInterval(259_200)
        let quota = ProviderQuota(
            provider: "Z.ai",
            canonicalKey: "z.ai",
            plan: "GLM Coding Plan",
            sessionRemainingPercent: 76.5,
            sessionResetsAt: sessionReset,
            sessionWindowDuration: QuotaWindowDuration.session,
            weeklyRemainingPercent: 54.0,
            weeklyResetsAt: weeklyReset,
            weeklyWindowDuration: QuotaWindowDuration.weekly,
            metrics: []
        )
        let settings = QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .progressiveRainbow,
            providerStyles: ["z.ai": .bars],
            statusBarProviderKeys: ["z.ai", "google-one"],
            todayCardProviderKeys: ["copilot"],
            hasCustomized: true
        )
        return WidgetSnapshot(
            generatedAt: now,
            tokenTotals: WidgetTokenTotals(todayTokens: 42_800_000, weekTokens: 312_400_000),
            quotas: [quota],
            displaySettings: settings,
            isQuotaStale: false,
            lastSuccessfulQuotaFetch: now
        )
    }

    func testRenderFingerprintIgnoresTimestampsAndNonWidgetSettings() {
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let base = makeSampleSnapshot(now: baseDate)
        let nonWidgetSettings = QuotaDisplaySettings(
            statusBarStyle: base.displaySettings.statusBarStyle,
            ringStyle: base.displaySettings.ringStyle,
            readoutMode: .percent,
            quotaOrientation: .used,
            providerStyles: base.displaySettings.providerStyles,
            statusBarProviderKeys: base.displaySettings.statusBarProviderKeys,
            todayCardProviderKeys: ["anthropic"],
            hasCustomized: base.displaySettings.hasCustomized,
            alertsEnabled: true,
            lowThresholdPercent: 10,
            notifyOnReset: false,
            refreshInterval: .thirtyMinutes
        )
        let sameVisible = WidgetSnapshot(
            generatedAt: baseDate.addingTimeInterval(300),
            tokenTotals: base.tokenTotals,
            quotas: base.quotas,
            displaySettings: nonWidgetSettings,
            isQuotaStale: base.isQuotaStale,
            lastSuccessfulQuotaFetch: baseDate.addingTimeInterval(120)
        )
        XCTAssertEqual(base.renderFingerprint, sameVisible.renderFingerprint)
    }

    func testRenderFingerprintChangesOnVisibleWidgetFieldMutations() {
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let base = makeSampleSnapshot(now: baseDate)

        let staleVariant = WidgetSnapshot(
            generatedAt: baseDate,
            tokenTotals: base.tokenTotals,
            quotas: base.quotas,
            displaySettings: base.displaySettings,
            isQuotaStale: true
        )
        XCTAssertNotEqual(base.renderFingerprint, staleVariant.renderFingerprint)

        let tokenVariant = WidgetSnapshot(
            generatedAt: baseDate,
            tokenTotals: WidgetTokenTotals(todayTokens: 99_000_000, weekTokens: 312_400_000),
            quotas: base.quotas,
            displaySettings: base.displaySettings,
            isQuotaStale: base.isQuotaStale
        )
        XCTAssertNotEqual(base.renderFingerprint, tokenVariant.renderFingerprint)

        let styleSettings = QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .monochrome,
            providerStyles: ["z.ai": .monochromeRings],
            statusBarProviderKeys: base.displaySettings.statusBarProviderKeys,
            hasCustomized: true
        )
        let styleVariant = WidgetSnapshot(
            generatedAt: baseDate,
            tokenTotals: base.tokenTotals,
            quotas: base.quotas,
            displaySettings: styleSettings,
            isQuotaStale: base.isQuotaStale
        )
        XCTAssertNotEqual(base.renderFingerprint, styleVariant.renderFingerprint)
    }

    func testWidgetSnapshotStoreCachesAppGroupContainerURL() throws {
        let dir = try makeTempDir()
        let lock = NSLock()
        var lookupCount = 0
        let store = WidgetSnapshotStore(
            appGroupIdentifier: "group.com.zmeter.test.cache",
            containerURLProvider: { _ in
                lock.lock()
                lookupCount += 1
                lock.unlock()
                return dir
            }
        )

        let firstURL = try XCTUnwrap(store.snapshotFileURL)
        let secondURL = try XCTUnwrap(store.snapshotFileURL)
        XCTAssertEqual(firstURL, secondURL)

        let sample = makeSampleSnapshot(now: Date(timeIntervalSince1970: 1_760_000_000))
        XCTAssertTrue(store.save(sample))
        XCTAssertTrue(store.save(sample))
        XCTAssertEqual(lookupCount, 1)

        var unavailableLookups = 0
        let unavailableStore = WidgetSnapshotStore(
            appGroupIdentifier: "group.com.zmeter.test.unavailable",
            containerURLProvider: { _ in
                lock.lock()
                unavailableLookups += 1
                lock.unlock()
                return nil
            }
        )
        XCTAssertNil(unavailableStore.snapshotFileURL)
        XCTAssertFalse(unavailableStore.save(sample))
        XCTAssertFalse(unavailableStore.save(sample))
        XCTAssertEqual(unavailableLookups, 1)
    }

    func testWidgetSnapshotStoreSaveAsyncOffloadsToBackgroundAndCoalescesBurst() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
        let store = WidgetSnapshotStore(fileURL: fileURL)

        let gate = DispatchSemaphore(value: 0)
        store.writeQueue.async {
            gate.wait()
        }

        let totalEnqueued = 5
        let allCompleted = expectation(description: "All coalesced saveAsync completions invoked")
        allCompleted.expectedFulfillmentCount = totalEnqueued
        let resultLock = NSLock()
        var ranOffMainThread: [Bool] = []
        var savedFlags: [Bool] = []

        var snapshots: [WidgetSnapshot] = []
        for idx in 1 ... totalEnqueued {
            let snap = WidgetSnapshot(
                generatedAt: Date(timeIntervalSince1970: 1_760_000_000 + Double(idx)),
                tokenTotals: WidgetTokenTotals(todayTokens: idx * 1000, weekTokens: idx * 5000),
                quotas: [],
                displaySettings: .default
            )
            snapshots.append(snap)
            store.saveAsync(snap) { saved in
                resultLock.lock()
                ranOffMainThread.append(!Thread.isMainThread)
                savedFlags.append(saved)
                resultLock.unlock()
                allCompleted.fulfill()
            }
        }

        XCTAssertEqual(store.writeAttemptCount, 0)
        gate.signal()

        wait(for: [allCompleted], timeout: 2.0)
        XCTAssertEqual(ranOffMainThread, Array(repeating: true, count: totalEnqueued))
        XCTAssertEqual(savedFlags, Array(repeating: true, count: totalEnqueued))
        XCTAssertEqual(store.writeAttemptCount, 1)
        XCTAssertEqual(store.load(), snapshots.last)
    }
}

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

        if store.quotaSettings.statusBarStyle != .rings {
            store.setStatusBarStyle(.rings)
        } else {
            store.flushUpdates()
        }
        waitUntil { reloadCount == 1 }
        XCTAssertEqual(reloadCount, 1)

        let nextRingStyle: StatusBarRingStyle = store.quotaSettings.ringStyle == .rainbowSegments
            ? .monochrome
            : .rainbowSegments
        store.setStatusBarRingStyle(nextRingStyle)
        waitUntil { reloadCount == 2 }
        XCTAssertEqual(snapshotStore.load()?.displaySettings.ringStyle, nextRingStyle)
        XCTAssertEqual(reloadCount, 2)

        store.setStatusBarStyle(.bars)
        waitUntil { reloadCount == 3 }
        XCTAssertEqual(snapshotStore.load()?.displaySettings.statusBarStyle, .bars)
        XCTAssertEqual(reloadCount, 3)
    }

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
        let coalescedReload = expectation(description: "Coalesced throttled reload fires once")
        var timedReloadCount = 0
        let timedReloader = DebouncedWidgetReloader(
            debounceInterval: 0.01,
            minimumReloadInterval: 0.12
        ) {
            timedReloadCount += 1
            if timedReloadCount == 2 {
                coalescedReload.fulfill()
            }
        }
        defer { timedReloader.cancel() }

        timedReloader.scheduleReload()
        waitUntil { timedReloadCount == 1 }
        XCTAssertEqual(timedReloadCount, 1)

        timedReloader.scheduleReload()
        timedReloader.scheduleReload()
        timedReloader.scheduleReload()
        wait(for: [coalescedReload], timeout: 1.0)
        XCTAssertEqual(timedReloadCount, 2)
    }
}
