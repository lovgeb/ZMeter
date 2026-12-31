import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore

extension T3SessionIndexCacheTests {
    func testOutOfOrderTurnOnCappedSessionTriggersFullRebuild() throws {
        let dbURL = tempDir.appending(component: "statev2-ooo.sqlite")
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        let now = fixedDate()
        let database = try makeT3Database(at: dbURL)
        defer { sqlite3_close(database) }

        seedSession(database, sessionID: "sess-cap", provider: "antigravity", model: "gemini-2.5-pro")
        for index in 0 ..< 3 {
            let stamp = iso(now.addingTimeInterval(Double(-300 + index * 60)))
            insertTurn(
                database,
                threadID: "thread-sess-cap",
                started: stamp,
                completed: stamp,
                tokens: TurnTokens(input: 100, output: 50, cacheRead: 0)
            )
        }

        let scanner = makeScanner(dbURL: dbURL, cacheDir: cacheDir, now: now, maxTurnsPerSession: 2)
        _ = scanner.scanSync()
        XCTAssertTrue(scanner.lastT3Metrics.didFullRebuild)

        insertTurn(
            database,
            threadID: "thread-sess-cap",
            started: iso(now.addingTimeInterval(-500)),
            completed: iso(now.addingTimeInterval(-490)),
            tokens: TurnTokens(input: 250, output: 75, cacheRead: 0)
        )
        let updated = scanner.scanSync()
        XCTAssertTrue(scanner.lastT3Metrics.didFullRebuild)
        let full = scanner.scanSync(forceFullScan: true)
        XCTAssertEqual(try encodeDeterministic(updated), try encodeDeterministic(full))
    }

    func testWithoutRowIDSchemaFallsBackCleanlyToFullScan() throws {
        let dbURL = tempDir.appending(component: "statev2-norowid.sqlite")
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        let now = fixedDate()
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path(percentEncoded: false), &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        defer { sqlite3_close(database) }

        execSQL(database, """
        CREATE TABLE orchestration_v2_projection_provider_sessions (
            provider_session_id TEXT PRIMARY KEY, provider TEXT, updated_at TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT PRIMARY KEY, provider_session_id TEXT, provider TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_turns (
            turn_id TEXT PRIMARY KEY, provider_thread_id TEXT, started_at TEXT, completed_at TEXT, payload_json TEXT
        ) WITHOUT ROWID;
        """)
        seedSession(database, sessionID: "sess-nr", provider: "antigravity", model: "gemini-2.5-pro")
        execBound(
            database,
            "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?, ?)",
            [
                "turn-1", "thread-sess-nr", iso(now.addingTimeInterval(-120)), iso(now.addingTimeInterval(-100)),
                #"{"turnTokenUsage":{"inputTokens":500,"outputTokens":100}}"#
            ]
        )

        let scanner = makeScanner(dbURL: dbURL, cacheDir: cacheDir, now: now)
        let first = scanner.scanSync()
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first.first?.turnCount, 1)
        XCTAssertTrue(scanner.lastT3Metrics.didFullRebuild)

        let idle = scanner.scanSync()
        XCTAssertEqual(scanner.lastScanStats.sqliteOpened, 0)
        XCTAssertEqual(idle, first)

        execBound(
            database,
            "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?, ?)",
            [
                "turn-2", "thread-sess-nr", iso(now.addingTimeInterval(-60)), iso(now.addingTimeInterval(-50)),
                #"{"turnTokenUsage":{"inputTokens":700,"outputTokens":200}}"#
            ]
        )
        let second = scanner.scanSync()
        XCTAssertTrue(scanner.lastT3Metrics.didFullRebuild)
        XCTAssertEqual(second.first?.turnCount, 2)
        XCTAssertEqual(second.first?.inputTokens, 1200)
    }
}
