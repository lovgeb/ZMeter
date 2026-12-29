import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore

final class T3ReaderOptimizationTests: XCTestCase {
    func testBatchedStaleSessionFallbackResolvesMultipleProvidersInOneQuery() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2-batched.sqlite")
        let database = try makeT3Database(at: dbURL)
        defer { sqlite3_close(database) }

        let now = fixedReferenceDate()
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let olderStale = utcISOString(for: now.addingTimeInterval(-7200))
        let newerStale = utcISOString(for: now.addingTimeInterval(-3600))
        let freshTurn = utcISOString(for: now.addingTimeInterval(-30))

        struct ProviderFixture {
            let id: String
            let oldModel: String
            let newModel: String
        }

        let providers = [
            ProviderFixture(id: "antigravity", oldModel: "gemini-old", newModel: "gemini-4-neon"),
            ProviderFixture(id: "qwen-code", oldModel: "qwen-old", newModel: "qwen3-coder"),
            ProviderFixture(id: "glm-acp-agent", oldModel: "glm-4", newModel: "glm-5"),
            ProviderFixture(id: "qoder", oldModel: "qoder-v1", newModel: "qoder-v2")
        ]

        for entry in providers {
            insertSession(
                database,
                id: "old-\(entry.id)",
                provider: entry.id,
                updated: olderStale,
                model: entry.oldModel
            )
            insertSession(
                database,
                id: "new-\(entry.id)",
                provider: entry.id,
                updated: newerStale,
                model: entry.newModel
            )
            insertThread(database, id: "pt-\(entry.id)", sessionID: "new-\(entry.id)", provider: entry.id)
            insertTurn(
                database,
                threadID: "pt-\(entry.id)",
                started: freshTurn,
                completed: freshTurn,
                tokens: (20, 10)
            )
        }

        let reader = T3Reader(dbURL: dbURL, cacheName: nil)
        reader.nowProvider = { now }
        reader.timeZoneProvider = { utc }
        let summary = reader.summarySync()

        XCTAssertEqual(reader.hostedFallbackQueryCount, 1)
        let modelByAgent = Dictionary(uniqueKeysWithValues: summary.hosted.map { ($0.agentID, $0.model) })
        XCTAssertEqual(modelByAgent["antigravity"], "gemini-4-neon")
        XCTAssertEqual(modelByAgent["qwen"], "qwen3-coder")
        XCTAssertEqual(modelByAgent["glm"], "glm-5")
        XCTAssertEqual(modelByAgent["qoder"], "qoder-v2")
    }

    func testBatchedStaleSessionFallbackChunksOverBindLimit() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2-chunked.sqlite")
        let database = try makeT3Database(at: dbURL)
        defer { sqlite3_close(database) }

        let now = fixedReferenceDate()
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let stale = utcISOString(for: now.addingTimeInterval(-3600))
        let fresh = utcISOString(for: now.addingTimeInterval(-15))

        execRaw(database, "BEGIN TRANSACTION;")
        for index in 0 ..< 505 {
            let provider = String(format: "custom-%03d", index)
            insertSession(database, id: "ps-\(index)", provider: provider, updated: stale, model: "model-\(index)")
            insertThread(database, id: "pt-\(index)", sessionID: "ps-\(index)", provider: provider)
            insertTurn(database, threadID: "pt-\(index)", started: fresh, completed: fresh, tokens: (10, 5))
        }
        execRaw(database, "COMMIT;")

        let reader = T3Reader(dbURL: dbURL, cacheName: nil)
        reader.nowProvider = { now }
        reader.timeZoneProvider = { utc }
        let summary = reader.summarySync()

        XCTAssertEqual(reader.hostedFallbackQueryCount, 2)
        XCTAssertEqual(summary.hosted.count, 505)
    }

    func testExcludedProviderAppendSkipsRecomputeAndColdWrite() throws {
        let dir = try makeTempDir()
        let cacheDir = dir.appending(component: "cache", directoryHint: .isDirectory)
        let dbURL = dir.appending(component: "statev2-excl.sqlite")
        let cacheName = "t3-opt-excl.json"
        let database = try makeT3Database(at: dbURL)
        defer { sqlite3_close(database) }

        let now = fixedReferenceDate()
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let dayKey = utcDayString(for: now)
        let stamp1 = utcISOString(for: now.addingTimeInterval(-120))
        let stamp2 = utcISOString(for: now.addingTimeInterval(-10))

        insertSession(database, id: "ps-agy", provider: "antigravity", updated: stamp1, model: "gemini-4-neon")
        insertThread(database, id: "pt-agy", sessionID: "ps-agy", provider: "antigravity")
        insertTurn(database, threadID: "pt-agy", started: stamp1, completed: stamp1, tokens: (300, 100))

        let reader = T3Reader(dbURL: dbURL, cacheName: cacheName, cacheDir: cacheDir)
        reader.nowProvider = { now }
        reader.timeZoneProvider = { utc }
        XCTAssertEqual(reader.summarySync().daily[dayKey]?["gemini-4-neon"]?.tokens, 400)
        XCTAssertEqual(reader.dailyRecomputeCount, 1)

        let coldURL = ReaderDiskCache.coldURL(for: cacheName, in: cacheDir)
        let sentinel = now.addingTimeInterval(-300)
        try setMtime(sentinel, on: coldURL)

        insertSession(database, id: "ps-claude", provider: "claudeAgent", updated: stamp2, model: "claude-opus-5")
        insertThread(database, id: "pt-claude", sessionID: "ps-claude", provider: "claudeAgent")
        insertTurn(database, threadID: "pt-claude", started: stamp2, completed: stamp2, tokens: (5000, 500))

        let after = reader.summarySync()
        XCTAssertEqual(after.daily[dayKey]?["gemini-4-neon"]?.tokens, 400)
        XCTAssertEqual(reader.dailyRecomputeCount, 1)
        XCTAssertEqual(try mtimeOf(coldURL).timeIntervalSince1970, sentinel.timeIntervalSince1970, accuracy: 2.0)
    }

    func testPendingTurnCompletionMarksFinalizedDirtyAndRewritesColdCache() throws {
        let dir = try makeTempDir()
        let cacheDir = dir.appending(component: "cache", directoryHint: .isDirectory)
        let dbURL = dir.appending(component: "statev2-pending.sqlite")
        let cacheName = "t3-opt-pending.json"
        let database = try makeT3Database(at: dbURL)
        defer { sqlite3_close(database) }

        let now = fixedReferenceDate()
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let dayKey = utcDayString(for: now)
        let stamp1 = utcISOString(for: now.addingTimeInterval(-200))
        let stamp2 = utcISOString(for: now.addingTimeInterval(-100))
        let stamp2Done = utcISOString(for: now.addingTimeInterval(-30))

        insertSession(database, id: "ps-1", provider: "antigravity", updated: stamp1, model: "gemini-4-neon")
        insertThread(database, id: "pt-1", sessionID: "ps-1", provider: "antigravity")
        insertTurn(database, threadID: "pt-1", started: stamp1, completed: stamp1, tokens: (100, 50))

        let reader = T3Reader(dbURL: dbURL, cacheName: cacheName, cacheDir: cacheDir)
        reader.nowProvider = { now }
        reader.timeZoneProvider = { utc }
        XCTAssertEqual(reader.summarySync().daily[dayKey]?["gemini-4-neon"]?.tokens, 150)

        let coldURL = ReaderDiskCache.coldURL(for: cacheName, in: cacheDir)
        let sentinel = now.addingTimeInterval(-600)
        try setMtime(sentinel, on: coldURL)

        insertTurn(database, threadID: "pt-1", started: stamp2, completed: nil, tokens: (40, 10))
        XCTAssertEqual(reader.summarySync().daily[dayKey]?["gemini-4-neon"]?.tokens, 200)
        XCTAssertEqual(try mtimeOf(coldURL).timeIntervalSince1970, sentinel.timeIntervalSince1970, accuracy: 2.0)

        execBound(
            database,
            "UPDATE orchestration_v2_projection_provider_turns SET completed_at = ?, payload_json = ? WHERE rowid = 2",
            [stamp2Done, #"{"turnTokenUsage":{"inputTokens":200,"outputTokens":100}}"#]
        )
        XCTAssertEqual(reader.summarySync().daily[dayKey]?["gemini-4-neon"]?.tokens, 450)
        XCTAssertGreaterThan(try mtimeOf(coldURL).timeIntervalSince1970, sentinel.timeIntervalSince1970 + 60)
    }

    func testMissingTotalTurnCountRebuildsOnceAndShrinkDetectionCatchesMiddleDelete() throws {
        let dir = try makeTempDir()
        let cacheDir = dir.appending(component: "cache", directoryHint: .isDirectory)
        let dbURL = dir.appending(component: "statev2-shrink.sqlite")
        let cacheName = "t3-opt-shrink.json"
        let database = try makeT3Database(at: dbURL)
        defer { sqlite3_close(database) }

        let now = fixedReferenceDate()
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let dayKey = utcDayString(for: now)
        let stamp = utcISOString(for: now.addingTimeInterval(-60))

        insertSession(database, id: "ps-1", provider: "antigravity", updated: stamp, model: "gemini-4-neon")
        insertThread(database, id: "pt-1", sessionID: "ps-1", provider: "antigravity")
        for _ in 0 ..< 3 {
            insertTurn(database, threadID: "pt-1", started: stamp, completed: stamp, tokens: (80, 20))
        }

        let seedReader = T3Reader(dbURL: dbURL, cacheName: cacheName, cacheDir: cacheDir)
        seedReader.nowProvider = { now }
        seedReader.timeZoneProvider = { utc }
        XCTAssertEqual(seedReader.summarySync().daily[dayKey]?["gemini-4-neon"]?.tokens, 300)

        // Simulate a pre-optimization hot cache lacking totalTurnCount and fileSignature
        let hotURL = ReaderDiskCache.hotURL(for: cacheName, in: cacheDir)
        var hotJSON = try jsonObject(at: hotURL)
        hotJSON.removeValue(forKey: "totalTurnCount")
        hotJSON.removeValue(forKey: "fileSignature")
        let patchedData = try JSONSerialization.data(withJSONObject: hotJSON)
        try patchedData.write(to: hotURL, options: .atomic)

        let reader = T3Reader(dbURL: dbURL, cacheName: cacheName, cacheDir: cacheDir)
        reader.nowProvider = { now }
        reader.timeZoneProvider = { utc }
        XCTAssertEqual(reader.summarySync().daily[dayKey]?["gemini-4-neon"]?.tokens, 300)
        XCTAssertEqual(reader.dailyRecomputeCount, 1)
        XCTAssertEqual(try jsonObject(at: hotURL)["totalTurnCount"] as? Int, 3)

        // Delete rowid 2 while keeping rowid 3 so MAX(rowid) stays 3 but totalTurnCount drops to 2
        execRaw(database, "DELETE FROM orchestration_v2_projection_provider_turns WHERE rowid = 2;")
        let afterShrink = reader.summarySync().daily[dayKey]?["gemini-4-neon"]
        XCTAssertEqual(afterShrink?.messages, 2)
        XCTAssertEqual(afterShrink?.tokens, 200)
        XCTAssertEqual(reader.dailyRecomputeCount, 2)
    }

    func testWithoutRowIDFallbackTracksIdleAndAppends() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2-norowid.sqlite")
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path(percentEncoded: false), &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        defer { sqlite3_close(database) }

        execRaw(database, """
        CREATE TABLE orchestration_v2_projection_provider_sessions (
            provider_session_id TEXT, provider TEXT, updated_at TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT, provider_session_id TEXT, provider TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_turns (
            turn_id TEXT PRIMARY KEY,
            provider_thread_id TEXT,
            started_at TEXT,
            completed_at TEXT,
            payload_json TEXT
        ) WITHOUT ROWID;
        """)

        let now = fixedReferenceDate()
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let dayKey = utcDayString(for: now)
        let stamp1 = utcISOString(for: now.addingTimeInterval(-120))
        let stamp2 = utcISOString(for: now.addingTimeInterval(-30))

        insertSession(database, id: "ps-1", provider: "antigravity", updated: stamp1, model: "gemini-4-neon")
        insertThread(database, id: "pt-1", sessionID: "ps-1", provider: "antigravity")
        execBound(
            database,
            "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?, ?)",
            ["t-1", "pt-1", stamp1, stamp1, #"{"turnTokenUsage":{"inputTokens":120,"outputTokens":30}}"#]
        )

        let reader = T3Reader(dbURL: dbURL, cacheName: nil)
        reader.nowProvider = { now }
        reader.timeZoneProvider = { utc }
        XCTAssertEqual(reader.summarySync().daily[dayKey]?["gemini-4-neon"]?.tokens, 150)
        XCTAssertEqual(reader.dailyRecomputeCount, 1)

        // Touch sessions table only so signature changes while included turns remain unchanged
        insertSession(database, id: "ps-2", provider: "claudeAgent", updated: stamp2, model: "claude-opus-5")
        XCTAssertEqual(reader.summarySync().daily[dayKey]?["gemini-4-neon"]?.tokens, 150)
        XCTAssertEqual(reader.dailyRecomputeCount, 1)

        // Append a new included turn
        execBound(
            database,
            "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?, ?)",
            ["t-2", "pt-1", stamp2, stamp2, #"{"turnTokenUsage":{"inputTokens":200,"outputTokens":50}}"#]
        )
        XCTAssertEqual(reader.summarySync().daily[dayKey]?["gemini-4-neon"]?.tokens, 400)
        XCTAssertEqual(reader.dailyRecomputeCount, 2)
    }
}

private extension T3ReaderOptimizationTests {
    func fixedReferenceDate() -> Date {
        Date(timeIntervalSince1970: 1_797_768_000)
    }

    func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "T3ReaderOptTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func makeT3Database(at url: URL) throws -> OpaquePointer {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path(percentEncoded: false), &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        execRaw(database, """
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

    func execRaw(_ database: OpaquePointer, _ sql: String) {
        XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK)
    }

    func execBound(_ database: OpaquePointer, _ sql: String, _ params: [String?]) {
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(database, sql, -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in params.enumerated() {
            if let value {
                sqlite3_bind_text(stmt, Int32(index + 1), value, -1, transient)
            } else {
                sqlite3_bind_null(stmt, Int32(index + 1))
            }
        }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
    }

    func insertSession(
        _ database: OpaquePointer,
        id: String,
        provider: String,
        updated: String,
        model: String
    ) {
        execBound(
            database,
            "INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)",
            [id, provider, updated, #"{"model":"\#(model)"}"#]
        )
    }

    func insertThread(
        _ database: OpaquePointer,
        id: String,
        sessionID: String,
        provider: String
    ) {
        execBound(
            database,
            "INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)",
            [id, sessionID, provider]
        )
    }

    func insertTurn(
        _ database: OpaquePointer,
        threadID: String,
        started: String,
        completed: String?,
        tokens: (input: Int, output: Int)
    ) {
        let payload = #"{"turnTokenUsage":{"inputTokens":\#(tokens.input),"outputTokens":\#(tokens.output)}}"#
        execBound(
            database,
            "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
            [threadID, started, completed, payload]
        )
    }

    func utcISOString(for date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    func utcDayString(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    func mtimeOf(_ url: URL) throws -> Date {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        return try XCTUnwrap(attrs[.modificationDate] as? Date)
    }

    func setMtime(_ date: Date, on url: URL) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: date],
            ofItemAtPath: url.path(percentEncoded: false)
        )
    }

    func jsonObject(at url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
