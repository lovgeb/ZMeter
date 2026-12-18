import Foundation
import SQLite3
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class DevecoReaderTests: XCTestCase {
    func testIdleStatSkipAndWALOnlyWrites() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "deveco.db")
        let cacheName = "test-deveco-wal-\(UUID().uuidString).json"
        addTeardownBlock {
            try? FileManager.default.removeItem(at: ReaderDiskCache.cacheDir.appending(component: cacheName))
        }

        let database = try makeTestDB(at: dbURL, walMode: true)
        defer { sqlite3_close(database) }

        let now = Date()
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let dayKey = localDayString(for: now)

        insertRow(
            database,
            sessionID: "ses-1",
            created: nowMs - 2000,
            updated: 1000,
            json: assistantJSON(input: 100, output: 20)
        )

        let reader = DevecoReader(dbURL: dbURL, cacheName: cacheName)
        let first = reader.summarySync()
        XCTAssertEqual(first.daily[dayKey]?["glm-5.3"]?.tokens, 120)
        XCTAssertEqual(reader.databaseOpenCount, 1)

        // Idle refresh with unchanged db and -wal metadata skips SQLite
        let idle = reader.summarySync()
        XCTAssertEqual(idle.daily[dayKey]?["glm-5.3"]?.tokens, 120)
        XCTAssertEqual(reader.databaseOpenCount, 1)

        // WAL-only write (autocheckpoint disabled) updates only deveco.db-wal
        XCTAssertTrue(FileManager.default.fileExists(atPath: dbURL.path(percentEncoded: false) + "-wal"))
        insertRow(
            database,
            sessionID: "ses-1",
            created: nowMs,
            updated: 2000,
            json: assistantJSON(input: 40, output: 10)
        )

        let afterWAL = reader.summarySync()
        XCTAssertEqual(reader.databaseOpenCount, 2)
        XCTAssertEqual(afterWAL.daily[dayKey]?["glm-5.3"]?.messages, 2)
        XCTAssertEqual(afterWAL.daily[dayKey]?["glm-5.3"]?.tokens, 170)
        XCTAssertEqual(afterWAL.lastActivity?.timeIntervalSince1970 ?? 0, Double(nowMs) / 1000, accuracy: 0.01)

        // Reloading from disk cache with unchanged WAL skips SQLite
        let reloaded = DevecoReader(dbURL: dbURL, cacheName: cacheName)
        let cached = reloaded.summarySync()
        XCTAssertEqual(reloaded.databaseOpenCount, 0)
        XCTAssertEqual(cached.daily[dayKey]?["glm-5.3"]?.tokens, 170)
    }

    func testSameMillisecondUpdatesAndInPlaceRevisions() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "deveco.db")
        let database = try makeTestDB(at: dbURL, walMode: true)
        defer { sqlite3_close(database) }

        let now = Date()
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let dayKey = localDayString(for: now)

        insertRow(
            database,
            sessionID: "ses-1",
            created: nowMs - 1000,
            updated: 5000,
            json: assistantJSON(model: "glm-5.3", input: 100, output: 20)
        )

        let reader = DevecoReader(dbURL: dbURL, cacheName: nil)
        let first = reader.summarySync()
        XCTAssertEqual(first.daily[dayKey]?["glm-5.3"]?.tokens, 120)

        // Same-millisecond insert at globalWatermark must not be missed or double-counted
        insertRow(
            database,
            sessionID: "ses-1",
            created: nowMs,
            updated: 5000,
            json: assistantJSON(model: "glm-5.3", input: 50, output: 10)
        )

        let sameMs = reader.summarySync()
        XCTAssertEqual(sameMs.daily[dayKey]?["glm-5.3"]?.messages, 2)
        XCTAssertEqual(sameMs.daily[dayKey]?["glm-5.3"]?.tokens, 180)
        XCTAssertEqual(reader.fullRescanCount, 0)

        // In-place token & model revision on rowid 1 replaces prior contribution cleanly
        updateRow(database, rowID: 1, updated: 6000, json: assistantJSON(model: "glm-5.4", input: 200, output: 40))
        let afterRevision1 = reader.summarySync()
        XCTAssertEqual(afterRevision1.daily[dayKey]?["glm-5.3"]?.tokens, 60)
        XCTAssertEqual(afterRevision1.daily[dayKey]?["glm-5.4"]?.tokens, 240)

        // Revising rowid 2 to glm-5.4 removes empty glm-5.3 entry
        updateRow(database, rowID: 2, updated: 7000, json: assistantJSON(model: "glm-5.4", input: 70, output: 30))
        let afterRevision2 = reader.summarySync()
        XCTAssertNil(afterRevision2.daily[dayKey]?["glm-5.3"])
        XCTAssertEqual(afterRevision2.daily[dayKey]?["glm-5.4"]?.messages, 2)
        XCTAssertEqual(afterRevision2.daily[dayKey]?["glm-5.4"]?.tokens, 340)
    }

    func testPrunesDeletedSessionsAndHandlesVacuumShrink() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "deveco.db")
        let database = try makeTestDB(at: dbURL, walMode: true)
        defer { sqlite3_close(database) }

        let now = Date()
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let dayKey = localDayString(for: now)

        insertRow(
            database,
            sessionID: "ses-1",
            created: nowMs - 3000,
            updated: 1000,
            json: assistantJSON(input: 100, output: 50)
        )
        insertRow(
            database,
            sessionID: "ses-2",
            created: nowMs - 2000,
            updated: 2000,
            json: assistantJSON(input: 300, output: 100)
        )
        let padding = "{\"role\":\"user\",\"blob\":\"" + String(repeating: "a", count: 200_000) + "\"}"
        insertRow(database, sessionID: "ses-2", created: nowMs - 1000, updated: 2500, json: padding)
        XCTAssertEqual(sqlite3_exec(database, "PRAGMA wal_checkpoint(TRUNCATE);", nil, nil, nil), SQLITE_OK)

        let reader = DevecoReader(dbURL: dbURL, cacheName: nil)
        let initial = reader.summarySync()
        XCTAssertEqual(initial.daily[dayKey]?["glm-5.3"]?.messages, 2)
        XCTAssertEqual(initial.daily[dayKey]?["glm-5.3"]?.tokens, 550)
        XCTAssertEqual(reader.fullRescanCount, 0)

        // Deleting ses-2 reduces row count and prunes vanished session
        XCTAssertEqual(
            sqlite3_exec(database, "DELETE FROM message WHERE session_id = 'ses-2';", nil, nil, nil),
            SQLITE_OK
        )
        let afterDelete = reader.summarySync()
        XCTAssertEqual(reader.fullRescanCount, 1)
        XCTAssertEqual(afterDelete.daily[dayKey]?["glm-5.3"]?.messages, 1)
        XCTAssertEqual(afterDelete.daily[dayKey]?["glm-5.3"]?.tokens, 150)

        // VACUUM + checkpoint shrinks deveco.db and triggers a full rebuild even with unchanged row count
        let dbPath = dbURL.path(percentEncoded: false)
        let sizeBeforeVacuum = try FileManager.default.attributesOfItem(atPath: dbPath)[.size] as? Int64 ?? 0
        XCTAssertEqual(sqlite3_exec(database, "VACUUM;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(database, "PRAGMA wal_checkpoint(TRUNCATE);", nil, nil, nil), SQLITE_OK)
        let sizeAfterVacuum = try FileManager.default.attributesOfItem(atPath: dbPath)[.size] as? Int64 ?? 0
        XCTAssertLessThan(sizeAfterVacuum, sizeBeforeVacuum)
        let afterVacuum = reader.summarySync()
        XCTAssertEqual(reader.fullRescanCount, 2)
        XCTAssertEqual(afterVacuum.daily[dayKey]?["glm-5.3"]?.messages, 1)
        XCTAssertEqual(afterVacuum.daily[dayKey]?["glm-5.3"]?.tokens, 150)
    }

    func testIncrementalSyncLatencyBenchmark() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "deveco.db")
        let database = try makeTestDB(at: dbURL, walMode: true)
        defer { sqlite3_close(database) }

        let indexSQL = """
        CREATE INDEX idx_message_updated ON message (time_updated);
        CREATE INDEX idx_message_session_updated ON message (session_id, time_updated);
        """
        XCTAssertEqual(sqlite3_exec(database, indexSQL, nil, nil, nil), SQLITE_OK)

        let now = Date()
        let baseMs = Int64(now.timeIntervalSince1970 * 1000) - 100_000
        let dayKey = localDayString(for: now)
        let sessionCount = 20
        let turnsPerSession = 60
        let expectedInitial = sessionCount * turnsPerSession
        let seq = populateMultiSessionDB(
            database,
            baseMs: baseMs,
            sessions: sessionCount,
            turnsPerSession: turnsPerSession
        )

        let reader = DevecoReader(dbURL: dbURL, cacheName: nil)
        let coldStart = CFAbsoluteTimeGetCurrent()
        let cold = reader.summarySync()
        let coldElapsed = CFAbsoluteTimeGetCurrent() - coldStart
        XCTAssertEqual(cold.daily[dayKey]?["glm-5.3"]?.messages, expectedInitial)
        XCTAssertEqual(reader.scannedRowCount, expectedInitial)

        // Append one turn to one session and verify O(delta) incremental scan
        insertRow(
            database,
            sessionID: "ses-0",
            created: baseMs + seq,
            updated: seq,
            json: assistantJSON(input: 20, output: 10)
        )
        let scannedBefore = reader.scannedRowCount
        let deltaStart = CFAbsoluteTimeGetCurrent()
        let delta = reader.summarySync()
        let deltaElapsed = CFAbsoluteTimeGetCurrent() - deltaStart

        XCTAssertEqual(delta.daily[dayKey]?["glm-5.3"]?.messages, expectedInitial + 1)
        XCTAssertEqual(delta.daily[dayKey]?["glm-5.3"]?.tokens, expectedInitial * 15 + 30)
        XCTAssertEqual(reader.fullRescanCount, 0)
        // Scans at most the new row + watermark boundary rows (3 vs 1,201 total)
        XCTAssertLessThanOrEqual(reader.scannedRowCount - scannedBefore, 3)

        // Idle refresh skips SQLite completely
        let opensBeforeIdle = reader.databaseOpenCount
        let idleStart = CFAbsoluteTimeGetCurrent()
        let idle = reader.summarySync()
        let idleElapsed = CFAbsoluteTimeGetCurrent() - idleStart
        XCTAssertEqual(idle.daily[dayKey]?["glm-5.3"]?.tokens, expectedInitial * 15 + 30)
        XCTAssertEqual(reader.databaseOpenCount, opensBeforeIdle)
        XCTAssertLessThan(deltaElapsed, coldElapsed)
        XCTAssertLessThan(idleElapsed, coldElapsed)
    }

    private func populateMultiSessionDB(
        _ database: OpaquePointer,
        baseMs: Int64,
        sessions: Int,
        turnsPerSession: Int
    ) -> Int64 {
        let payload = assistantJSON(input: 10, output: 5)
        XCTAssertEqual(sqlite3_exec(database, "BEGIN TRANSACTION;", nil, nil, nil), SQLITE_OK)
        var seq: Int64 = 1
        for sessionIdx in 0 ..< sessions {
            let sid = "ses-\(sessionIdx)"
            for _ in 0 ..< turnsPerSession {
                insertRow(database, sessionID: sid, created: baseMs + seq, updated: seq, json: payload)
                seq += 1
            }
        }
        XCTAssertEqual(sqlite3_exec(database, "COMMIT;", nil, nil, nil), SQLITE_OK)
        return seq
    }
}

private extension DevecoReaderTests {
    func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "DevecoReaderTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    func localDayString(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = Calendar.current.timeZone
        return formatter.string(from: date)
    }

    func makeTestDB(at url: URL, walMode: Bool = false) throws -> OpaquePointer {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path(percentEncoded: false), &handle), SQLITE_OK)
        guard let opened = handle else {
            throw NSError(domain: "DevecoReaderTests", code: 1)
        }
        if walMode {
            XCTAssertEqual(sqlite3_exec(opened, "PRAGMA journal_mode=WAL;", nil, nil, nil), SQLITE_OK)
            XCTAssertEqual(sqlite3_exec(opened, "PRAGMA wal_autocheckpoint=0;", nil, nil, nil), SQLITE_OK)
        }
        let createSQL = """
        CREATE TABLE message (
            session_id TEXT,
            time_created INTEGER,
            time_updated INTEGER,
            data TEXT
        );
        """
        XCTAssertEqual(sqlite3_exec(opened, createSQL, nil, nil, nil), SQLITE_OK)
        return opened
    }

    func insertRow(
        _ database: OpaquePointer,
        sessionID: String,
        created: Int64,
        updated: Int64,
        json: String
    ) {
        var stmt: OpaquePointer?
        let sql = "INSERT INTO message VALUES (?, ?, ?, ?)"
        XCTAssertEqual(sqlite3_prepare_v2(database, sql, -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, sessionID, -1, transient)
        sqlite3_bind_int64(stmt, 2, created)
        sqlite3_bind_int64(stmt, 3, updated)
        sqlite3_bind_text(stmt, 4, json, -1, transient)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
    }

    func updateRow(
        _ database: OpaquePointer,
        rowID: Int64,
        updated: Int64,
        json: String
    ) {
        var stmt: OpaquePointer?
        let sql = "UPDATE message SET time_updated = ?, data = ? WHERE rowid = ?"
        XCTAssertEqual(sqlite3_prepare_v2(database, sql, -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_int64(stmt, 1, updated)
        sqlite3_bind_text(stmt, 2, json, -1, transient)
        sqlite3_bind_int64(stmt, 3, rowID)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
    }

    func assistantJSON(
        model: String = "glm-5.3",
        input: Int,
        output: Int,
        cacheRead: Int = 0,
        cacheWrite: Int = 0,
        reasoning: Int = 0
    ) -> String {
        """
        {"role":"assistant","modelID":"\(model)","tokens":{"input":\(input),\
        "output":\(output),"cache":{"read":\(cacheRead),"write":\(cacheWrite)},\
        "reasoning":\(reasoning)}}
        """
    }
}
