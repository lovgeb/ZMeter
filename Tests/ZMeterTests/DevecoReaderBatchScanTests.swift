import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore

final class DevecoReaderBatchScanTests: XCTestCase {
    func testColdStartAndMultiSessionIncrementalSyncUseTwoQueries() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "deveco-unindexed.db")
        let database = try makeUnindexedDB(at: dbURL)
        defer { sqlite3_close(database) }

        let now = Date()
        let baseMs = Int64(now.timeIntervalSince1970 * 1000) - 100_000
        let dayKey = localDayString(for: now)
        let sessionCount = 50
        let turnsPerSession = 4
        let initialMessages = sessionCount * turnsPerSession
        let nextSeq = populateSessions(database, baseMs: baseMs, sessions: sessionCount, turns: turnsPerSession)
        insertNullSessionAndLargeUserRow(database, baseMs: baseMs, seq: nextSeq)

        let reader = DevecoReader(dbURL: dbURL, cacheName: nil)
        let cold = reader.summarySync()
        XCTAssertEqual(reader.queryCount, 2)
        XCTAssertEqual(reader.fullRescanCount, 0)
        XCTAssertEqual(cold.daily[dayKey]?["glm-5.3"]?.messages, initialMessages)
        XCTAssertEqual(cold.daily[dayKey]?["glm-5.3"]?.tokens, initialMessages * 15)

        let queriesBeforeDelta = reader.queryCount
        let deltaTimestamp = nextSeq + 10
        for sessionIdx in 0 ..< 5 {
            insertRow(
                database,
                sessionID: "ses-\(sessionIdx)",
                created: baseMs + deltaTimestamp + Int64(sessionIdx),
                updated: deltaTimestamp,
                json: assistantJSON(input: 30, output: 10)
            )
        }
        let incremental = reader.summarySync()
        XCTAssertEqual(reader.queryCount - queriesBeforeDelta, 2)
        XCTAssertEqual(reader.fullRescanCount, 0)
        XCTAssertEqual(incremental.daily[dayKey]?["glm-5.3"]?.messages, initialMessages + 5)
        XCTAssertEqual(incremental.daily[dayKey]?["glm-5.3"]?.tokens, initialMessages * 15 + 200)
    }

    func testFullRebuildOnDeletionUsesTwoQueries() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "deveco-rebuild.db")
        let database = try makeUnindexedDB(at: dbURL)
        defer { sqlite3_close(database) }

        let now = Date()
        let baseMs = Int64(now.timeIntervalSince1970 * 1000) - 100_000
        let dayKey = localDayString(for: now)
        let sessionCount = 30
        let turnsPerSession = 3
        _ = populateSessions(database, baseMs: baseMs, sessions: sessionCount, turns: turnsPerSession)

        let reader = DevecoReader(dbURL: dbURL, cacheName: nil)
        let initial = reader.summarySync()
        XCTAssertEqual(reader.queryCount, 2)
        XCTAssertEqual(initial.daily[dayKey]?["glm-5.3"]?.messages, sessionCount * turnsPerSession)

        let queriesBeforeRebuild = reader.queryCount
        XCTAssertEqual(
            sqlite3_exec(database, "DELETE FROM message WHERE session_id = 'ses-0';", nil, nil, nil),
            SQLITE_OK
        )
        let rebuilt = reader.summarySync()
        XCTAssertEqual(reader.queryCount - queriesBeforeRebuild, 2)
        XCTAssertEqual(reader.fullRescanCount, 1)
        let expectedMessages = (sessionCount - 1) * turnsPerSession
        XCTAssertEqual(rebuilt.daily[dayKey]?["glm-5.3"]?.messages, expectedMessages)
        XCTAssertEqual(rebuilt.daily[dayKey]?["glm-5.3"]?.tokens, expectedMessages * 15)
    }
}

private extension DevecoReaderBatchScanTests {
    func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "DevecoBatchScanTests-\(UUID().uuidString)", directoryHint: .isDirectory)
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

    func makeUnindexedDB(at url: URL) throws -> OpaquePointer {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path(percentEncoded: false), &handle), SQLITE_OK)
        let opened = try XCTUnwrap(handle)
        XCTAssertEqual(sqlite3_exec(opened, "PRAGMA journal_mode=WAL;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(opened, "PRAGMA wal_autocheckpoint=0;", nil, nil, nil), SQLITE_OK)
        let schema = "CREATE TABLE message (session_id TEXT, time_created INTEGER, time_updated INTEGER, data TEXT);"
        XCTAssertEqual(sqlite3_exec(opened, schema, nil, nil, nil), SQLITE_OK)
        return opened
    }

    func populateSessions(
        _ database: OpaquePointer,
        baseMs: Int64,
        sessions: Int,
        turns: Int
    ) -> Int64 {
        let payload = assistantJSON(input: 10, output: 5)
        XCTAssertEqual(sqlite3_exec(database, "BEGIN TRANSACTION;", nil, nil, nil), SQLITE_OK)
        var seq: Int64 = 1
        for sessionIdx in 0 ..< sessions {
            let sid = "ses-\(sessionIdx)"
            for _ in 0 ..< turns {
                insertRow(database, sessionID: sid, created: baseMs + seq, updated: seq, json: payload)
                seq += 1
            }
        }
        XCTAssertEqual(sqlite3_exec(database, "COMMIT;", nil, nil, nil), SQLITE_OK)
        return seq
    }

    func insertNullSessionAndLargeUserRow(_ database: OpaquePointer, baseMs: Int64, seq: Int64) {
        let nullInsert = "INSERT INTO message VALUES (NULL, ?, ?, ?)"
        var nullStmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(database, nullInsert, -1, &nullStmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(nullStmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_int64(nullStmt, 1, baseMs + seq)
        sqlite3_bind_int64(nullStmt, 2, seq)
        sqlite3_bind_text(nullStmt, 3, assistantJSON(input: 999, output: 1), -1, transient)
        XCTAssertEqual(sqlite3_step(nullStmt), SQLITE_DONE)

        let largeUserJSON = "{\"role\":\"user\",\"diff\":\"" + String(repeating: "z", count: 50000) + "\"}"
        insertRow(database, sessionID: "ses-0", created: baseMs + seq + 1, updated: seq + 1, json: largeUserJSON)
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

    func assistantJSON(input: Int, output: Int) -> String {
        """
        {"role":"assistant","modelID":"glm-5.3","tokens":{"input":\(input),\
        "output":\(output),"cache":{"read":0,"write":0},"reasoning":0}}
        """
    }
}
