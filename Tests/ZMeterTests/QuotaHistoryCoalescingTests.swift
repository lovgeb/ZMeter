import Combine
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private final class LockedWriteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.withLock { count += 1 }
    }

    var value: Int {
        lock.withLock { count }
    }
}

private final class CoalescingWriteRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshots: [QuotaHistorySnapshot] = []
    let firstWriteStarted = DispatchSemaphore(value: 0)
    let releaseFirstWrite = DispatchSemaphore(value: 0)

    func record(_ snapshot: QuotaHistorySnapshot) {
        let isFirst = lock.withLock { () -> Bool in
            snapshots.append(snapshot)
            return snapshots.count == 1
        }
        if isFirst {
            firstWriteStarted.signal()
            _ = releaseFirstWrite.wait(timeout: .now() + 5)
        }
    }

    var recordedSnapshots: [QuotaHistorySnapshot] {
        lock.withLock { snapshots }
    }
}

final class QuotaHistoryCoalescingTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterQuotaHistoryCoalescing-\(UUID().uuidString)", directoryHint: .isDirectory)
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

    func testRecordDetailedClassifiesStructuralVsDuplicateTimestampUpdates() {
        let base = Date(timeIntervalSince1970: 1_760_000_000)
        let reset = base.addingTimeInterval(14400)
        var snapshot = QuotaHistorySnapshot(updatedAt: base)
        let quota = makeQuota(sessionRemaining: 80.0, sessionResetsAt: reset)

        let first = snapshot.recordDetailed(quotas: [quota], at: base, deduplicationInterval: 180)
        XCTAssertTrue(first.hasStructuralChange)
        XCTAssertEqual(first.capturedAtBySeriesKey["claude:session"], base)

        let duplicateAt60s = base.addingTimeInterval(60)
        let duplicate = snapshot.recordDetailed(quotas: [quota], at: duplicateAt60s, deduplicationInterval: 180)
        XCTAssertFalse(duplicate.hasStructuralChange)
        XCTAssertTrue(duplicate.didUpdateCaptureTime)
        XCTAssertTrue(duplicate.didMutate)
        XCTAssertEqual(duplicate.capturedAtBySeriesKey["claude:session"], duplicateAt60s)

        let sameTimestamp = snapshot.recordDetailed(quotas: [quota], at: duplicateAt60s, deduplicationInterval: 180)
        XCTAssertFalse(sameTimestamp.hasStructuralChange)
        XCTAssertFalse(sameTimestamp.didUpdateCaptureTime)
        XCTAssertFalse(sameTimestamp.didMutate)

        let afterWindow = base.addingTimeInterval(240)
        let appended = snapshot.recordDetailed(quotas: [quota], at: afterWindow, deduplicationInterval: 180)
        XCTAssertTrue(appended.hasStructuralChange)
        XCTAssertEqual(appended.capturedAtBySeriesKey["claude:session"], afterWindow)
    }

    @MainActor
    func testDuplicateQuotaPollsSkipDiskWritesAndPublishWhileUpdatingInMemoryCaptureTime() throws {
        let dir = try makeTempDir()
        let historyURL = dir.appending(component: "quota-history.json", directoryHint: .notDirectory)
        let counter = LockedWriteCounter()
        let historyStore = QuotaHistoryStore(historyURL: historyURL) { _ in counter.increment() }
        let suiteName = "com.zmeter.tests.quotahistory.dedup.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let store = Store(
            defaults: defaults,
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "snap.json", directoryHint: .notDirectory)),
            quotaHistoryStore: historyStore
        )
        let start = Date(timeIntervalSince1970: 1_760_000_000)
        let quota = makeQuota(sessionRemaining: 80.0, sessionResetsAt: start.addingTimeInterval(14400))

        var objectWillChangeCount = 0
        let cancellable = store.quotaStore.objectWillChange.sink { _ in objectWillChangeCount += 1 }
        defer { cancellable.cancel() }

        store.recordQuotaHistory(for: [quota], at: start)
        historyStore.flush()
        XCTAssertEqual(counter.value, 1)
        XCTAssertEqual(objectWillChangeCount, 1)

        let poll120 = start.addingTimeInterval(120)
        store.recordQuotaHistory(for: [quota], at: start.addingTimeInterval(60))
        store.recordQuotaHistory(for: [quota], at: poll120)
        historyStore.flush()
        XCTAssertEqual(counter.value, 1)
        XCTAssertEqual(objectWillChangeCount, 1)
        XCTAssertEqual(store.quotaHistorySeries(providerKey: "claude", window: .session)?.activeSamples.count, 1)
        XCTAssertEqual(store.quotaHistorySeries(providerKey: "claude", window: .session)?.lastCapturedAt, poll120)

        let poll240 = start.addingTimeInterval(240)
        store.recordQuotaHistory(for: [quota], at: poll240)
        historyStore.flush()
        XCTAssertEqual(counter.value, 2)
        XCTAssertEqual(objectWillChangeCount, 2)
        XCTAssertEqual(store.quotaHistorySeries(providerKey: "claude", window: .session)?.activeSamples.count, 2)
        XCTAssertEqual(store.quotaHistorySeries(providerKey: "claude", window: .session)?.lastCapturedAt, poll240)
    }

    func testWriteAsyncCoalescesRapidPendingSnapshotsAndFlushDrainsLatest() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "quota-history.json", directoryHint: .notDirectory)
        let recorder = CoalescingWriteRecorder()
        let store = QuotaHistoryStore(historyURL: fileURL) { snapshot in
            recorder.record(snapshot)
        }

        let base = Date(timeIntervalSince1970: 1_760_000_000)
        let reset = base.addingTimeInterval(14400)
        var snapshot = QuotaHistorySnapshot(updatedAt: base)

        snapshot.record(quotas: [makeQuota(sessionRemaining: 95.0, sessionResetsAt: reset)], at: base)
        store.writeAsync(snapshot)
        XCTAssertEqual(recorder.firstWriteStarted.wait(timeout: .now() + 5), .success)

        // Queue 5 rapid structural updates while the first write is still in flight.
        for step in 1 ... 5 {
            let pct = 95.0 - Double(step * 5)
            let timestamp = base.addingTimeInterval(TimeInterval(step * 300))
            snapshot.record(quotas: [makeQuota(sessionRemaining: pct, sessionResetsAt: reset)], at: timestamp)
            store.writeAsync(snapshot)
        }

        recorder.releaseFirstWrite.signal()
        store.flush()

        XCTAssertEqual(recorder.recordedSnapshots.count, 2)
        XCTAssertEqual(recorder.recordedSnapshots.last, snapshot)
        let reloaded = store.load()
        XCTAssertEqual(reloaded, snapshot)
        XCTAssertEqual(reloaded.series(for: "claude", window: .session)?.activeSamples.count, 6)
        XCTAssertEqual(reloaded.series(for: "claude", window: .session)?.activeSamples.last?.remainingPercent, 70.0)
    }

    func testSteadyStateDuplicatePollingAvoids240SampleSerializationCost() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "quota-history-bench.json", directoryHint: .notDirectory)
        let store = QuotaHistoryStore(historyURL: fileURL)

        let base = Date(timeIntervalSince1970: 1_760_000_000)
        let reset = base.addingTimeInterval(QuotaWindowDuration.weekly)
        let providers = ["claude", "codex", "copilot", "cursor"]
        var snapshot = QuotaHistorySnapshot(updatedAt: base)

        for idx in 0 ..< QuotaHistoryStore.defaultMaxSamplesPerCycle {
            let timestamp = base.addingTimeInterval(TimeInterval(idx * 300))
            let pct = max(5.0, 100.0 - Double(idx) * 0.3)
            let quotas = providers.map { key in
                makeQuota(
                    provider: key.capitalized,
                    canonicalKey: key,
                    sessionRemaining: pct,
                    sessionResetsAt: reset,
                    weeklyRemaining: pct,
                    weeklyResetsAt: reset
                )
            }
            snapshot.record(quotas: quotas, at: timestamp)
        }

        let finalIdx = QuotaHistoryStore.defaultMaxSamplesPerCycle - 1
        let lastTimestamp = base.addingTimeInterval(TimeInterval(finalIdx * 300))
        let finalPct = max(5.0, 100.0 - Double(finalIdx) * 0.3)
        let steadyQuotas = providers.map { key in
            makeQuota(
                provider: key.capitalized,
                canonicalKey: key,
                sessionRemaining: finalPct,
                sessionResetsAt: reset,
                weeklyRemaining: finalPct,
                weeklyResetsAt: reset
            )
        }

        var duplicateWrites = 0
        var working = snapshot
        for minute in 1 ... 2 {
            let pollAt = lastTimestamp.addingTimeInterval(TimeInterval(minute * 60))
            let outcome = working.recordDetailed(quotas: steadyQuotas, at: pollAt)
            XCTAssertFalse(outcome.hasStructuralChange)
            XCTAssertTrue(outcome.didUpdateCaptureTime)
            if outcome.hasStructuralChange {
                try store.write(working)
                duplicateWrites += 1
            }
        }
        XCTAssertEqual(duplicateWrites, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)))
    }
}
