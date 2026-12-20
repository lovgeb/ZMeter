import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore

final class SQLiteFileSignatureGatingTests: XCTestCase {
    // MARK: - ReadOnlySQLite.fileSignature(at:)

    func testFileSignatureCapturesDBAndWALMetadata() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "sig.db")
        let dbPath = dbURL.path(percentEncoded: false)
        XCTAssertNil(ReadOnlySQLite.fileSignature(at: dbPath))

        let database = try openSQLite(at: dbURL, walMode: true)
        defer { sqlite3_close(database) }
        execSQL(database, "CREATE TABLE items (id INTEGER PRIMARY KEY, val TEXT);")
        execSQL(database, "INSERT INTO items VALUES (1, 'one');")

        let first = try XCTUnwrap(ReadOnlySQLite.fileSignature(at: dbPath))
        XCTAssertGreaterThan(first.dbSize, 0)
        XCTAssertNotNil(first.walMtime)
        XCTAssertGreaterThan(first.walSize ?? 0, 0)

        let identical = try XCTUnwrap(ReadOnlySQLite.fileSignature(at: dbPath))
        XCTAssertEqual(first, identical)

        // WAL-only write with autocheckpoint disabled updates -wal signature
        execSQL(database, "INSERT INTO items VALUES (2, 'two');")
        let afterWAL = try XCTUnwrap(ReadOnlySQLite.fileSignature(at: dbPath))
        XCTAssertNotEqual(first, afterWAL)
    }

    // MARK: - T3Reader

    func testT3ReaderIdleStatSkipWALAndDiskCacheReload() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2.sqlite")
        let cacheName = makeCacheName("t3-wal")
        let database = try makeT3DB(at: dbURL, walMode: true)
        defer { sqlite3_close(database) }

        let now = Date()
        let stamp = utcISOString(for: now.addingTimeInterval(-30))
        let dayKey = localDayString(for: now)
        insertT3SeedTurn(database, stamp: stamp, input: 100, output: 50)

        let reader = T3Reader(dbURL: dbURL, cacheName: cacheName)
        let first = reader.summarySync(now: now)
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertEqual(first.hosted.map(\.agentID), ["antigravity"])
        XCTAssertEqual(first.daily[dayKey]?["gemini-4-neon"]?.tokens, 150)

        // Consecutive idle refresh skips SQLite
        let idle = reader.summarySync(now: now.addingTimeInterval(30))
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertEqual(idle.hosted.map(\.agentID), ["antigravity"])
        XCTAssertEqual(idle.daily[dayKey]?["gemini-4-neon"]?.tokens, 150)

        // Cold-start reader reusing persisted disk cache skips SQLite
        let reloaded = T3Reader(dbURL: dbURL, cacheName: cacheName)
        let cached = reloaded.summarySync(now: now.addingTimeInterval(45))
        XCTAssertEqual(reloaded.databaseOpenCount, 0)
        XCTAssertEqual(cached.hosted.map(\.agentID), ["antigravity"])
        XCTAssertEqual(cached.daily[dayKey]?["gemini-4-neon"]?.tokens, 150)

        // WAL-only write invalidates signature and triggers reopen
        XCTAssertTrue(FileManager.default.fileExists(atPath: dbURL.path(percentEncoded: false) + "-wal"))
        let laterStamp = utcISOString(for: now.addingTimeInterval(-10))
        insertT3TurnOnly(database, threadID: "pt-1", stamp: laterStamp, input: 60, output: 40)

        let afterWAL = reader.summarySync(now: now.addingTimeInterval(60))
        XCTAssertEqual(reader.databaseOpenCount, 2)
        XCTAssertEqual(afterWAL.daily[dayKey]?["gemini-4-neon"]?.tokens, 250)
    }

    func testT3ReaderLegacyCacheMigratesCleanly() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2-legacy.sqlite")
        let cacheName = makeCacheName("t3-legacy")
        let database = try makeT3DB(at: dbURL, walMode: false)
        defer { sqlite3_close(database) }

        let now = Date()
        let stamp = utcISOString(for: now.addingTimeInterval(-30))
        let dayKey = localDayString(for: now)
        insertT3SeedTurn(database, stamp: stamp, input: 100, output: 50)

        // Write a pre-signature t3-v2.json without fileSignature or hosted fields
        let legacyJSON = """
        {
          "count": 1,
          "maxWatermark": "\(stamp)",
          "completedCount": 1,
          "finalizedUpToRowID": 1,
          "pendingRowIDs": [],
          "finalizedDaily": {"\(dayKey)": {"gemini-4-neon": {"messages": 1, "input": 100, "output": 50,
            "cacheRead": 0, "cacheWrite": 0, "reasoning": 0}}},
          "daily": {"\(dayKey)": {"gemini-4-neon": {"messages": 1, "input": 100, "output": 50,
            "cacheRead": 0, "cacheWrite": 0, "reasoning": 0}}},
          "timeZoneID": "\(Calendar.current.timeZone.identifier)"
        }
        """
        let cacheURL = ReaderDiskCache.cacheDir.appending(component: cacheName)
        try FileManager.default.createDirectory(
            at: ReaderDiskCache.cacheDir,
            withIntermediateDirectories: true
        )
        try Data(legacyJSON.utf8).write(to: cacheURL, options: .atomic)

        let reader = T3Reader(dbURL: dbURL, cacheName: cacheName)
        let migrated = reader.summarySync(now: now)
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertEqual(migrated.daily[dayKey]?["gemini-4-neon"]?.tokens, 150)

        // Subsequent cold start skips SQLite using the migrated disk cache
        let reloaded = T3Reader(dbURL: dbURL, cacheName: cacheName)
        let cached = reloaded.summarySync(now: now.addingTimeInterval(15))
        XCTAssertEqual(reloaded.databaseOpenCount, 0)
        XCTAssertEqual(cached.daily[dayKey]?["gemini-4-neon"]?.tokens, 150)
    }

    func testT3ReaderTimeZoneInvalidationAndActiveWindowExpiration() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2.sqlite")
        let database = try makeT3DB(at: dbURL, walMode: true)
        defer { sqlite3_close(database) }

        // 2026-12-20 01:30:00 UTC is 2026-12-20 in UTC and 2026-12-19 in UTC-5
        let base = Date(timeIntervalSince1970: 1_797_730_200)
        let stamp = utcISOString(for: base.addingTimeInterval(-60))
        insertT3SeedTurn(database, stamp: stamp, input: 200, output: 50)

        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let minusFive = try XCTUnwrap(TimeZone(secondsFromGMT: -5 * 3600))

        let reader = T3Reader(dbURL: dbURL, cacheName: nil)
        let inUTC = reader.summarySync(now: base, timeZone: utc)
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertEqual(inUTC.hosted.count, 1)
        XCTAssertEqual(inUTC.daily["2026-12-20"]?["gemini-4-neon"]?.tokens, 250)

        // Active session expires in memory after 15 minutes without reopening SQLite
        let expired = reader.summarySync(now: base.addingTimeInterval(T3Reader.activeWindow + 1), timeZone: utc)
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertTrue(expired.hosted.isEmpty)
        XCTAssertEqual(expired.daily["2026-12-20"]?["gemini-4-neon"]?.tokens, 250)

        // Changing time zone bypasses idle cache and re-buckets daily totals
        let inMinusFive = reader.summarySync(now: base, timeZone: minusFive)
        XCTAssertEqual(reader.databaseOpenCount, 2)
        XCTAssertEqual(inMinusFive.daily["2026-12-19"]?["gemini-4-neon"]?.tokens, 250)
        XCTAssertNil(inMinusFive.daily["2026-12-20"])
    }

    func testT3ReaderDeleteClearsStateAndFailedReadDoesNotCacheSignature() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2.sqlite")
        let cacheName = makeCacheName("t3-delete")
        let database = try makeT3DB(at: dbURL, walMode: false)

        let now = Date()
        let stamp = utcISOString(for: now.addingTimeInterval(-20))
        insertT3SeedTurn(database, stamp: stamp, input: 100, output: 20)
        sqlite3_close(database)

        let reader = T3Reader(dbURL: dbURL, cacheName: cacheName)
        let initial = reader.summarySync(now: now)
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertFalse(initial.daily.isEmpty)

        // Corrupt database: failed read must not cache the corrupt file's signature
        try Data("corrupt-sqlite".utf8).write(to: dbURL, options: .atomic)
        let failed1 = reader.summarySync(now: now)
        XCTAssertEqual(reader.databaseOpenCount, 2)
        XCTAssertTrue(failed1.hosted.isEmpty)
        XCTAssertFalse(failed1.daily.isEmpty)

        let failed2 = reader.summarySync(now: now)
        XCTAssertEqual(reader.databaseOpenCount, 3)
        XCTAssertTrue(failed2.hosted.isEmpty)

        // Deleting database clears cached state and returns empty summary
        try FileManager.default.removeItem(at: dbURL)
        let deleted = reader.summarySync(now: now)
        XCTAssertEqual(reader.databaseOpenCount, 3)
        XCTAssertTrue(deleted.hosted.isEmpty)
        XCTAssertTrue(deleted.daily.isEmpty)
    }

    func testT3ReaderIdleLatencyBenchmark() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2-bench.sqlite")
        let database = try makeT3DB(at: dbURL, walMode: true)
        defer { sqlite3_close(database) }

        let now = Date()
        let stamp = utcISOString(for: now.addingTimeInterval(-30))
        execSQL(database, "BEGIN TRANSACTION;")
        insertT3SeedTurn(database, stamp: stamp, input: 10, output: 5)
        for _ in 0 ..< 1500 {
            insertT3TurnOnly(database, threadID: "pt-1", stamp: stamp, input: 10, output: 5)
        }
        execSQL(database, "COMMIT;")

        let reader = T3Reader(dbURL: dbURL, cacheName: nil)
        let coldStart = CFAbsoluteTimeGetCurrent()
        let cold = reader.summarySync(now: now)
        let coldElapsed = CFAbsoluteTimeGetCurrent() - coldStart
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertFalse(cold.daily.isEmpty)

        let idleStart = CFAbsoluteTimeGetCurrent()
        let idle = reader.summarySync(now: now.addingTimeInterval(5))
        let idleElapsed = CFAbsoluteTimeGetCurrent() - idleStart
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertEqual(idle.daily, cold.daily)
        XCTAssertLessThan(idleElapsed, coldElapsed)
    }

    // MARK: - OpenChamberReader

    func testOpenChamberReaderIdleSkipWALDeleteAndFailureRetry() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "opencode.db")
        let database = try makeOpenChamberDB(at: dbURL, walMode: true)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        insertOpenChamberRow(database, model: "glm-5.3", updatedMs: nowMs)

        let reader = OpenChamberReader(dbURL: dbURL)
        let first = reader.summarySync()
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertEqual(first.hosted.map(\.model), ["glm-5.3"])

        // Consecutive idle refresh skips SQLite
        let idle = reader.summarySync()
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertEqual(idle.hosted.map(\.model), ["glm-5.3"])

        // WAL-only write invalidates signature and reopens SQLite
        XCTAssertTrue(FileManager.default.fileExists(atPath: dbURL.path(percentEncoded: false) + "-wal"))
        insertOpenChamberRow(database, model: "kimi-k3", updatedMs: nowMs + 1000)
        let afterWAL = reader.summarySync()
        XCTAssertEqual(reader.databaseOpenCount, 2)
        XCTAssertEqual(afterWAL.hosted.map(\.model), ["kimi-k3", "glm-5.3"])
        sqlite3_close(database)

        // Deleting database clears cached state
        try FileManager.default.removeItem(at: dbURL)
        let afterDelete = reader.summarySync()
        XCTAssertEqual(reader.databaseOpenCount, 2)
        XCTAssertTrue(afterDelete.hosted.isEmpty)

        // Failed SQLite read does not cache signature and retries
        try Data("not-a-sqlite-db".utf8).write(to: dbURL, options: .atomic)
        XCTAssertTrue(reader.summarySync().hosted.isEmpty)
        XCTAssertEqual(reader.databaseOpenCount, 3)
        XCTAssertTrue(reader.summarySync().hosted.isEmpty)
        XCTAssertEqual(reader.databaseOpenCount, 4)
    }

    func testOpenChamberReaderIdleLatencyBenchmark() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "opencode-bench.db")
        let database = try makeOpenChamberDB(at: dbURL, walMode: true)
        defer { sqlite3_close(database) }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        execSQL(database, "BEGIN TRANSACTION;")
        for index in 0 ..< 2000 {
            insertOpenChamberRow(database, model: "model-\(index % 5)", updatedMs: nowMs - Int64(index * 10))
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

    // MARK: - AntigravityReader

    func testAntigravityReaderIdleSkipWALExpirationDeleteAndFailureRetry() throws {
        let root = try makeTempDir()
        let brain = root.appending(component: "brain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: brain, withIntermediateDirectories: true)
        let manifestURL = root.appending(component: "manifest.json")
        let dbURL = root.appending(component: "conversation_summaries.db")

        let database = try makeAntigravitySummariesDB(at: dbURL, walMode: true)
        let now = Date()
        insertAntigravitySummaryRow(
            database,
            status: "CASCADE_RUN_STATUS_IDLE",
            notFullyIdle: 0,
            modified: utcISOString(for: now)
        )

        let reader = AntigravityReader(
            brainRoot: brain,
            manifestURL: manifestURL,
            summariesDBURL: dbURL,
            cacheName: nil
        )
        XCTAssertNil(reader.summarySync(now: now).lastWrite)
        XCTAssertEqual(reader.databaseOpenCount, 1)

        // Idle refresh skips SQLite
        XCTAssertNil(reader.summarySync(now: now.addingTimeInterval(30)).lastWrite)
        XCTAssertEqual(reader.databaseOpenCount, 1)

        // WAL-only write with running session invalidates signature and reopens SQLite
        XCTAssertTrue(FileManager.default.fileExists(atPath: dbURL.path(percentEncoded: false) + "-wal"))
        insertAntigravitySummaryRow(
            database,
            status: "CASCADE_RUN_STATUS_RUNNING",
            notFullyIdle: 1,
            modified: utcISOString(for: now)
        )
        XCTAssertNotNil(reader.summarySync(now: now.addingTimeInterval(60)).lastWrite)
        XCTAssertEqual(reader.databaseOpenCount, 2)

        // Session expires in memory after 15 minutes without reopening SQLite
        let expiredNow = now.addingTimeInterval(AntigravityReader.activeWindow + 5)
        XCTAssertNil(reader.summarySync(now: expiredNow).lastWrite)
        XCTAssertEqual(reader.databaseOpenCount, 2)
        sqlite3_close(database)

        // Deleting database clears cached state
        try FileManager.default.removeItem(at: dbURL)
        XCTAssertNil(reader.summarySync(now: now).lastWrite)
        XCTAssertEqual(reader.databaseOpenCount, 2)

        // Failed SQLite read does not cache signature and retries
        try Data("not-a-sqlite-db".utf8).write(to: dbURL, options: .atomic)
        XCTAssertNil(reader.summarySync(now: now).lastWrite)
        XCTAssertEqual(reader.databaseOpenCount, 3)
        XCTAssertNil(reader.summarySync(now: now).lastWrite)
        XCTAssertEqual(reader.databaseOpenCount, 4)
    }

    func testAntigravityReaderIdleLatencyBenchmark() throws {
        let root = try makeTempDir()
        let brain = root.appending(component: "brain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: brain, withIntermediateDirectories: true)
        let manifestURL = root.appending(component: "manifest.json")
        let dbURL = root.appending(component: "conversation_summaries.db")

        let database = try makeAntigravitySummariesDB(at: dbURL, walMode: true)
        defer { sqlite3_close(database) }
        let now = Date()
        let stale = utcISOString(for: now.addingTimeInterval(-3600))
        let fresh = utcISOString(for: now.addingTimeInterval(-10))
        execSQL(database, "BEGIN TRANSACTION;")
        for _ in 0 ..< 2000 {
            insertAntigravitySummaryRow(database, status: "CASCADE_RUN_STATUS_IDLE", notFullyIdle: 0, modified: stale)
        }
        insertAntigravitySummaryRow(database, status: "CASCADE_RUN_STATUS_RUNNING", notFullyIdle: 1, modified: fresh)
        execSQL(database, "COMMIT;")

        let reader = AntigravityReader(
            brainRoot: brain,
            manifestURL: manifestURL,
            summariesDBURL: dbURL,
            cacheName: nil
        )
        let coldStart = CFAbsoluteTimeGetCurrent()
        let cold = reader.summarySync(now: now)
        let coldElapsed = CFAbsoluteTimeGetCurrent() - coldStart
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertNotNil(cold.lastWrite)

        let idleStart = CFAbsoluteTimeGetCurrent()
        let idle = reader.summarySync(now: now.addingTimeInterval(5))
        let idleElapsed = CFAbsoluteTimeGetCurrent() - idleStart
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertNotNil(idle.lastWrite)
        XCTAssertLessThan(idleElapsed, coldElapsed)
    }
}

// MARK: - Helpers

private extension SQLiteFileSignatureGatingTests {
    func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "SQLiteSigTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func makeCacheName(_ prefix: String) -> String {
        let name = "test-\(prefix)-\(UUID().uuidString).json"
        addTeardownBlock {
            try? FileManager.default.removeItem(at: ReaderDiskCache.cacheDir.appending(component: name))
        }
        return name
    }

    func openSQLite(at url: URL, walMode: Bool) throws -> OpaquePointer {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path(percentEncoded: false), &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        if walMode {
            execSQL(database, "PRAGMA journal_mode=WAL;")
            execSQL(database, "PRAGMA wal_autocheckpoint=0;")
        }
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

    func makeT3DB(at url: URL, walMode: Bool) throws -> OpaquePointer {
        let database = try openSQLite(at: url, walMode: walMode)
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
        return database
    }

    func insertT3SeedTurn(_ database: OpaquePointer, stamp: String, input: Int, output: Int) {
        execBound(
            database,
            "INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)",
            ["ps-1", "antigravity", stamp, #"{"model":"gemini-4-neon"}"#]
        )
        execBound(
            database,
            "INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)",
            ["pt-1", "ps-1", "antigravity"]
        )
        insertT3TurnOnly(database, threadID: "pt-1", stamp: stamp, input: input, output: output)
    }

    func insertT3TurnOnly(_ database: OpaquePointer, threadID: String, stamp: String, input: Int, output: Int) {
        let payload = #"{"turnTokenUsage":{"inputTokens":\#(input),"outputTokens":\#(output)}}"#
        execBound(
            database,
            "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
            [threadID, stamp, stamp, payload]
        )
    }

    func makeOpenChamberDB(at url: URL, walMode: Bool) throws -> OpaquePointer {
        let database = try openSQLite(at: url, walMode: walMode)
        execSQL(database, "CREATE TABLE session_v2 (model TEXT, time_updated INTEGER);")
        return database
    }

    func insertOpenChamberRow(_ database: OpaquePointer, model: String, updatedMs: Int64) {
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(database, "INSERT INTO session_v2 VALUES (?, ?)", -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, #"{"id":"\#(model)"}"#, -1, transient)
        sqlite3_bind_int64(stmt, 2, updatedMs)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
    }

    func makeAntigravitySummariesDB(at url: URL, walMode: Bool) throws -> OpaquePointer {
        let database = try openSQLite(at: url, walMode: walMode)
        execSQL(database, """
        CREATE TABLE conversation_summaries (
            status TEXT, not_fully_idle INTEGER, last_modified_time TEXT
        );
        """)
        return database
    }

    func insertAntigravitySummaryRow(
        _ database: OpaquePointer,
        status: String,
        notFullyIdle: Int32,
        modified: String
    ) {
        var stmt: OpaquePointer?
        let sql = "INSERT INTO conversation_summaries VALUES (?, ?, ?)"
        XCTAssertEqual(sqlite3_prepare_v2(database, sql, -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, status, -1, transient)
        sqlite3_bind_int(stmt, 2, notFullyIdle)
        sqlite3_bind_text(stmt, 3, modified, -1, transient)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
    }

    func utcISOString(for date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    func localDayString(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = Calendar.current.timeZone
        return formatter.string(from: date)
    }
}
