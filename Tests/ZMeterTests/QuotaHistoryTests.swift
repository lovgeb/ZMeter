import Foundation
import XCTest
@testable import ZMeter
import ZMeterCore

final class QuotaHistoryTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterQuotaHistoryTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeQuota(
        provider: String = "Claude",
        canonicalKey: String = "claude",
        sessionRemaining: Double?,
        sessionResetsAt: Date?,
        weeklyRemaining: Double? = nil,
        weeklyResetsAt: Date? = nil
    ) -> ProviderQuota {
        var metrics: [QuotaMetricItem] = []
        if let sessionRemaining {
            metrics.append(QuotaMetricItem(
                label: "5h",
                remainingPercent: sessionRemaining,
                remainingLabel: nil,
                resetsAt: sessionResetsAt,
                windowDuration: QuotaWindowDuration.session
            ))
        }
        if let weeklyRemaining {
            metrics.append(QuotaMetricItem(
                label: "Weekly",
                remainingPercent: weeklyRemaining,
                remainingLabel: nil,
                resetsAt: weeklyResetsAt,
                windowDuration: QuotaWindowDuration.weekly
            ))
        }
        return ProviderQuota(
            provider: provider,
            canonicalKey: canonicalKey,
            plan: "Pro",
            sessionRemainingPercent: sessionRemaining,
            sessionResetsAt: sessionResetsAt,
            sessionWindowDuration: QuotaWindowDuration.session,
            weeklyRemainingPercent: weeklyRemaining,
            weeklyResetsAt: weeklyResetsAt,
            weeklyWindowDuration: QuotaWindowDuration.weekly,
            metrics: metrics
        )
    }

    func testSnapshotPersistenceRoundTripAndAtomicWrite() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "quota-history.json", directoryHint: .notDirectory)
        let store = QuotaHistoryStore(historyURL: fileURL)

        let base = Date(timeIntervalSince1970: 1_760_000_000)
        let sessionReset = base.addingTimeInterval(14400)
        let weeklyReset = base.addingTimeInterval(432_000)

        var snapshot = QuotaHistorySnapshot(updatedAt: base)
        let firstQuota = makeQuota(
            sessionRemaining: 92.0,
            sessionResetsAt: sessionReset,
            weeklyRemaining: 80.0,
            weeklyResetsAt: weeklyReset
        )
        let secondQuota = makeQuota(
            sessionRemaining: 84.5,
            sessionResetsAt: sessionReset,
            weeklyRemaining: 78.0,
            weeklyResetsAt: weeklyReset
        )

        XCTAssertTrue(snapshot.record(quotas: [firstQuota], at: base))
        XCTAssertTrue(snapshot.record(quotas: [secondQuota], at: base.addingTimeInterval(300)))

        try store.write(snapshot)
        let reloaded = store.load()

        XCTAssertEqual(reloaded, snapshot)
        XCTAssertEqual(reloaded.schemaVersion, QuotaHistorySnapshot.currentSchemaVersion)
        XCTAssertEqual(reloaded.series(for: "claude", window: .session)?.activeSamples.count, 2)
        XCTAssertEqual(reloaded.series(for: "claude", window: .weekly)?.activeSamples.count, 2)

        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.map(\.lastPathComponent), ["quota-history.json"])
    }

    func testAsyncWritePersistsOffMainThread() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "quota-history.json", directoryHint: .notDirectory)
        let store = QuotaHistoryStore(historyURL: fileURL)

        let base = Date(timeIntervalSince1970: 1_760_000_000)
        var snapshot = QuotaHistorySnapshot(updatedAt: base)
        snapshot.record(
            quotas: [makeQuota(sessionRemaining: 75.0, sessionResetsAt: base.addingTimeInterval(7200))],
            at: base
        )

        store.writeAsync(snapshot)
        store.flush()

        let loaded = store.load()
        XCTAssertEqual(loaded.series(for: "claude", window: .session)?.activeSamples.count, 1)
        XCTAssertEqual(loaded.series(for: "claude", window: .session)?.activeSamples.first?.remainingPercent, 75.0)
    }

    func testResetBoundarySegmentationByResetsAtAdvanceAndJitterTolerance() {
        let base = Date(timeIntervalSince1970: 1_760_000_000)
        let reset1 = base.addingTimeInterval(7200)
        var snapshot = QuotaHistorySnapshot(updatedAt: base)

        snapshot.record(quotas: [makeQuota(sessionRemaining: 60.0, sessionResetsAt: reset1)], at: base)
        snapshot.record(
            quotas: [makeQuota(sessionRemaining: 50.0, sessionResetsAt: reset1.addingTimeInterval(45))],
            at: base.addingTimeInterval(300)
        )

        var series = snapshot.series(for: "claude", window: .session)
        XCTAssertEqual(series?.activeSamples.count, 2)
        XCTAssertNil(series?.previousCycle)

        let reset2 = reset1.addingTimeInterval(QuotaWindowDuration.session)
        snapshot.record(
            quotas: [makeQuota(sessionRemaining: 98.0, sessionResetsAt: reset2)],
            at: base.addingTimeInterval(7500)
        )

        series = snapshot.series(for: "claude", window: .session)
        XCTAssertEqual(series?.activeSamples.count, 1)
        XCTAssertEqual(series?.activeSamples.first?.remainingPercent, 98.0)
        XCTAssertEqual(series?.previousCycle?.samples.count, 2)
    }

    func testResetBoundarySegmentationByUpwardRecoveryJump() {
        let base = Date(timeIntervalSince1970: 1_760_000_000)
        var snapshot = QuotaHistorySnapshot(updatedAt: base)

        snapshot.record(quotas: [makeQuota(sessionRemaining: 20.0, sessionResetsAt: nil)], at: base)
        snapshot.record(
            quotas: [makeQuota(sessionRemaining: 12.0, sessionResetsAt: nil)],
            at: base.addingTimeInterval(300)
        )
        snapshot.record(
            quotas: [makeQuota(sessionRemaining: 95.0, sessionResetsAt: nil)],
            at: base.addingTimeInterval(600)
        )

        let series = snapshot.series(for: "claude", window: .session)
        XCTAssertEqual(series?.activeSamples.count, 1)
        XCTAssertEqual(series?.activeSamples.first?.remainingPercent, 95.0)
        XCTAssertEqual(series?.previousCycle?.samples.count, 2)
    }

    func testDuplicateConsecutiveSampleSkippedWithinIntervalUpdatesCaptureTime() {
        let base = Date(timeIntervalSince1970: 1_760_000_000)
        let reset = base.addingTimeInterval(14400)
        var snapshot = QuotaHistorySnapshot(updatedAt: base)
        let quota = makeQuota(sessionRemaining: 80.0, sessionResetsAt: reset)

        XCTAssertTrue(snapshot.record(quotas: [quota], at: base, deduplicationInterval: 180))
        let firstTime = base.addingTimeInterval(60)
        XCTAssertTrue(snapshot.record(quotas: [quota], at: firstTime, deduplicationInterval: 180))

        var series = snapshot.series(for: "claude", window: .session)
        XCTAssertEqual(series?.activeSamples.count, 1)
        XCTAssertEqual(series?.lastCapturedAt, firstTime)

        let secondTime = base.addingTimeInterval(240)
        XCTAssertTrue(snapshot.record(quotas: [quota], at: secondTime, deduplicationInterval: 180))

        series = snapshot.series(for: "claude", window: .session)
        XCTAssertEqual(series?.activeSamples.count, 2)
        XCTAssertEqual(series?.lastCapturedAt, secondTime)
    }

    func testPointCapPruningRetainsMostRecentSamples() {
        let base = Date(timeIntervalSince1970: 1_760_000_000)
        let reset = base.addingTimeInterval(QuotaWindowDuration.session)
        var snapshot = QuotaHistorySnapshot(updatedAt: base)

        for idx in 0 ..< 10 {
            let pct = Double(100 - idx * 5)
            let timestamp = base.addingTimeInterval(TimeInterval(idx * 300))
            snapshot.record(
                quotas: [makeQuota(sessionRemaining: pct, sessionResetsAt: reset)],
                at: timestamp,
                maxSamplesPerCycle: 4
            )
        }

        let samples = snapshot.series(for: "claude", window: .session)?.activeSamples ?? []
        XCTAssertEqual(samples.count, 4)
        XCTAssertEqual(samples.map(\.remainingPercent), [70.0, 65.0, 60.0, 55.0])
    }

    func testMissingAndCorruptHistoryFilesRecoverGracefully() throws {
        let dir = try makeTempDir()
        let missingURL = dir.appending(component: "does-not-exist.json", directoryHint: .notDirectory)
        XCTAssertTrue(QuotaHistoryStore(historyURL: missingURL).load().series.isEmpty)

        let corruptURL = dir.appending(component: "corrupt.json", directoryHint: .notDirectory)
        try Data("{not valid json!!!".utf8).write(to: corruptURL)
        let recovered = QuotaHistoryStore(historyURL: corruptURL).load()
        XCTAssertTrue(recovered.series.isEmpty)
        XCTAssertEqual(recovered.schemaVersion, QuotaHistorySnapshot.currentSchemaVersion)
    }

    @MainActor
    func testStoreApplyQuotaFetchResultRecordsAndPersistsHistory() throws {
        let dir = try makeTempDir()
        let historyURL = dir.appending(component: "quota-history.json", directoryHint: .notDirectory)
        let historyStore = QuotaHistoryStore(historyURL: historyURL)
        let suiteName = "com.zmeter.tests.quotahistory.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let store = Store(
            defaults: defaults,
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "snap.json", directoryHint: .notDirectory)),
            quotaHistoryStore: historyStore
        )

        let startTime = Date(timeIntervalSince1970: 1_760_000_000)
        let reset = startTime.addingTimeInterval(14400)
        let firstQuota = makeQuota(
            sessionRemaining: 88.0,
            sessionResetsAt: reset,
            weeklyRemaining: 70.0,
            weeklyResetsAt: reset
        )
        let secondQuota = makeQuota(
            sessionRemaining: 76.0,
            sessionResetsAt: reset,
            weeklyRemaining: 68.0,
            weeklyResetsAt: reset
        )

        store.applyQuotaFetchResult(
            .success(QuotaFetchResult(quotas: [firstQuota], unavailableProviders: [], sourceHealth: [])),
            at: startTime
        )
        store.applyQuotaFetchResult(
            .success(QuotaFetchResult(quotas: [secondQuota], unavailableProviders: [], sourceHealth: [])),
            at: startTime.addingTimeInterval(300)
        )
        historyStore.flush()

        let sessionSeries = store.quotaHistorySeries(providerKey: "claude", window: .session)
        XCTAssertEqual(sessionSeries?.activeSamples.count, 2)
        XCTAssertEqual(sessionSeries?.activeSamples.last?.remainingPercent, 76.0)

        let reloaded = historyStore.load()
        XCTAssertEqual(reloaded.series(for: "claude", window: .session)?.activeSamples.count, 2)
        XCTAssertEqual(reloaded.series(for: "claude", window: .weekly)?.activeSamples.count, 2)

        store.applyQuotaFetchResult(.failure(NSError(domain: "test", code: 1)), at: startTime.addingTimeInterval(600))
        XCTAssertEqual(store.quotas.count, 1)
        XCTAssertEqual(store.quotaHistorySeries(providerKey: "claude", window: .session)?.activeSamples.count, 2)
    }
}

final class QuotaBurndownGeometryTests: XCTestCase {
    func testBurndownGeometryNormalizationAndHoverLookup() {
        let start = Date(timeIntervalSince1970: 1_760_000_000)
        let duration = QuotaWindowDuration.session
        let resetsAt = start.addingTimeInterval(duration)

        let firstSample = QuotaHistorySample(
            capturedAt: start.addingTimeInterval(duration * 0.25),
            remainingPercent: 80.0,
            resetsAt: resetsAt,
            windowDuration: duration
        )
        let secondSample = QuotaHistorySample(
            capturedAt: start.addingTimeInterval(duration * 0.50),
            remainingPercent: 40.0,
            resetsAt: resetsAt,
            windowDuration: duration
        )

        let geometry = QuotaBurndownGeometry.make(
            samples: [firstSample, secondSample],
            resetsAt: resetsAt,
            windowDuration: duration
        )

        XCTAssertTrue(geometry.hasEvenUseGuide)
        XCTAssertEqual(geometry.windowStart, start)
        XCTAssertEqual(geometry.windowEnd, resetsAt)
        XCTAssertEqual(geometry.points.count, 2)
        XCTAssertEqual(geometry.points[0].normalizedX, 0.25, accuracy: 1e-6)
        XCTAssertEqual(geometry.points[0].normalizedY, 0.80, accuracy: 1e-6)
        XCTAssertEqual(geometry.points[1].normalizedX, 0.50, accuracy: 1e-6)
        XCTAssertEqual(geometry.points[1].normalizedY, 0.40, accuracy: 1e-6)

        XCTAssertEqual(QuotaBurndownGeometry.nearestSampleIndex(atNormalizedX: 0.20, points: geometry.points), 0)
        XCTAssertEqual(QuotaBurndownGeometry.nearestSampleIndex(atNormalizedX: 0.45, points: geometry.points), 1)
        XCTAssertNil(QuotaBurndownGeometry.nearestSampleIndex(atNormalizedX: 0.5, points: []))
    }
}
