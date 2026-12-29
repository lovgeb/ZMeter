import Foundation
import SQLite3
import XCTest
@testable import ZMeter
@testable import ZMeterCore

extension DevecoReaderTests {
    func testCachedSummarySkipsMergesOnIdleProbeAndReload() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "deveco.db")
        let cacheName = "test-deveco-cache-merge-\(UUID().uuidString).json"
        addTeardownBlock { ReaderDiskCache.removePartitioned(name: cacheName) }

        let database = try makeTestDB(at: dbURL, walMode: true)
        defer { sqlite3_close(database) }

        let now = Date()
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        insertRow(
            database, sessionID: "ses-1", created: nowMs - 2000, updated: 1000,
            json: assistantJSON(input: 100, output: 20)
        )

        let reader = DevecoReader(dbURL: dbURL, cacheName: cacheName)
        let first = reader.summarySync()
        XCTAssertEqual(reader.mergeCount, 1)
        XCTAssertNotNil(first.revision)

        let idle = reader.summarySync()
        XCTAssertEqual(idle, first)
        XCTAssertEqual(idle.revision, first.revision)
        XCTAssertEqual(reader.mergeCount, 1)

        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(60)],
            ofItemAtPath: dbURL.path(percentEncoded: false)
        )
        let afterProbe = reader.summarySync()
        XCTAssertEqual(reader.databaseOpenCount, 2)
        XCTAssertEqual(afterProbe.revision, first.revision)
        XCTAssertEqual(reader.mergeCount, 1)

        let reloaded = DevecoReader(dbURL: dbURL, cacheName: cacheName)
        let reloadedFirst = reloaded.summarySync()
        XCTAssertEqual(reloaded.databaseOpenCount, 0)
        XCTAssertEqual(reloaded.mergeCount, 1)
        let reloadedIdle = reloaded.summarySync()
        XCTAssertEqual(reloadedIdle.revision, reloadedFirst.revision)
        XCTAssertEqual(reloaded.mergeCount, 1)
    }

    func testCachedSummaryInvalidatesOnInsertAndMissingDatabase() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "deveco.db")
        let database = try makeTestDB(at: dbURL, walMode: true)

        let now = Date()
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let dayKey = localDayString(for: now)
        insertRow(
            database, sessionID: "ses-1", created: nowMs - 2000, updated: 1000,
            json: assistantJSON(input: 100, output: 20)
        )

        let reader = DevecoReader(dbURL: dbURL, cacheName: nil)
        let first = reader.summarySync()
        XCTAssertEqual(reader.mergeCount, 1)

        insertRow(
            database, sessionID: "ses-1", created: nowMs, updated: 2000,
            json: assistantJSON(input: 40, output: 10)
        )
        let afterInsert = reader.summarySync()
        XCTAssertEqual(reader.mergeCount, 2)
        XCTAssertNotEqual(afterInsert.revision, first.revision)
        XCTAssertEqual(afterInsert.daily[dayKey]?["glm-5.3"]?.tokens, 170)

        sqlite3_close(database)
        try FileManager.default.removeItem(at: dbURL)
        try? FileManager.default.removeItem(atPath: dbURL.path(percentEncoded: false) + "-wal")
        try? FileManager.default.removeItem(atPath: dbURL.path(percentEncoded: false) + "-shm")

        let afterMissing = reader.summarySync()
        XCTAssertTrue(afterMissing.daily.isEmpty)
        XCTAssertEqual(reader.mergeCount, 3)
        let afterMissingRepeat = reader.summarySync()
        XCTAssertEqual(afterMissingRepeat.revision, afterMissing.revision)
        XCTAssertEqual(reader.mergeCount, 3)
    }

    func testDevecoSummaryEquatableIgnoresRevision() {
        let now = Date()
        let daily: DailyUsageTable = ["2025-10-10": ["glm-5.3": DayModelUsage(messages: 1, input: 10)]]
        let lhs = DevecoSummary(daily: daily, lastActivity: now, revision: UUID())
        let rhs = DevecoSummary(daily: daily, lastActivity: now, revision: UUID())
        XCTAssertEqual(lhs, rhs)
    }

    @MainActor
    func testStoreApplyDevecoSummarySkipsTableDiffWhenRevisionMatches() throws {
        let suiteName = "com.zmeter.tests.deveco.store.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        var currentNow = Date(timeIntervalSince1970: 1_760_000_000)
        let store = Store(defaults: defaults, now: { currentNow })
        let emptyGraph = GraphJSON(summary: GraphJSON.Summary(totalTokens: 0), contributions: [])
        store.snapshot = SnapshotBuilder.build(from: emptyGraph, now: currentNow)

        let activeStamp = currentNow.addingTimeInterval(-60)
        let rev1 = UUID()
        let first = DevecoSummary(
            daily: ["2025-10-10": ["glm-5.3": DayModelUsage(messages: 1, input: 100)]],
            lastActivity: activeStamp,
            revision: rev1
        )
        store.applyDevecoSummary(first)
        XCTAssertTrue(store.pendingSnapshotRebuild)
        store.flushUpdates()

        let sameRevision = DevecoSummary(
            daily: ["2025-10-10": ["glm-5.3": DayModelUsage(messages: 50, input: 5000)]],
            lastActivity: activeStamp,
            revision: rev1
        )
        store.applyDevecoSummary(sameRevision)
        XCTAssertFalse(store.pendingSnapshotRebuild)
        XCTAssertFalse(store.hasPendingFlush)

        let nextRevision = DevecoSummary(
            daily: ["2025-10-10": ["glm-5.3": DayModelUsage(messages: 2, input: 200)]],
            lastActivity: activeStamp,
            revision: UUID()
        )
        store.applyDevecoSummary(nextRevision)
        XCTAssertTrue(store.pendingSnapshotRebuild)
        store.flushUpdates()

        currentNow = currentNow.addingTimeInterval(DevecoReader.activeWindow + 30)
        store.applyDevecoSummary(nextRevision)
        XCTAssertFalse(store.pendingSnapshotRebuild)
    }
}
