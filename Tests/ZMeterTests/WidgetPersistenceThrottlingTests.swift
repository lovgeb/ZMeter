import Foundation
import XCTest
@testable import ZMeter
import ZMeterCore
@testable import ZMeterShared

final class WidgetPersistenceThrottlingTests: XCTestCase {
    private final class LockedBox<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value

        init(_ value: Value) {
            self.value = value
        }

        func withValue<Result>(_ body: (inout Value) -> Result) -> Result {
            lock.withLock { body(&value) }
        }
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterWidgetThrottleTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeQuota(
        key: String,
        sessionRemaining: Double,
        now: Date
    ) -> ProviderQuota {
        ProviderQuota(
            provider: key,
            canonicalKey: key,
            plan: "Pro",
            sessionRemainingPercent: sessionRemaining,
            sessionResetsAt: now.addingTimeInterval(3600),
            sessionWindowDuration: QuotaWindowDuration.session,
            weeklyRemainingPercent: 50.0,
            weeklyResetsAt: now.addingTimeInterval(86400),
            weeklyWindowDuration: QuotaWindowDuration.weekly,
            metrics: []
        )
    }

    private func makeSampleSnapshot(now: Date) -> WidgetSnapshot {
        let quota = makeQuota(key: "z.ai", sessionRemaining: 76.5, now: now)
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
            quotaOrientation: base.displaySettings.quotaOrientation,
            providerStyles: base.displaySettings.providerStyles,
            statusBarProviderKeys: base.displaySettings.statusBarProviderKeys,
            todayCardProviderKeys: ["anthropic"],
            hasCustomized: base.displaySettings.hasCustomized,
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

        // Orientation IS rendered by widgets after #113, so changing it must invalidate the fingerprint.
        let usedSettings = QuotaDisplaySettings(
            statusBarStyle: base.displaySettings.statusBarStyle,
            ringStyle: base.displaySettings.ringStyle,
            readoutMode: base.displaySettings.readoutMode,
            quotaOrientation: .used,
            providerStyles: base.displaySettings.providerStyles,
            statusBarProviderKeys: base.displaySettings.statusBarProviderKeys,
            todayCardProviderKeys: base.displaySettings.todayCardProviderKeys,
            hasCustomized: base.displaySettings.hasCustomized,
            refreshInterval: base.displaySettings.refreshInterval
        )
        let orientationVariant = WidgetSnapshot(
            generatedAt: baseDate,
            tokenTotals: base.tokenTotals,
            quotas: base.quotas,
            displaySettings: usedSettings,
            isQuotaStale: base.isQuotaStale,
            lastSuccessfulQuotaFetch: base.lastSuccessfulQuotaFetch
        )
        XCTAssertNotEqual(base.renderFingerprint, orientationVariant.renderFingerprint)

        // Reset time display style IS rendered by widgets, so changing it must invalidate the fingerprint.
        var clockSettings = base.displaySettings
        clockSettings.setResetTimeDisplayStyle(.clockTime)
        let clockVariant = WidgetSnapshot(
            generatedAt: baseDate,
            tokenTotals: base.tokenTotals,
            quotas: base.quotas,
            displaySettings: clockSettings,
            isQuotaStale: base.isQuotaStale,
            lastSuccessfulQuotaFetch: base.lastSuccessfulQuotaFetch
        )
        XCTAssertNotEqual(base.renderFingerprint, clockVariant.renderFingerprint)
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

    func testRenderFingerprintTracksFourthQuotaHiddenProvidersAndNonTopThreeStyles() {
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let tokens = WidgetTokenTotals(todayTokens: 1000, weekTokens: 5000)
        let extraQuotas = ["z.ai", "google-one", "claude", "codex"].enumerated().map { idx, key in
            makeQuota(key: key, sessionRemaining: Double(80 - idx * 10), now: baseDate)
        }
        let settings = QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            statusBarProviderKeys: ["z.ai", "google-one", "claude"],
            hasCustomized: true
        )
        let base = WidgetSnapshot(
            generatedAt: baseDate,
            tokenTotals: tokens,
            quotas: extraQuotas,
            displaySettings: settings
        )

        var mutatedFourth = extraQuotas
        mutatedFourth[3] = makeQuota(key: "codex", sessionRemaining: 12.0, now: baseDate)
        let fourthQuotaChanged = WidgetSnapshot(
            generatedAt: baseDate,
            tokenTotals: tokens,
            quotas: mutatedFourth,
            displaySettings: settings
        )
        XCTAssertNotEqual(base.renderFingerprint, fourthQuotaChanged.renderFingerprint)

        var hiddenSettings = settings
        hiddenSettings.hiddenProviderKeys = ["codex"]
        let hiddenVariant = WidgetSnapshot(
            generatedAt: baseDate,
            tokenTotals: tokens,
            quotas: extraQuotas,
            displaySettings: hiddenSettings
        )
        XCTAssertNotEqual(base.renderFingerprint, hiddenVariant.renderFingerprint)

        var nonTopThreeStyleSettings = settings
        nonTopThreeStyleSettings.providerStyles = ["codex": .bars]
        let nonTopThreeStyleVariant = WidgetSnapshot(
            generatedAt: baseDate,
            tokenTotals: tokens,
            quotas: extraQuotas,
            displaySettings: nonTopThreeStyleSettings
        )
        XCTAssertNotEqual(base.renderFingerprint, nonTopThreeStyleVariant.renderFingerprint)
    }

    func testWidgetSnapshotStoreCachesPositiveContainerURLAndRetriesTransientNil() throws {
        let dir = try makeTempDir()
        let lookupCount = LockedBox(0)
        let store = WidgetSnapshotStore(
            appGroupIdentifier: "group.com.zmeter.test.cache",
            containerURLProvider: { _ in
                lookupCount.withValue { $0 += 1 }
                return dir
            }
        )

        let firstURL = try XCTUnwrap(store.snapshotFileURL)
        let secondURL = try XCTUnwrap(store.snapshotFileURL)
        XCTAssertEqual(firstURL, secondURL)

        let sample = makeSampleSnapshot(now: Date(timeIntervalSince1970: 1_760_000_000))
        XCTAssertTrue(store.save(sample))
        XCTAssertTrue(store.save(sample))
        XCTAssertEqual(lookupCount.withValue { $0 }, 1)

        let transientLookups = LockedBox(0)
        let transientStore = WidgetSnapshotStore(
            appGroupIdentifier: "group.com.zmeter.test.transient",
            containerURLProvider: { _ in
                let attempt = transientLookups.withValue { count -> Int in
                    count += 1
                    return count
                }
                return attempt == 1 ? nil : dir
            }
        )
        XCTAssertNil(transientStore.snapshotFileURL)
        XCTAssertTrue(transientStore.save(sample))
        XCTAssertTrue(transientStore.save(sample))
        XCTAssertEqual(transientLookups.withValue { $0 }, 2)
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
        let results = LockedBox<(offMain: [Bool], saved: [Bool])>(([], []))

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
                results.withValue { state in
                    state.offMain.append(!Thread.isMainThread)
                    state.saved.append(saved)
                }
                allCompleted.fulfill()
            }
        }

        XCTAssertEqual(store.writeAttemptCount, 0)
        gate.signal()

        wait(for: [allCompleted], timeout: 2.0)
        let recorded = results.withValue { $0 }
        XCTAssertEqual(recorded.offMain, Array(repeating: true, count: totalEnqueued))
        XCTAssertEqual(recorded.saved, Array(repeating: true, count: totalEnqueued))
        XCTAssertEqual(store.writeAttemptCount, 1)
        XCTAssertEqual(store.load(), snapshots.last)
    }
}

extension WidgetPersistenceThrottlingTests {
    private func makeAutoSnapshot(
        generatedAt: Date,
        quotas: [ProviderQuota],
        mode: StatusBarQuotaSourceMode = .autoLimiting
    ) -> WidgetSnapshot {
        WidgetSnapshot(
            generatedAt: generatedAt,
            tokenTotals: WidgetTokenTotals(todayTokens: 1000, weekTokens: 5000),
            quotas: quotas,
            displaySettings: QuotaDisplaySettings(statusBarSourceMode: mode, hasCustomized: true)
        )
    }

    func testRenderFingerprintStabilizesAutoLimitingAcrossAdvancingTimestamps() {
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let quotas = [
            makeQuota(key: "z.ai", sessionRemaining: 40.0, now: baseDate),
            makeQuota(key: "claude", sessionRemaining: 80.0, now: baseDate)
        ]
        let first = makeAutoSnapshot(generatedAt: baseDate, quotas: quotas)
        let second = makeAutoSnapshot(generatedAt: baseDate.addingTimeInterval(120), quotas: quotas)

        let firstSelection = first.statusBarQuotaMode(now: first.generatedAt).limitingSelection
        let secondSelection = second.statusBarQuotaMode(now: second.generatedAt).limitingSelection
        XCTAssertNotNil(firstSelection)
        XCTAssertNotNil(secondSelection)
        XCTAssertNotEqual(firstSelection, secondSelection)
        XCTAssertEqual(first.renderFingerprint, second.renderFingerprint)
        XCTAssertEqual(first.renderFingerprint.statusBarSourceMode, .autoLimiting)
        XCTAssertNil(first.renderFingerprint.statusBarQuotaMode.limitingSelection)
    }

    func testRenderFingerprintInvalidatesOnSourceModeToggleAndAutoLimitingWinnerChange() {
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let emptyPinned = makeAutoSnapshot(generatedAt: baseDate, quotas: [], mode: .pinned)
        let emptyAuto = makeAutoSnapshot(generatedAt: baseDate, quotas: [], mode: .autoLimiting)
        XCTAssertNotEqual(emptyPinned.renderFingerprint, emptyAuto.renderFingerprint)

        let zaiLeading = makeAutoSnapshot(
            generatedAt: baseDate,
            quotas: [
                makeQuota(key: "z.ai", sessionRemaining: 20.0, now: baseDate),
                makeQuota(key: "claude", sessionRemaining: 80.0, now: baseDate)
            ]
        )
        let claudeLeading = makeAutoSnapshot(
            generatedAt: baseDate,
            quotas: [
                makeQuota(key: "z.ai", sessionRemaining: 80.0, now: baseDate),
                makeQuota(key: "claude", sessionRemaining: 20.0, now: baseDate)
            ]
        )
        XCTAssertNotEqual(zaiLeading.renderFingerprint, claudeLeading.renderFingerprint)

        let weeklyLeadingQuota = ProviderQuota(
            provider: "z.ai",
            canonicalKey: "z.ai",
            plan: "Pro",
            sessionRemainingPercent: 90.0,
            sessionResetsAt: baseDate.addingTimeInterval(3600),
            sessionWindowDuration: QuotaWindowDuration.session,
            weeklyRemainingPercent: 5.0,
            weeklyResetsAt: baseDate.addingTimeInterval(86400),
            weeklyWindowDuration: QuotaWindowDuration.weekly,
            metrics: []
        )
        let weeklyLeading = makeAutoSnapshot(
            generatedAt: baseDate,
            quotas: [weeklyLeadingQuota, makeQuota(key: "claude", sessionRemaining: 80.0, now: baseDate)]
        )
        XCTAssertEqual(zaiLeading.renderFingerprint.statusBarQuotaMode.items.first?.limitingWindow, .session)
        XCTAssertEqual(weeklyLeading.renderFingerprint.statusBarQuotaMode.items.first?.limitingWindow, .weekly)
        XCTAssertNotEqual(zaiLeading.renderFingerprint, weeklyLeading.renderFingerprint)
    }

    @MainActor
    func testSyncWidgetSnapshotInAutoLimitingModeDeduplicatesRepeatedWrites() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
        let snapshotStore = WidgetSnapshotStore(fileURL: fileURL)
        let suiteName = "com.zmeter.tests.autolimiting.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let reloader = DebouncedWidgetReloader(
            debounceInterval: 0,
            minimumReloadInterval: 60,
            now: { baseDate },
            reloadHandler: {}
        )
        defer { reloader.cancel() }

        let store = Store(
            defaults: defaults,
            now: { baseDate },
            widgetSnapshotStore: snapshotStore,
            widgetReloader: reloader
        )
        store.quotaSettings = QuotaDisplaySettings(statusBarSourceMode: .autoLimiting, hasCustomized: true)
        store.quotas = [
            makeQuota(key: "z.ai", sessionRemaining: 40.0, now: baseDate),
            makeQuota(key: "claude", sessionRemaining: 80.0, now: baseDate)
        ]
        for step in 0 ..< 5 {
            store.syncWidgetSnapshot(now: baseDate.addingTimeInterval(Double(step * 30)))
            snapshotStore.waitForPendingWrites()
        }
        XCTAssertEqual(snapshotStore.writeAttemptCount, 1)
    }
}
