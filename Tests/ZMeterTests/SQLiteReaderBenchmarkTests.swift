import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore

final class SQLiteReaderBenchmarkTests: XCTestCase {
    func testT3ReaderIdleLatencyBenchmark() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2-bench.sqlite")
        let database = try makeT3BenchDB(at: dbURL, turns: 1500)
        defer { sqlite3_close(database) }

        let reader = T3Reader(dbURL: dbURL, cacheName: nil)
        let coldStart = CFAbsoluteTimeGetCurrent()
        let cold = reader.summarySync()
        let coldElapsed = CFAbsoluteTimeGetCurrent() - coldStart
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertFalse(cold.daily.isEmpty)

        let idleStart = CFAbsoluteTimeGetCurrent()
        let idle = reader.summarySync()
        let idleElapsed = CFAbsoluteTimeGetCurrent() - idleStart
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertEqual(idle.daily, cold.daily)
        XCTAssertLessThan(idleElapsed, coldElapsed)
    }

    func testOpenChamberReaderIdleLatencyBenchmark() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "opencode-bench.db")
        let database = try openSQLite(at: dbURL)
        defer { sqlite3_close(database) }

        execSQL(database, "CREATE TABLE session_v2 (model TEXT, time_updated INTEGER);")
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        execSQL(database, "BEGIN TRANSACTION;")
        for index in 0 ..< 2000 {
            var stmt: OpaquePointer?
            XCTAssertEqual(
                sqlite3_prepare_v2(database, "INSERT INTO session_v2 VALUES (?, ?)", -1, &stmt, nil),
                SQLITE_OK
            )
            defer { sqlite3_finalize(stmt) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, #"{"id":"model-\#(index % 5)"}"#, -1, transient)
            sqlite3_bind_int64(stmt, 2, nowMs - Int64(index * 10))
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }
        execSQL(database, "COMMIT;")

        let reader = OpenChamberReader(dbURL: dbURL)
        let coldStart = CFAbsoluteTimeGetCurrent()
        let cold = reader.summarySync()
        let coldElapsed = CFAbsoluteTimeGetCurrent() - coldStart
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertFalse(cold.hosted.isEmpty)

        let idleStart = CFAbsoluteTimeGetCurrent()
        let idle = reader.summarySync()
        let idleElapsed = CFAbsoluteTimeGetCurrent() - idleStart
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertEqual(idle.hosted.map(\.model), cold.hosted.map(\.model))
        XCTAssertLessThan(idleElapsed, coldElapsed)
    }

    func testAntigravityReaderIdleLatencyBenchmark() throws {
        let root = try makeTempDir()
        let brain = root.appending(component: "brain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: brain, withIntermediateDirectories: true)
        let dbURL = root.appending(component: "conversation_summaries.db")
        let database = try openSQLite(at: dbURL)
        defer { sqlite3_close(database) }

        execSQL(database, """
        CREATE TABLE conversation_summaries (
            status TEXT, not_fully_idle INTEGER, last_modified_time TEXT
        );
        """)
        let now = Date()
        let stale = utcISOString(for: now.addingTimeInterval(-3600))
        let fresh = utcISOString(for: now.addingTimeInterval(-10))
        execSQL(database, "BEGIN TRANSACTION;")
        for _ in 0 ..< 2000 {
            execBound(
                database,
                "INSERT INTO conversation_summaries VALUES ('CASCADE_RUN_STATUS_IDLE', 0, ?)",
                [stale]
            )
        }
        execBound(
            database,
            "INSERT INTO conversation_summaries VALUES ('CASCADE_RUN_STATUS_RUNNING', 1, ?)",
            [fresh]
        )
        execSQL(database, "COMMIT;")

        let reader = AntigravityReader(
            brainRoot: brain,
            manifestURL: root.appending(component: "manifest.json"),
            summariesDBURL: dbURL,
            cacheName: nil
        )
        let coldStart = CFAbsoluteTimeGetCurrent()
        let cold = reader.summarySync()
        let coldElapsed = CFAbsoluteTimeGetCurrent() - coldStart
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertNotNil(cold.lastWrite)

        let idleStart = CFAbsoluteTimeGetCurrent()
        let idle = reader.summarySync()
        let idleElapsed = CFAbsoluteTimeGetCurrent() - idleStart
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertNotNil(idle.lastWrite)
        XCTAssertLessThan(idleElapsed, coldElapsed)
    }
}

private extension SQLiteReaderBenchmarkTests {
    func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "SQLiteBenchTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func openSQLite(at url: URL) throws -> OpaquePointer {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path(percentEncoded: false), &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        execSQL(database, "PRAGMA journal_mode=WAL;")
        execSQL(database, "PRAGMA wal_autocheckpoint=0;")
        return database
    }

    func execSQL(_ database: OpaquePointer, _ sql: String) {
        XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK)
    }

    func execBound(_ database: OpaquePointer, _ sql: String, _ params: [String]) {
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(database, sql, -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, val) in params.enumerated() {
            sqlite3_bind_text(stmt, Int32(index + 1), val, -1, transient)
        }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
    }

    func utcISOString(for date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    func makeT3BenchDB(at url: URL, turns: Int) throws -> OpaquePointer {
        let database = try openSQLite(at: url)
        execSQL(database, """
        CREATE TABLE orchestration_v2_projection_provider_sessions (
            provider_session_id TEXT, provider TEXT, updated_at TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT, provider_session_id TEXT, provider TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_turns (
            provider_thread_id TEXT, started_at TEXT, completed_at TEXT, payload_json TEXT
        );
        """)
        let stamp = utcISOString(for: Date().addingTimeInterval(-30))
        execSQL(database, "BEGIN TRANSACTION;")
        execBound(
            database,
            "INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)",
            ["ps-0", "antigravity", stamp, #"{"model":"gemini-4-neon"}"#]
        )
        execBound(
            database,
            "INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)",
            ["pt-0", "ps-0", "antigravity"]
        )
        let payload = #"{"turnTokenUsage":{"inputTokens":10,"outputTokens":5}}"#
        for _ in 0 ..< turns {
            execBound(
                database,
                "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
                ["pt-0", stamp, stamp, payload]
            )
        }
        execSQL(database, "COMMIT;")
        return database
    }
}
