import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore

final class SQLiteFileSignatureGatingTests: XCTestCase {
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
        XCTAssertEqual(first, ReadOnlySQLite.fileSignature(at: dbPath))

        execSQL(database, "INSERT INTO items VALUES (2, 'two');")
        XCTAssertNotEqual(first, ReadOnlySQLite.fileSignature(at: dbPath))
    }

    func testT3ReaderIdleStatSkipWALAndDiskCacheReload() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2.sqlite")
        let cacheName = makeCacheName("t3-wal")
        let database = try makeT3DB(at: dbURL, walMode: true)
        defer { sqlite3_close(database) }

        let now = fixedMiddayDate()
        let turnDate = now.addingTimeInterval(-30)
        let dayKey = localDayString(for: turnDate)
        insertT3SeedTurn(database, stamp: utcISOString(for: turnDate), input: 100, output: 50)

        let reader = T3Reader(dbURL: dbURL, cacheName: cacheName)
        reader.nowProvider = { now }
        let first = reader.summarySync()
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertEqual(first.hosted.map(\.agentID), ["antigravity"])
        XCTAssertEqual(first.daily[dayKey]?["gemini-4-neon"]?.tokens, 150)

        reader.nowProvider = { now.addingTimeInterval(30) }
        let idle = reader.summarySync()
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertEqual(idle.daily[dayKey]?["gemini-4-neon"]?.tokens, 150)

        let reloaded = T3Reader(dbURL: dbURL, cacheName: cacheName)
        reloaded.nowProvider = { now.addingTimeInterval(45) }
        let cached = reloaded.summarySync()
        XCTAssertEqual(reloaded.databaseOpenCount, 0)
        XCTAssertEqual(cached.hosted.map(\.agentID), ["antigravity"])

        XCTAssertTrue(FileManager.default.fileExists(atPath: dbURL.path(percentEncoded: false) + "-wal"))
        insertT3TurnOnly(database, stamp: utcISOString(for: now.addingTimeInterval(-10)), input: 60, output: 40)
        let afterWAL = reader.summarySync()
        XCTAssertEqual(reader.databaseOpenCount, 2)
        XCTAssertEqual(afterWAL.daily[dayKey]?["gemini-4-neon"]?.tokens, 250)
    }

    func testT3ReaderLegacyCacheMigratesCleanly() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2-legacy.sqlite")
        let cacheName = makeCacheName("t3-legacy")
        let database = try makeT3DB(at: dbURL, walMode: false)
        defer { sqlite3_close(database) }

        let now = fixedMiddayDate()
        let turnDate = now.addingTimeInterval(-30)
        let stamp = utcISOString(for: turnDate)
        let dayKey = localDayString(for: turnDate)
        insertT3SeedTurn(database, stamp: stamp, input: 100, output: 50)

        let usageJSON = #"{"messages":1,"input":100,"output":50,"cacheRead":0,"cacheWrite":0,"reasoning":0}"#
        let legacyJSON = """
        {"count":1,"maxWatermark":"\(stamp)","completedCount":1,"finalizedUpToRowID":1,"pendingRowIDs":[],\
        "finalizedDaily":{"\(dayKey)":{"gemini-4-neon":\(usageJSON)}},\
        "daily":{"\(dayKey)":{"gemini-4-neon":\(usageJSON)}},\
        "timeZoneID":"\(Calendar.current.timeZone.identifier)"}
        """
        let cacheURL = ReaderDiskCache.cacheDir.appending(component: cacheName)
        try FileManager.default.createDirectory(at: ReaderDiskCache.cacheDir, withIntermediateDirectories: true)
        try Data(legacyJSON.utf8).write(to: cacheURL, options: .atomic)

        let reader = T3Reader(dbURL: dbURL, cacheName: cacheName)
        reader.nowProvider = { now }
        XCTAssertEqual(reader.summarySync().daily[dayKey]?["gemini-4-neon"]?.tokens, 150)
        XCTAssertEqual(reader.databaseOpenCount, 1)

        let reloaded = T3Reader(dbURL: dbURL, cacheName: cacheName)
        reloaded.nowProvider = { now.addingTimeInterval(15) }
        XCTAssertEqual(reloaded.summarySync().daily[dayKey]?["gemini-4-neon"]?.tokens, 150)
        XCTAssertEqual(reloaded.databaseOpenCount, 0)
    }

    func testT3ReaderTimeZoneInvalidationAndActiveWindowExpiration() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2.sqlite")
        let database = try makeT3DB(at: dbURL, walMode: true)
        defer { sqlite3_close(database) }

        let base = Date(timeIntervalSince1970: 1_797_730_200)
        insertT3SeedTurn(database, stamp: utcISOString(for: base.addingTimeInterval(-60)), input: 200, output: 50)

        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let minusFive = try XCTUnwrap(TimeZone(secondsFromGMT: -5 * 3600))

        let reader = T3Reader(dbURL: dbURL, cacheName: nil)
        reader.nowProvider = { base }
        reader.timeZoneProvider = { utc }
        let inUTC = reader.summarySync()
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertEqual(inUTC.hosted.count, 1)
        XCTAssertEqual(inUTC.daily["2026-12-20"]?["gemini-4-neon"]?.tokens, 250)

        reader.nowProvider = { base.addingTimeInterval(T3Reader.activeWindow + 1) }
        let expired = reader.summarySync()
        XCTAssertEqual(reader.databaseOpenCount, 1)
        XCTAssertTrue(expired.hosted.isEmpty)

        reader.nowProvider = { base }
        reader.timeZoneProvider = { minusFive }
        let inMinusFive = reader.summarySync()
        XCTAssertEqual(reader.databaseOpenCount, 2)
        XCTAssertEqual(inMinusFive.daily["2026-12-19"]?["gemini-4-neon"]?.tokens, 250)
        XCTAssertNil(inMinusFive.daily["2026-12-20"])
    }

    func testT3ReaderDeleteClearsStateAndFailedReadRetries() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2.sqlite")
        let cacheName = makeCacheName("t3-delete")
        let database = try makeT3DB(at: dbURL, walMode: false)

        let now = fixedMiddayDate()
        insertT3SeedTurn(database, stamp: utcISOString(for: now.addingTimeInterval(-20)), input: 100, output: 20)
        sqlite3_close(database)

        let reader = T3Reader(dbURL: dbURL, cacheName: cacheName)
        reader.nowProvider = { now }
        XCTAssertFalse(reader.summarySync().daily.isEmpty)
        XCTAssertEqual(reader.databaseOpenCount, 1)

        try Data("corrupt-sqlite".utf8).write(to: dbURL, options: .atomic)
        XCTAssertTrue(reader.summarySync().hosted.isEmpty)
        XCTAssertEqual(reader.databaseOpenCount, 2)
        XCTAssertTrue(reader.summarySync().hosted.isEmpty)
        XCTAssertEqual(reader.databaseOpenCount, 3)

        try FileManager.default.removeItem(at: dbURL)
        let deleted = reader.summarySync()
        XCTAssertEqual(reader.databaseOpenCount, 3)
        XCTAssertTrue(deleted.daily.isEmpty)
    }

    func testOpenChamberReaderIdleSkipWALDeleteAndFailureRetry() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "opencode.db")
        let database = try makeOpenChamberDB(at: dbURL, walMode: true)
        let nowMs = Int64(fixedMiddayDate().timeIntervalSince1970 * 1000)
        insertOpenChamberRow(database, model: "glm-5.3", updatedMs: nowMs)

        let reader = OpenChamberReader(dbURL: dbURL)
        XCTAssertEqual(reader.summarySync().hosted.map(\.model), ["glm-5.3"])
        XCTAssertEqual(reader.databaseOpenCount, 1)

        XCTAssertEqual(reader.summarySync().hosted.map(\.model), ["glm-5.3"])
        XCTAssertEqual(reader.databaseOpenCount, 1)

        XCTAssertTrue(FileManager.default.fileExists(atPath: dbURL.path(percentEncoded: false) + "-wal"))
        insertOpenChamberRow(database, model: "kimi-k3", updatedMs: nowMs + 1000)
        XCTAssertEqual(reader.summarySync().hosted.map(\.model), ["kimi-k3", "glm-5.3"])
        XCTAssertEqual(reader.databaseOpenCount, 2)
        sqlite3_close(database)

        try FileManager.default.removeItem(at: dbURL)
        XCTAssertTrue(reader.summarySync().hosted.isEmpty)
        XCTAssertEqual(reader.databaseOpenCount, 2)

        try Data("not-a-sqlite-db".utf8).write(to: dbURL, options: .atomic)
        XCTAssertTrue(reader.summarySync().hosted.isEmpty)
        XCTAssertEqual(reader.databaseOpenCount, 3)
        XCTAssertTrue(reader.summarySync().hosted.isEmpty)
        XCTAssertEqual(reader.databaseOpenCount, 4)
    }

    func testAntigravityReaderIdleSkipWALExpirationDeleteAndFailureRetry() throws {
        let root = try makeTempDir()
        let brain = root.appending(component: "brain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: brain, withIntermediateDirectories: true)
        let dbURL = root.appending(component: "conversation_summaries.db")
        let database = try makeAntigravityDB(at: dbURL, walMode: true)
        let now = fixedMiddayDate()
        insertAntigravityRow(
            database, status: "CASCADE_RUN_STATUS_IDLE", notFullyIdle: 0, modified: utcISOString(for: now)
        )

        let reader = AntigravityReader(
            brainRoot: brain, manifestURL: root.appending(component: "manifest.json"),
            summariesDBURL: dbURL, cacheName: nil
        )
        reader.nowProvider = { now }
        XCTAssertNil(reader.summarySync().lastWrite)
        XCTAssertEqual(reader.databaseOpenCount, 1)

        reader.nowProvider = { now.addingTimeInterval(30) }
        XCTAssertNil(reader.summarySync().lastWrite)
        XCTAssertEqual(reader.databaseOpenCount, 1)

        XCTAssertTrue(FileManager.default.fileExists(atPath: dbURL.path(percentEncoded: false) + "-wal"))
        insertAntigravityRow(
            database, status: "CASCADE_RUN_STATUS_RUNNING", notFullyIdle: 1, modified: utcISOString(for: now)
        )
        reader.nowProvider = { now.addingTimeInterval(60) }
        XCTAssertNotNil(reader.summarySync().lastWrite)
        XCTAssertEqual(reader.databaseOpenCount, 2)

        reader.nowProvider = { now.addingTimeInterval(AntigravityReader.activeWindow + 5) }
        XCTAssertNil(reader.summarySync().lastWrite)
        XCTAssertEqual(reader.databaseOpenCount, 2)
        sqlite3_close(database)

        try FileManager.default.removeItem(at: dbURL)
        reader.nowProvider = { now }
        XCTAssertNil(reader.summarySync().lastWrite)
        XCTAssertEqual(reader.databaseOpenCount, 2)

        try Data("not-a-sqlite-db".utf8).write(to: dbURL, options: .atomic)
        XCTAssertNil(reader.summarySync().lastWrite)
        XCTAssertEqual(reader.databaseOpenCount, 3)
        XCTAssertNil(reader.summarySync().lastWrite)
        XCTAssertEqual(reader.databaseOpenCount, 4)
    }

    func testT3ReaderHostedOnlyUpdatePersistsSignatureAndHosted() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2-hosted.sqlite")
        let cacheName = makeCacheName("t3-hosted-persist")
        let database = try makeT3DB(at: dbURL, walMode: true)
        defer { sqlite3_close(database) }

        let now = fixedMiddayDate()
        insertT3SeedTurn(database, stamp: utcISOString(for: now.addingTimeInterval(-60)), input: 100, output: 50)

        let reader = T3Reader(dbURL: dbURL, cacheName: cacheName)
        reader.nowProvider = { now }
        XCTAssertEqual(reader.summarySync().hosted.map(\.agentID), ["antigravity"])
        XCTAssertEqual(reader.databaseOpenCount, 1)

        // Add an excluded-provider session (claudeAgent) without touching included daily turns.
        execBound(
            database,
            "INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)",
            ["ps-2", "claudeAgent", utcISOString(for: now.addingTimeInterval(-5)), #"{"model":"claude-sonnet-4"}"#]
        )
        let refreshed = reader.summarySync()
        XCTAssertEqual(reader.databaseOpenCount, 2)
        XCTAssertEqual(refreshed.hosted.map(\.agentID), ["claude", "antigravity"])

        let reloaded = T3Reader(dbURL: dbURL, cacheName: cacheName)
        reloaded.nowProvider = { now.addingTimeInterval(10) }
        let cached = reloaded.summarySync()
        XCTAssertEqual(reloaded.databaseOpenCount, 0)
        XCTAssertEqual(cached.hosted.map(\.agentID), ["claude", "antigravity"])
    }
}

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
        CREATE TABLE orchestration_v2_projection_provider_sessions \
        (provider_session_id TEXT, provider TEXT, updated_at TEXT, payload_json TEXT);
        CREATE TABLE orchestration_v2_projection_provider_threads \
        (provider_thread_id TEXT, provider_session_id TEXT, provider TEXT);
        CREATE TABLE orchestration_v2_projection_provider_turns \
        (provider_thread_id TEXT, started_at TEXT, completed_at TEXT, payload_json TEXT);
        """)
        return database
    }

    func insertT3SeedTurn(_ database: OpaquePointer, stamp: String, input: Int, output: Int) {
        let sessionSQL = "INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)"
        let threadSQL = "INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)"
        execBound(database, sessionSQL, ["ps-1", "antigravity", stamp, #"{"model":"gemini-4-neon"}"#])
        execBound(database, threadSQL, ["pt-1", "ps-1", "antigravity"])
        insertT3TurnOnly(database, stamp: stamp, input: input, output: output)
    }

    func insertT3TurnOnly(_ database: OpaquePointer, stamp: String, input: Int, output: Int) {
        let payload = #"{"turnTokenUsage":{"inputTokens":\#(input),"outputTokens":\#(output)}}"#
        let turnSQL = "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)"
        execBound(database, turnSQL, ["pt-1", stamp, stamp, payload])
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

    func makeAntigravityDB(at url: URL, walMode: Bool) throws -> OpaquePointer {
        let database = try openSQLite(at: url, walMode: walMode)
        let sql = "CREATE TABLE conversation_summaries (status TEXT, not_fully_idle INTEGER, last_modified_time TEXT);"
        execSQL(database, sql)
        return database
    }

    func insertAntigravityRow(_ database: OpaquePointer, status: String, notFullyIdle: Int32, modified: String) {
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

    func fixedMiddayDate() -> Date {
        let components = DateComponents(year: 2026, month: 12, day: 20, hour: 12, minute: 0, second: 0)
        return Calendar.current.date(from: components) ?? Date(timeIntervalSince1970: 1_797_768_000)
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
