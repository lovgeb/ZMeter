import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore

final class T3SessionIndexCacheTests: XCTestCase {
    var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-t3-session-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testColdStartHitsPartitionedDiskCacheWithZeroSQLiteOpens() throws {
        let dbURL = tempDir.appending(component: "statev2.sqlite")
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        let now = fixedDate()
        let database = try makeT3Database(at: dbURL)
        defer { sqlite3_close(database) }

        seedSession(database, sessionID: "secret-session-old", provider: "antigravity", model: "gemini-2.5-pro")
        insertTurn(
            database,
            threadID: "thread-secret-session-old",
            started: iso(now.addingTimeInterval(-90000)),
            completed: iso(now.addingTimeInterval(-89900)),
            tokens: TurnTokens(input: 5000, output: 1500, cacheRead: 10000)
        )
        seedSession(database, sessionID: "secret-session-hot", provider: "qwen-code", model: "qwen3-coder")
        insertTurn(
            database,
            threadID: "thread-secret-session-hot",
            started: iso(now.addingTimeInterval(-120)),
            completed: iso(now.addingTimeInterval(-60)),
            tokens: TurnTokens(input: 2000, output: 800, cacheRead: 4000)
        )

        let warm = makeScanner(dbURL: dbURL, cacheDir: cacheDir, now: now)
        let first = warm.scanSync()
        XCTAssertEqual(first.count, 2)
        XCTAssertEqual(warm.lastScanStats.sqliteOpened, 1)
        XCTAssertTrue(warm.lastT3Metrics.didFullRebuild)

        let t3CacheName = try XCTUnwrap(T3SessionIndexStore.derivedCacheName(from: "t3-idx.json"))
        let coldPath = ReaderDiskCache.coldURL(for: t3CacheName, in: cacheDir).path(percentEncoded: false)
        let hotPath = ReaderDiskCache.hotURL(for: t3CacheName, in: cacheDir).path(percentEncoded: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: coldPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: hotPath))
        let coldText = try String(contentsOfFile: coldPath, encoding: .utf8)
        let hotText = try String(contentsOfFile: hotPath, encoding: .utf8)
        XCTAssertFalse(coldText.contains("secret-session"))
        XCTAssertFalse(hotText.contains("secret-session"))

        let coldStart = makeScanner(dbURL: dbURL, cacheDir: cacheDir, now: now)
        let second = coldStart.scanSync()
        XCTAssertEqual(coldStart.lastScanStats.sqliteOpened, 0)
        XCTAssertGreaterThanOrEqual(coldStart.lastScanStats.cacheHits, 1)
        XCTAssertTrue(coldStart.lastT3Metrics.cacheHitWithoutSQLite)
        XCTAssertEqual(try encodeDeterministic(second), try encodeDeterministic(first))
    }

    func testUnrelatedWALWriteRunsOnlyWatermarkAndScansZeroTurns() throws {
        let dbURL = tempDir.appending(component: "statev2-wal.sqlite")
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        let now = fixedDate()
        let database = try makeT3Database(at: dbURL)
        defer { sqlite3_close(database) }

        execSQL(database, "CREATE TABLE unrelated_events (id INTEGER PRIMARY KEY, note TEXT);")
        seedSession(database, sessionID: "sess-1", provider: "antigravity", model: "gemini-2.5-pro")
        insertTurn(
            database,
            threadID: "thread-sess-1",
            started: iso(now.addingTimeInterval(-300)),
            completed: iso(now.addingTimeInterval(-250)),
            tokens: TurnTokens(input: 4000, output: 1000, cacheRead: 8000)
        )

        let scanner = makeScanner(dbURL: dbURL, cacheDir: cacheDir, now: now)
        let baseline = scanner.scanSync()
        XCTAssertEqual(scanner.lastScanStats.sqliteOpened, 1)

        execSQL(database, "INSERT INTO unrelated_events (note) VALUES ('heartbeat');")

        let afterWrite = scanner.scanSync()
        XCTAssertEqual(scanner.lastScanStats.sqliteOpened, 1)
        XCTAssertTrue(scanner.lastT3Metrics.watermarkChecked)
        XCTAssertEqual(scanner.lastT3Metrics.turnRowsScanned, 0)
        XCTAssertFalse(scanner.lastT3Metrics.didFullRebuild)
        XCTAssertFalse(scanner.lastT3Metrics.coldWritten)
        XCTAssertTrue(scanner.lastT3Metrics.hotWritten)
        XCTAssertEqual(afterWrite, baseline)

        let idleAgain = scanner.scanSync()
        XCTAssertEqual(scanner.lastScanStats.sqliteOpened, 0)
        XCTAssertEqual(scanner.lastScanStats.cacheHits, 1)
        XCTAssertEqual(idleAgain, baseline)
    }

    func testIncrementalAppendAndPendingCompletionMatchFullScanOn5000Turns() throws {
        let dbURL = tempDir.appending(component: "statev2-5k.sqlite")
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        let now = fixedDate()
        let database = try makeT3Database(at: dbURL)
        defer { sqlite3_close(database) }

        seed5000Turns(database, now: now)

        let scanner = makeScanner(dbURL: dbURL, cacheDir: cacheDir, now: now, coldThrottleInterval: 300)
        _ = scanner.scanSync()
        XCTAssertEqual(scanner.lastT3Metrics.turnRowsScanned, 5000)
        XCTAssertTrue(scanner.lastT3Metrics.didFullRebuild)

        insertTurn(
            database,
            threadID: "thread-sess-active",
            started: iso(now.addingTimeInterval(-30)),
            completed: nil,
            tokens: TurnTokens(input: 50, output: 20, cacheRead: 0)
        )
        let withPending = scanner.scanSync()
        XCTAssertEqual(scanner.lastT3Metrics.turnRowsScanned, 1)
        XCTAssertFalse(scanner.lastT3Metrics.didFullRebuild)
        XCTAssertFalse(scanner.lastT3Metrics.coldWritten)
        XCTAssertTrue(scanner.lastT3Metrics.hotWritten)

        let updateSQL = """
        UPDATE orchestration_v2_projection_provider_turns
        SET completed_at = ?, payload_json = ?
        WHERE rowid = 5001
        """
        execBound(
            database,
            updateSQL,
            [
                iso(now.addingTimeInterval(-20)),
                #"{"turnTokenUsage":{"inputTokens":600,"outputTokens":200,"cachedInputTokens":1200}}"#
            ]
        )
        insertTurn(
            database,
            threadID: "thread-sess-active",
            started: iso(now.addingTimeInterval(-10)),
            completed: iso(now.addingTimeInterval(-5)),
            tokens: TurnTokens(input: 700, output: 250, cacheRead: 1400)
        )

        let incremental = scanner.scanSync()
        XCTAssertEqual(scanner.lastT3Metrics.turnRowsScanned, 2)
        XCTAssertFalse(scanner.lastT3Metrics.didFullRebuild)

        let fullRebuild = scanner.scanSync(forceFullScan: true)
        XCTAssertTrue(scanner.lastT3Metrics.didFullRebuild)
        XCTAssertEqual(try encodeDeterministic(incremental), try encodeDeterministic(fullRebuild))
        XCTAssertNotEqual(try encodeDeterministic(withPending), try encodeDeterministic(incremental))
    }

    func testConfigChangesAndRowDeletionTriggerFullRebuild() throws {
        let dbURL = tempDir.appending(component: "statev2-invalid.sqlite")
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        let now = fixedDate()
        let database = try makeT3Database(at: dbURL)
        defer { sqlite3_close(database) }

        seedSession(database, sessionID: "sess-1", provider: "antigravity", model: "gemini-2.5-pro")
        for index in 0 ..< 4 {
            let stamp = iso(now.addingTimeInterval(Double(-400 + index * 60)))
            insertTurn(
                database,
                threadID: "thread-sess-1",
                started: stamp,
                completed: stamp,
                tokens: TurnTokens(input: 1000, output: 500, cacheRead: 2000)
            )
        }

        let scanner = makeScanner(dbURL: dbURL, cacheDir: cacheDir, now: now, maxTurnsPerSession: 4)
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        scanner.timeZoneProvider = { utc }
        let base = scanner.scanSync()
        XCTAssertEqual(base.first?.turnCount, 4)

        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        scanner.timeZoneProvider = { tokyo }
        _ = scanner.scanSync()
        XCTAssertTrue(scanner.lastT3Metrics.didFullRebuild)

        let customPricing = LocalPricingResolver(customRates: [
            "gemini-2.5-pro": TokenPricingRate(inputPerMillionUSD: 25, outputPerMillionUSD: 50)
        ])
        let repriced = scanner.scanSync(pricingResolver: customPricing)
        XCTAssertTrue(scanner.lastT3Metrics.didFullRebuild)
        XCTAssertNotEqual(repriced.first?.estimatedCostUSD, base.first?.estimatedCostUSD)

        let cappedScanner = makeScanner(dbURL: dbURL, cacheDir: cacheDir, now: now, maxTurnsPerSession: 2)
        cappedScanner.timeZoneProvider = { tokyo }
        let capped = cappedScanner.scanSync(pricingResolver: customPricing)
        XCTAssertTrue(cappedScanner.lastT3Metrics.didFullRebuild)
        XCTAssertEqual(capped.first?.turns.count, 2)
        XCTAssertEqual(capped.first?.turnCount, 4)

        execSQL(database, "DELETE FROM orchestration_v2_projection_provider_turns WHERE rowid = 2;")
        let afterDelete = cappedScanner.scanSync(pricingResolver: customPricing)
        XCTAssertTrue(cappedScanner.lastT3Metrics.didFullRebuild)
        XCTAssertEqual(afterDelete.first?.turnCount, 3)
    }
}

extension T3SessionIndexCacheTests {
    func fixedDate() -> Date {
        Date(timeIntervalSince1970: 1_798_452_000)
    }

    func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    func makeScanner(
        dbURL: URL,
        cacheDir: URL,
        now: Date,
        coldThrottleInterval: TimeInterval = 300,
        maxTurnsPerSession: Int = 250
    ) -> SessionIndexScanner {
        let reader = T3Reader(dbURL: dbURL, cacheName: nil)
        let scanner = SessionIndexScanner(
            claudeRoots: [],
            ompRoots: [],
            codexRoots: [],
            t3Reader: reader,
            cacheName: "t3-idx.json",
            cacheDir: cacheDir,
            coldThrottleInterval: coldThrottleInterval,
            maxTurnsPerSession: maxTurnsPerSession
        )
        scanner.nowProvider = { now }
        scanner.timeZoneProvider = { TimeZone(identifier: "UTC") ?? .current }
        return scanner
    }

    func makeT3Database(at url: URL) throws -> OpaquePointer {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path(percentEncoded: false), &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        execSQL(database, "PRAGMA journal_mode=WAL;")
        execSQL(database, "PRAGMA wal_autocheckpoint=0;")
        execSQL(database, """
        CREATE TABLE orchestration_v2_projection_provider_sessions (
            provider_session_id TEXT PRIMARY KEY, provider TEXT, updated_at TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT PRIMARY KEY, provider_session_id TEXT, provider TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_turns (
            provider_thread_id TEXT, started_at TEXT, completed_at TEXT, payload_json TEXT
        );
        """)
        return database
    }

    func seed5000Turns(_ database: OpaquePointer, now: Date) {
        seedSession(database, sessionID: "sess-cold", provider: "antigravity", model: "gemini-2.5-pro")
        seedSession(database, sessionID: "sess-active", provider: "antigravity", model: "gemini-2.5-pro")
        execSQL(database, "BEGIN TRANSACTION;")
        let coldTokens = TurnTokens(input: 100, output: 40, cacheRead: 200)
        for index in 0 ..< 4990 {
            let stamp = iso(now.addingTimeInterval(Double(-100_000 + index)))
            insertTurn(database, threadID: "thread-sess-cold", started: stamp, completed: stamp, tokens: coldTokens)
        }
        let hotTokens = TurnTokens(input: 300, output: 100, cacheRead: 500)
        for index in 0 ..< 10 {
            let stamp = iso(now.addingTimeInterval(Double(-600 + index * 10)))
            insertTurn(database, threadID: "thread-sess-active", started: stamp, completed: stamp, tokens: hotTokens)
        }
        execSQL(database, "COMMIT;")
    }

    func seedSession(_ database: OpaquePointer, sessionID: String, provider: String, model: String) {
        execBound(
            database,
            "INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)",
            [sessionID, provider, iso(fixedDate()), #"{"model":"\#(model)"}"#]
        )
        execBound(
            database,
            "INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)",
            ["thread-\(sessionID)", sessionID, provider]
        )
    }

    struct TurnTokens {
        let input: Int
        let output: Int
        let cacheRead: Int
    }

    func insertTurn(
        _ database: OpaquePointer,
        threadID: String,
        started: String,
        completed: String?,
        tokens: TurnTokens
    ) {
        let payload = """
        {"turnTokenUsage":{"inputTokens":\(tokens.input),"outputTokens":\(tokens.output),\
        "cachedInputTokens":\(tokens.cacheRead)}}
        """
        let sql = "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)"
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(database, sql, -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, threadID, -1, transient)
        sqlite3_bind_text(stmt, 2, started, -1, transient)
        if let completed {
            sqlite3_bind_text(stmt, 3, completed, -1, transient)
        } else {
            sqlite3_bind_null(stmt, 3)
        }
        sqlite3_bind_text(stmt, 4, payload, -1, transient)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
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

    func encodeDeterministic(_ sessions: [IndexedSession]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(sessions)
    }
}
