import Combine
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

@MainActor
final class QuotaBatchSyncTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterQuotaBatchSyncTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeStore(now: @escaping () -> Date) throws -> Store {
        let dir = try makeTempDir()
        let suiteName = "com.zmeter.tests.quotabatch.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let store = Store(
            defaults: defaults,
            now: now,
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "snap.json", directoryHint: .notDirectory)),
            quotaHistoryStore: QuotaHistoryStore(
                historyURL: dir.appending(component: "quota-history.json", directoryHint: .notDirectory)
            )
        )
        store.localAPIServer = LoopbackHTTPServer(stateBox: store.localAPIStateBox) { _ in }
        return store
    }

    private func makeQuota(
        provider: String = "Claude",
        canonicalKey: String = "claude",
        sessionRemaining: Double,
        sessionResetsAt: Date,
        weeklyRemaining: Double = 70.0,
        weeklyResetsAt: Date? = nil
    ) -> ProviderQuota {
        let weeklyReset = weeklyResetsAt ?? sessionResetsAt
        let metrics = [
            QuotaMetricItem(
                label: "5h",
                remainingPercent: sessionRemaining,
                remainingLabel: nil,
                resetsAt: sessionResetsAt,
                windowDuration: QuotaWindowDuration.session
            ),
            QuotaMetricItem(
                label: "Weekly",
                remainingPercent: weeklyRemaining,
                remainingLabel: nil,
                resetsAt: weeklyReset,
                windowDuration: QuotaWindowDuration.weekly
            )
        ]
        return ProviderQuota(
            provider: provider,
            canonicalKey: canonicalKey,
            plan: "Pro",
            sessionRemainingPercent: sessionRemaining,
            sessionResetsAt: sessionResetsAt,
            sessionWindowDuration: QuotaWindowDuration.session,
            weeklyRemainingPercent: weeklyRemaining,
            weeklyResetsAt: weeklyReset,
            weeklyWindowDuration: QuotaWindowDuration.weekly,
            metrics: metrics
        )
    }

    func testChangedPollRunsSingleStatusBarAndLocalAPISyncWithSingleContext() throws {
        let pollTime = Date(timeIntervalSince1970: 1_760_000_000)
        let resetTime = pollTime.addingTimeInterval(14400)
        let store = try makeStore { pollTime }

        let initialStatusBarSyncs = store.statusBarSyncCount
        let initialLocalAPISyncs = store.localAPISyncCount
        let initialSnapshotBuilds = store.localAPISnapshotBuildCount
        let initialContextBuilds = store.quotaDefaultContextBuildCount
        let initialCountdownSchedules = store.readoutCountdownScheduleCount

        let quota = makeQuota(sessionRemaining: 84.0, sessionResetsAt: resetTime)
        let payload = QuotaFetchResult(
            quotas: [quota],
            unavailableProviders: ["codex"],
            sourceHealth: [.healthy(source: .tokscale, at: pollTime)]
        )

        store.applyQuotaFetchResult(.success(payload), at: pollTime)

        XCTAssertEqual(store.statusBarSyncCount - initialStatusBarSyncs, 1)
        XCTAssertEqual(store.localAPISyncCount - initialLocalAPISyncs, 1)
        XCTAssertEqual(store.localAPISnapshotBuildCount - initialSnapshotBuilds, 1)
        XCTAssertEqual(store.quotaDefaultContextBuildCount - initialContextBuilds, 1)
        XCTAssertEqual(store.readoutCountdownScheduleCount - initialCountdownSchedules, 1)

        XCTAssertEqual(store.quotas, [quota])
        XCTAssertEqual(store.unavailableQuotaProviders, ["codex"])
        XCTAssertEqual(store.lastSuccessfulQuotaFetch, pollTime)
        XCTAssertEqual(store.statusBarState.content.mode.displayedQuotas.map(\.accountKey), [quota.accountKey])
        XCTAssertEqual(store.localAPIStateBox.snapshot.cachedSnapshot.quotas, [quota])
        XCTAssertEqual(
            store.localAPIStateBox.snapshot.quotaHistory.series(for: "claude", window: .session)?.activeSamples.count,
            1
        )
    }

    func testUnchangedPollTriggersZeroSyncsRebuildsAndObjectWillChange() throws {
        let pollTime = Date(timeIntervalSince1970: 1_760_000_000)
        let resetTime = pollTime.addingTimeInterval(14400)
        let store = try makeStore { pollTime }

        let quota = makeQuota(sessionRemaining: 80.0, sessionResetsAt: resetTime)
        let payload = QuotaFetchResult(
            quotas: [quota],
            unavailableProviders: [],
            sourceHealth: [.healthy(source: .tokscale, at: pollTime)]
        )

        store.applyQuotaFetchResult(.success(payload), at: pollTime)
        let snapshotBefore = store.localAPIStateBox.snapshot

        var objectWillChangeCount = 0
        let cancellable = store.quotaStore.objectWillChange.sink { _ in
            objectWillChangeCount += 1
        }
        defer { cancellable.cancel() }

        let statusBarSyncsBefore = store.statusBarSyncCount
        let localAPISyncsBefore = store.localAPISyncCount
        let snapshotBuildsBefore = store.localAPISnapshotBuildCount
        let contextBuildsBefore = store.quotaDefaultContextBuildCount
        let countdownBefore = store.readoutCountdownScheduleCount

        store.applyQuotaFetchResult(.success(payload), at: pollTime)

        XCTAssertEqual(objectWillChangeCount, 0)
        XCTAssertEqual(store.statusBarSyncCount, statusBarSyncsBefore)
        XCTAssertEqual(store.localAPISyncCount, localAPISyncsBefore)
        XCTAssertEqual(store.localAPISnapshotBuildCount, snapshotBuildsBefore)
        XCTAssertEqual(store.quotaDefaultContextBuildCount, contextBuildsBefore)
        XCTAssertEqual(store.readoutCountdownScheduleCount, countdownBefore)
        XCTAssertEqual(store.localAPIStateBox.snapshot, snapshotBefore)
    }

    func testMakeLocalAPIStateSnapshotReusesPrecomputedContext() throws {
        let pollTime = Date(timeIntervalSince1970: 1_760_000_000)
        let resetTime = pollTime.addingTimeInterval(14400)
        let store = try makeStore { pollTime }
        let quota = makeQuota(sessionRemaining: 75.0, sessionResetsAt: resetTime)
        store.applyQuotaFetchResult(
            .success(QuotaFetchResult(quotas: [quota], unavailableProviders: [], sourceHealth: [])),
            at: pollTime
        )

        let precomputed = QuotaDefaultContext(
            subscribedProviderKeys: ["claude"],
            providerTokenUsage: ["claude": 4200]
        )
        let contextBuildsBefore = store.quotaDefaultContextBuildCount
        let snapshot = store.makeLocalAPIStateSnapshot(at: pollTime, context: precomputed)

        XCTAssertEqual(store.quotaDefaultContextBuildCount, contextBuildsBefore)
        XCTAssertEqual(snapshot.quotaDefaultContext, precomputed)
        XCTAssertEqual(snapshot.cachedSnapshot.statusBarProviderKeys, [quota.accountKey])
    }

    func testFailureAndIdenticalRepeatedFailureSyncOnceThenZero() throws {
        let firstTime = Date(timeIntervalSince1970: 1_760_000_000)
        let failureTime = firstTime.addingTimeInterval(300)
        let resetTime = firstTime.addingTimeInterval(14400)
        let store = try makeStore { failureTime }

        let quota = makeQuota(sessionRemaining: 72.0, sessionResetsAt: resetTime)
        store.applyQuotaFetchResult(
            .success(QuotaFetchResult(
                quotas: [quota],
                unavailableProviders: [],
                sourceHealth: [.healthy(source: .tokscale, at: firstTime)]
            )),
            at: firstTime
        )

        let failureHealth = SourceHealth.failed(
            source: .tokscale,
            error: TokscaleError.executionFailed(exitCode: 403, message: "expired"),
            at: failureTime
        )
        let failure = QuotaFetchFailure(
            underlying: TokscaleError.executionFailed(exitCode: 403, message: "expired"),
            sourceHealth: [failureHealth]
        )

        let statusBarBeforeFirstFailure = store.statusBarSyncCount
        let localAPIBeforeFirstFailure = store.localAPISyncCount
        let countdownBeforeFirstFailure = store.readoutCountdownScheduleCount

        store.applyQuotaFetchResult(.failure(failure), at: failureTime)

        XCTAssertEqual(store.statusBarSyncCount - statusBarBeforeFirstFailure, 1)
        XCTAssertEqual(store.localAPISyncCount - localAPIBeforeFirstFailure, 1)
        XCTAssertEqual(store.readoutCountdownScheduleCount, countdownBeforeFirstFailure)
        XCTAssertTrue(store.quotaHealth.isStale)
        XCTAssertEqual(store.quotas, [quota])

        var objectWillChangeCount = 0
        let cancellable = store.quotaStore.objectWillChange.sink { _ in
            objectWillChangeCount += 1
        }
        defer { cancellable.cancel() }

        let statusBarBeforeRepeat = store.statusBarSyncCount
        let snapshotBuildsBeforeRepeat = store.localAPISnapshotBuildCount
        store.applyQuotaFetchResult(.failure(failure), at: failureTime)

        XCTAssertEqual(objectWillChangeCount, 0)
        XCTAssertEqual(store.statusBarSyncCount, statusBarBeforeRepeat)
        XCTAssertEqual(store.localAPISnapshotBuildCount, snapshotBuildsBeforeRepeat)
    }

    func testHistoryOnlyBatchUpdateSyncsLocalAPIWithoutStatusBarSync() throws {
        let pollTime = Date(timeIntervalSince1970: 1_760_000_000)
        let resetTime = pollTime.addingTimeInterval(14400)
        let store = try makeStore { pollTime }

        let quota = makeQuota(sessionRemaining: 66.0, sessionResetsAt: resetTime)
        let sourceHealth = [SourceHealth.healthy(source: .tokscale, at: pollTime)]
        store.quotas = [quota]
        store.lastSuccessfulQuotaFetch = pollTime
        store.quotaHealth = QuotaHealthState(sources: sourceHealth, isStale: false, isDismissed: false)

        let statusBarBefore = store.statusBarSyncCount
        let localAPIBefore = store.localAPISyncCount
        let countdownBefore = store.readoutCountdownScheduleCount

        store.applyQuotaFetchResult(
            .success(QuotaFetchResult(quotas: [quota], unavailableProviders: [], sourceHealth: sourceHealth)),
            at: pollTime
        )

        XCTAssertEqual(store.statusBarSyncCount, statusBarBefore)
        XCTAssertEqual(store.localAPISyncCount - localAPIBefore, 1)
        XCTAssertEqual(store.readoutCountdownScheduleCount, countdownBefore)
        XCTAssertEqual(
            store.localAPIStateBox.snapshot.quotaHistory.series(for: "claude", window: .session)?.activeSamples.count,
            1
        )
    }
}
