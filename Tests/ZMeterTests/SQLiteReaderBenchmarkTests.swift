import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore

final class SQLiteReaderBenchmarkTests: XCTestCase {
    func testT3ReaderIdleLatencyBenchmark() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2-bench.sqlite")
        let now = Date(timeIntervalSince1970: 1_797_768_000)
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let database = try makeT3BenchDB(at: dbURL, turns: 1500, referenceDate: now)
        defer { sqlite3_close(database) }

        let reader = T3Reader(dbURL: dbURL, cacheName: nil)
        reader.nowProvider = { now }
        reader.timeZoneProvider = { utc }
        let cold = reader.summarySync()
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertFalse(cold.daily.isEmpty)

        measure {
            for _ in 0 ..< 20 {
                let idle = reader.summarySync()
                XCTAssertEqual(idle.daily, cold.daily)
            }
        }
        XCTAssertEqual(reader.databaseOpenCount, 1)
    }

    func testT3ReaderActiveRefreshBenchmark() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2-active-bench.sqlite")
        let now = Date(timeIntervalSince1970: 1_797_768_000)
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let database = try makeT3BenchDB(at: dbURL, turns: 5000, referenceDate: now)
        defer { sqlite3_close(database) }

        let stale = utcISOString(for: now.addingTimeInterval(-3600))
        let fresh = utcISOString(for: now.addingTimeInterval(-10))
        for (index, provider) in ["qwen-code", "glm-acp-agent", "qoder"].enumerated() {
            execBound(
                database,
                "INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)",
                ["ps-stale-\(index)", provider, stale, #"{"model":"model-\#(index)"}"#]
            )
            execBound(
                database,
                "INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)",
                ["pt-stale-\(index)", "ps-stale-\(index)", provider]
            )
            execBound(
                database,
                "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
                ["pt-stale-\(index)", fresh, fresh, #"{"turnTokenUsage":{"inputTokens":10,"outputTokens":5}}"#]
            )
        }

        let reader = T3Reader(dbURL: dbURL, cacheName: nil)
        reader.nowProvider = { now }
        reader.timeZoneProvider = { utc }
        _ = reader.summarySync()
        XCTAssertEqual(reader.hostedFallbackQueryCount, 1)

        let payload = #"{"turnTokenUsage":{"inputTokens":10,"outputTokens":5}}"#
        measure {
            for _ in 0 ..< 5 {
                execBound(
                    database,
                    "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
                    ["pt-0", fresh, fresh, payload]
                )
                let active = reader.summarySync()
                XCTAssertFalse(active.hosted.isEmpty)
            }
        }
        XCTAssertGreaterThan(reader.dailyRecomputeCount, 1)
    }

    func testT3SessionIndexColdStartAndActiveRefreshBenchmark() throws {
        let dir = try makeTempDir()
        let cacheDir = dir.appending(component: "cache", directoryHint: .isDirectory)
        let dbURL = dir.appending(component: "statev2-session-bench.sqlite")
        let now = Date(timeIntervalSince1970: 1_797_768_000)
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let database = try makeT3BenchDB(at: dbURL, turns: 5000, referenceDate: now)
        defer { sqlite3_close(database) }

        let reader = T3Reader(dbURL: dbURL, cacheName: nil)
        let warmScanner = makeT3SessionScanner(reader: reader, cacheDir: cacheDir, now: now, timeZone: utc)
        let baseline = warmScanner.scanSync(forceFullScan: true)
        XCTAssertEqual(baseline.first?.turnCount, 5000)
        XCTAssertEqual(warmScanner.lastT3Metrics.turnRowsScanned, 5000)

        let coldStartScanner = makeT3SessionScanner(reader: reader, cacheDir: cacheDir, now: now, timeZone: utc)
        let cached = coldStartScanner.scanSync()
        XCTAssertEqual(coldStartScanner.lastScanStats.sqliteOpened, 0)
        XCTAssertGreaterThanOrEqual(coldStartScanner.lastScanStats.cacheHits, 1)
        XCTAssertEqual(cached, baseline)

        let fresh = utcISOString(for: now.addingTimeInterval(-5))
        let payload = #"{"turnTokenUsage":{"inputTokens":25,"outputTokens":10}}"#
        measure {
            for _ in 0 ..< 5 {
                execBound(
                    database,
                    "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
                    ["pt-0", fresh, fresh, payload]
                )
                let updated = coldStartScanner.scanSync()
                XCTAssertEqual(coldStartScanner.lastT3Metrics.turnRowsScanned, 1)
                XCTAssertFalse(coldStartScanner.lastT3Metrics.didFullRebuild)
                XCTAssertFalse(updated.isEmpty)
            }
        }
    }

    func testOpenChamberReaderIdleLatencyBenchmark() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "opencode-bench.db")
        let database = try openSQLite(at: dbURL)
        defer { sqlite3_close(database) }

        execSQL(database, "CREATE TABLE session_v2 (model TEXT, time_updated INTEGER);")
        let nowMs: Int64 = 1_797_768_000_000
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
        let cold = reader.summarySync()
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertFalse(cold.hosted.isEmpty)

        measure {
            for _ in 0 ..< 20 {
                let idle = reader.summarySync()
                XCTAssertEqual(idle.hosted.map(\.model), cold.hosted.map(\.model))
            }
        }
        XCTAssertEqual(reader.databaseOpenCount, 1)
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
        let now = Date(timeIntervalSince1970: 1_797_768_000)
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
        reader.nowProvider = { now }
        let cold = reader.summarySync()
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertNotNil(cold.lastWrite)

        measure {
            for _ in 0 ..< 20 {
                let idle = reader.summarySync()
                XCTAssertNotNil(idle.lastWrite)
            }
        }
        XCTAssertEqual(reader.databaseOpenCount, 1)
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

    func makeT3SessionScanner(
        reader: T3Reader,
        cacheDir: URL,
        now: Date,
        timeZone: TimeZone
    ) -> SessionIndexScanner {
        let scanner = SessionIndexScanner(
            claudeRoots: [],
            ompRoots: [],
            codexRoots: [],
            t3Reader: reader,
            cacheName: "t3-bench-sessions.json",
            cacheDir: cacheDir,
            coldThrottleInterval: 300
        )
        scanner.nowProvider = { now }
        scanner.timeZoneProvider = { timeZone }
        return scanner
    }

    func makeT3BenchDB(at url: URL, turns: Int, referenceDate: Date) throws -> OpaquePointer {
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
        let stamp = utcISOString(for: referenceDate.addingTimeInterval(-30))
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
