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
            alertsEnabled: base.displaySettings.alertsEnabled,
            lowThresholdPercent: base.displaySettings.lowThresholdPercent,
            notifyOnReset: base.displaySettings.notifyOnReset,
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
