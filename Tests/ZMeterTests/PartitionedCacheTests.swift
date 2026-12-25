import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore

final class PartitionedCacheTests: XCTestCase {
    func testColdWriteThrottleBoundsColdRewrites() {
        var throttle = ReaderDiskCache.ColdWriteThrottle(interval: 300)
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        XCTAssertFalse(throttle.shouldWriteCold(coldDirty: false, now: start))
        XCTAssertTrue(throttle.shouldWriteCold(coldDirty: true, now: start))
        throttle.recordColdWrite(at: start)

        let afterOneMinute = start.addingTimeInterval(60)
        XCTAssertFalse(throttle.shouldWriteCold(coldDirty: true, now: afterOneMinute))
        XCTAssertTrue(throttle.pendingColdWrite)

        let afterFourMinutes = start.addingTimeInterval(240)
        XCTAssertFalse(throttle.shouldWriteCold(coldDirty: false, now: afterFourMinutes))

        let afterFiveMinutes = start.addingTimeInterval(300)
        XCTAssertTrue(throttle.shouldWriteCold(coldDirty: false, now: afterFiveMinutes))
        throttle.recordColdWrite(at: afterFiveMinutes)
        XCTAssertFalse(throttle.pendingColdWrite)

        XCTAssertTrue(throttle.shouldWriteCold(coldDirty: false, forceColdWrite: true, now: afterFiveMinutes))
    }

    func testT3ReaderDeduplicatedCacheAndHotOnlyInProgressUpdate() throws {
        let tempDir = try makeTempDir()
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        let dbURL = tempDir.appending(component: "statev2.sqlite")
        let cacheName = "t3-v2.json"

        let database = try makeT3Database(at: dbURL)
        defer { sqlite3_close(database) }

        let now = Date()
        let dayKey = localDayString(for: now)
        let t1Stamp = utcISOString(for: now.addingTimeInterval(-300))
        let t2Stamp = utcISOString(for: now.addingTimeInterval(-120))
        let t2DoneStamp = utcISOString(for: now.addingTimeInterval(-60))

        insertT3SessionAndThread(database, sessionID: "ps-1", threadID: "pt-1", stamp: t1Stamp)
        insertT3Turn(database, threadID: "pt-1", started: t1Stamp, completed: t1Stamp, tokens: (1000, 200))

        let reader = T3Reader(dbURL: dbURL, cacheName: cacheName, cacheDir: cacheDir)
        let first = reader.summarySync()
        XCTAssertEqual(first.daily[dayKey]?["gemini-4-neon"]?.tokens, 1200)

        let coldURL = ReaderDiskCache.coldURL(for: cacheName, in: cacheDir)
        let hotURL = ReaderDiskCache.hotURL(for: cacheName, in: cacheDir)
        try assertDeduplicatedT3Files(coldURL: coldURL, hotURL: hotURL)

        let sentinel = Date(timeIntervalSinceNow: -180)
        try setMtime(sentinel, on: coldURL)

        // Insert in-progress turn (completed_at IS NULL): must rewrite only hot file.
        insertT3Turn(database, threadID: "pt-1", started: t2Stamp, completed: nil, tokens: (150, 50))
        let pendingSummary = reader.summarySync()
        XCTAssertEqual(pendingSummary.daily[dayKey]?["gemini-4-neon"]?.tokens, 1400)
        XCTAssertEqual(try mtimeOf(coldURL).timeIntervalSince1970, sentinel.timeIntervalSince1970, accuracy: 2.0)

        let hotAfterPending = try jsonObject(at: hotURL)
        let pendingDaily = hotAfterPending["pendingDaily"] as? [String: Any]
        XCTAssertNotNil(pendingDaily?[dayKey])

        let reloadedPending = T3Reader(dbURL: dbURL, cacheName: cacheName, cacheDir: cacheDir).summarySync()
        XCTAssertEqual(reloadedPending.daily, pendingSummary.daily)

        // Finalizing the pending turn updates cold file and clears pendingDaily.
        execSQL(
            database,
            "UPDATE orchestration_v2_projection_provider_turns SET completed_at = ?, payload_json = ? WHERE rowid = 2",
            [t2DoneStamp, #"{"turnTokenUsage":{"inputTokens":400,"outputTokens":100}}"#]
        )
        let finalizedSummary = reader.summarySync()
        XCTAssertEqual(finalizedSummary.daily[dayKey]?["gemini-4-neon"]?.tokens, 1700)
        XCTAssertGreaterThan(try mtimeOf(coldURL).timeIntervalSince1970, sentinel.timeIntervalSince1970 + 60)

        let reloadedFinal = T3Reader(dbURL: dbURL, cacheName: cacheName, cacheDir: cacheDir).summarySync()
        XCTAssertEqual(reloadedFinal.daily, finalizedSummary.daily)
    }

    func testColdStartParityAcrossPartitionedCaches() throws {
        let tempDir = try makeTempDir()
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        let now = Date()
        let oldDate = now.addingTimeInterval(-48 * 3600)

        let brain = tempDir.appending(component: "brain", directoryHint: .isDirectory)
        let oldLogs = brain.appending(path: "sess-cold/.system_generated/logs", directoryHint: .isDirectory)
        let hotLogs = brain.appending(path: "sess-hot/.system_generated/logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: oldLogs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hotLogs, withIntermediateDirectories: true)

        let oldTranscript = oldLogs.appending(component: "transcript.jsonl")
        let hotTranscript = hotLogs.appending(component: "transcript.jsonl")
        try (antigravityLine(at: oldDate, model: "gemini-4-pro", tokens: (100, 20)) + "\n")
            .write(to: oldTranscript, atomically: true, encoding: .utf8)
        try setMtime(oldDate, on: oldTranscript)
        try (antigravityLine(at: now, model: "gemini-4-hydrogen-xhigh", tokens: (200, 50)) + "\n")
            .write(to: hotTranscript, atomically: true, encoding: .utf8)

        let agyWarm = AntigravityReader(
            brainRoot: brain,
            manifestURL: tempDir.appending(component: "missing-manifest.json"),
            summariesDBURL: tempDir.appending(component: "missing.db"),
            cacheName: "antigravity-parity.json",
            cacheDir: cacheDir
        ).summarySync()

        let agyCold = AntigravityReader(
            brainRoot: brain,
            manifestURL: tempDir.appending(component: "missing-manifest.json"),
            summariesDBURL: tempDir.appending(component: "missing.db"),
            cacheName: "antigravity-parity.json",
            cacheDir: cacheDir
        ).summarySync()

        XCTAssertEqual(agyCold.daily, agyWarm.daily)
        XCTAssertEqual(agyCold.currentHour, agyWarm.currentHour)
        XCTAssertEqual(agyCold.liveModels, agyWarm.liveModels)
        XCTAssertEqual(
            agyCold.lastActivity?.timeIntervalSince1970 ?? 0,
            agyWarm.lastActivity?.timeIntervalSince1970 ?? 0,
            accuracy: 0.01
        )
        XCTAssertEqual(
            agyCold.lastWrite?.timeIntervalSince1970 ?? 0,
            agyWarm.lastWrite?.timeIntervalSince1970 ?? 0,
            accuracy: 0.01
        )
    }
}

private extension PartitionedCacheTests {
    func assertDeduplicatedT3Files(coldURL: URL, hotURL: URL) throws {
        let coldJSON = try jsonObject(at: coldURL)
        let hotJSON = try jsonObject(at: hotURL)
        XCTAssertNotNil(coldJSON["finalizedDaily"])
        XCTAssertNil(coldJSON["daily"])
        XCTAssertNotNil(hotJSON["pendingDaily"])
        XCTAssertNil(hotJSON["daily"])
        XCTAssertNil(hotJSON["finalizedDaily"])
    }

    func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "PartitionedCacheTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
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

    func localDayString(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = Calendar.current.timeZone
        return formatter.string(from: date)
    }

    func utcISOString(for date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    func antigravityLine(at date: Date, model: String, tokens: (input: Int, output: Int)) -> String {
        let iso = utcISOString(for: date)
        let tokenFields = "\"input_tokens\":\(tokens.input),\"output_tokens\":\(tokens.output)"
        return "{\"step_index\":1,\"source\":\"MODEL\",\"type\":\"PLANNER_RESPONSE\",\"status\":\"DONE\"," +
            "\"created_at\":\"\(iso)\",\"model\":\"\(model)\",\(tokenFields)}"
    }

    func makeT3Database(at url: URL) throws -> OpaquePointer {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path(percentEncoded: false), &handle), SQLITE_OK)
        let opened = try XCTUnwrap(handle)
        let schema = """
        CREATE TABLE orchestration_v2_projection_provider_sessions (
            provider_session_id TEXT, provider TEXT, updated_at TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT, provider_session_id TEXT, provider TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_turns (
            provider_thread_id TEXT, started_at TEXT, completed_at TEXT, payload_json TEXT
        );
        """
        XCTAssertEqual(sqlite3_exec(opened, schema, nil, nil, nil), SQLITE_OK)
        return opened
    }

    func insertT3SessionAndThread(
        _ database: OpaquePointer,
        sessionID: String,
        threadID: String,
        stamp: String
    ) {
        execSQL(
            database,
            "INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)",
            [sessionID, "antigravity", stamp, #"{"model":"gemini-4-neon"}"#]
        )
        execSQL(
            database,
            "INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)",
            [threadID, sessionID, "antigravity"]
        )
    }

    func insertT3Turn(
        _ database: OpaquePointer,
        threadID: String,
        started: String,
        completed: String?,
        tokens: (input: Int, output: Int)
    ) {
        let payload = "{\"turnTokenUsage\":{\"inputTokens\":\(tokens.input),\"outputTokens\":\(tokens.output)}}"
        execSQL(
            database,
            "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
            [threadID, started, completed, payload]
        )
    }

    func execSQL(_ database: OpaquePointer, _ sql: String, _ params: [String?]) {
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
}
