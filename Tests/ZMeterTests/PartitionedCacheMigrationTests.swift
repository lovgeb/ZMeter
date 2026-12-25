import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore

final class PartitionedCacheMigrationTests: XCTestCase {
    func testLegacySingleFileMigrationForAutoClaw() throws {
        let tempDir = try makeTempDir()
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let oldDate = Date().addingTimeInterval(-48 * 3600)
        let oldDay = localDayString(for: oldDate)
        let acRoot = tempDir.appending(component: "autoclaw", directoryHint: .isDirectory)
        let acRun = acRoot.appending(path: "acc1/runtime/traces/run-old", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: acRun, withIntermediateDirectories: true)

        let acFile = acRun.appending(component: "transcript-old.jsonl")
        try Data("{\"unused\":true}\n".utf8).write(to: acFile, options: .atomic)
        try setMtime(oldDate, on: acFile)
        let acMtime = try fileMtime(of: acFile)
        let acSize = try fileSize(of: acFile)
        let legacyName = "autoclaw-v1.json"
        let enumeratedFile = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(
                at: acRun,
                includingPropertiesForKeys: nil,
                options: .skipsHiddenFiles
            ).first
        )
        let legacy: [String: Any] = [
            enumeratedFile.path(percentEncoded: false): [
                "mtime": acMtime.timeIntervalSince1970,
                "size": acSize,
                "offset": acSize,
                "daily": [oldDay: ["zai_auto": usageDict(messages: 3, input: 300, output: 100)]],
                "last": acMtime.timeIntervalSince1970,
                "hourTokens": 0,
                "hourMessages": 0,
                "hourStamp": "2020-01-01 00"
            ]
        ]
        try writeJSON(legacy, to: ReaderDiskCache.legacyURL(for: legacyName, in: cacheDir))
        try setPermissions(0o000, on: acFile)
        defer { try? setPermissions(0o644, on: acFile) }

        let reader = AutoClawReader(traceRoots: [acRoot], cacheName: legacyName, cacheDir: cacheDir)
        let summary = reader.summarySync()
        XCTAssertEqual(summary.daily[oldDay]?["zai_auto"]?.tokens, 400)
        XCTAssertTrue(fileExists(ReaderDiskCache.coldURL(for: legacyName, in: cacheDir)))
        XCTAssertTrue(fileExists(ReaderDiskCache.hotURL(for: legacyName, in: cacheDir)))
        XCTAssertFalse(fileExists(ReaderDiskCache.legacyURL(for: legacyName, in: cacheDir)))
    }

    func testLegacySingleFileMigrationForAntigravity() throws {
        let tempDir = try makeTempDir()
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let oldDate = Date().addingTimeInterval(-48 * 3600)
        let oldDay = localDayString(for: oldDate)
        let brain = tempDir.appending(component: "brain", directoryHint: .isDirectory)
        let logs = brain.appending(path: "sess-old/.system_generated/logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)

        let file = logs.appending(component: "transcript.jsonl")
        try Data("{\"unused\":true}\n".utf8).write(to: file, options: .atomic)
        try setMtime(oldDate, on: file)
        let fileMtimeVal = try fileMtime(of: file)
        let size = try fileSize(of: file)
        let legacyName = "antigravity-v1.json"
        let legacy: [String: Any] = [
            "sess-old": [
                "mtime": fileMtimeVal.timeIntervalSince1970,
                "size": size,
                "offset": size,
                "daily": [oldDay: ["gemini-4-pro": usageDict(messages: 2, input: 500, output: 250)]],
                "last": fileMtimeVal.timeIntervalSince1970,
                "hourTokens": 0,
                "hourMessages": 0,
                "hourStamp": "2020-01-01 00"
            ]
        ]
        try writeJSON(legacy, to: ReaderDiskCache.legacyURL(for: legacyName, in: cacheDir))
        try setPermissions(0o000, on: file)
        defer { try? setPermissions(0o644, on: file) }

        let reader = AntigravityReader(
            brainRoot: brain,
            manifestURL: tempDir.appending(component: "missing-manifest.json"),
            summariesDBURL: tempDir.appending(component: "missing.db"),
            cacheName: legacyName,
            cacheDir: cacheDir
        )
        let summary = reader.summarySync()
        XCTAssertEqual(summary.daily[oldDay]?["gemini-4-pro"]?.tokens, 750)
        XCTAssertTrue(fileExists(ReaderDiskCache.coldURL(for: legacyName, in: cacheDir)))
        XCTAssertTrue(fileExists(ReaderDiskCache.hotURL(for: legacyName, in: cacheDir)))
        XCTAssertFalse(fileExists(ReaderDiskCache.legacyURL(for: legacyName, in: cacheDir)))
    }

    func testLegacySingleFileMigrationForDevecoV1() throws {
        let tempDir = try makeTempDir()
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let oldDate = Date().addingTimeInterval(-48 * 3600)
        let oldDay = localDayString(for: oldDate)
        let devecoDB = tempDir.appending(component: "deveco.db")
        let database = try makeDevecoDatabase(at: devecoDB)
        defer { sqlite3_close(database) }

        let oldMs = Int64(oldDate.timeIntervalSince1970 * 1000)
        insertDevecoRow(database, sessionID: "ses-old", created: oldMs, updated: 1000, tokens: (100, 50))

        let devecoV1: [String: Any] = [
            "ses-old": [
                "watermark": 1000,
                "daily": [oldDay: ["glm-5.3": usageDict(messages: 1, input: 100, output: 50)]],
                "last": oldDate.timeIntervalSince1970
            ]
        ]
        try writeJSON(devecoV1, to: ReaderDiskCache.legacyURL(for: "deveco-v1.json", in: cacheDir))

        let reader = DevecoReader(dbURL: devecoDB, cacheName: "deveco-v2.json", cacheDir: cacheDir)
        let summary = reader.summarySync()
        XCTAssertEqual(summary.daily[oldDay]?["glm-5.3"]?.tokens, 150)
        XCTAssertTrue(fileExists(ReaderDiskCache.coldURL(for: "deveco-v2.json", in: cacheDir)))
        XCTAssertTrue(fileExists(ReaderDiskCache.hotURL(for: "deveco-v2.json", in: cacheDir)))
        XCTAssertFalse(fileExists(ReaderDiskCache.legacyURL(for: "deveco-v1.json", in: cacheDir)))
    }

    func testLegacySingleFileMigrationForT3V2() throws {
        let tempDir = try makeTempDir()
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let now = Date()
        let todayKey = localDayString(for: now)
        let t3DB = tempDir.appending(component: "statev2.sqlite")
        let database = try makeT3Database(at: t3DB)
        defer { sqlite3_close(database) }

        let stamp = utcISOString(for: now.addingTimeInterval(-60))
        insertT3SessionAndThread(database, sessionID: "ps-1", threadID: "pt-1", stamp: stamp)
        insertT3Turn(database, threadID: "pt-1", started: stamp, completed: stamp, tokens: (500, 100))

        let legacy: [String: Any] = [
            "count": 1,
            "maxWatermark": stamp,
            "completedCount": 1,
            "finalizedUpToRowID": 1,
            "pendingRowIDs": [Int64](),
            "finalizedDaily": [todayKey: ["gemini-4-neon": usageDict(messages: 1, input: 500, output: 100)]],
            "daily": [todayKey: ["gemini-4-neon": usageDict(messages: 1, input: 500, output: 100)]],
            "timeZoneID": Calendar.current.timeZone.identifier
        ]
        try writeJSON(legacy, to: ReaderDiskCache.legacyURL(for: "t3-v2.json", in: cacheDir))

        let reader = T3Reader(dbURL: t3DB, cacheName: "t3-v2.json", cacheDir: cacheDir)
        let summary = reader.summarySync()
        XCTAssertEqual(summary.daily[todayKey]?["gemini-4-neon"]?.tokens, 600)
        XCTAssertTrue(fileExists(ReaderDiskCache.coldURL(for: "t3-v2.json", in: cacheDir)))
        XCTAssertTrue(fileExists(ReaderDiskCache.hotURL(for: "t3-v2.json", in: cacheDir)))
        XCTAssertFalse(fileExists(ReaderDiskCache.legacyURL(for: "t3-v2.json", in: cacheDir)))
    }
}

private extension PartitionedCacheMigrationTests {
    func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "PartitionedCacheMig-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.resolvingSymlinksInPath()
    }

    func fileExists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    func fileMtime(of url: URL) throws -> Date {
        let values = try url.resourceValues(forKeys: [.contentModificationDateKey])
        return try XCTUnwrap(values.contentModificationDate)
    }

    func fileSize(of url: URL) throws -> Int {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        return values.fileSize ?? 0
    }

    func setMtime(_ date: Date, on url: URL) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: date],
            ofItemAtPath: url.path(percentEncoded: false)
        )
    }

    func setPermissions(_ mode: Int, on url: URL) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: mode],
            ofItemAtPath: url.path(percentEncoded: false)
        )
    }

    func writeJSON(_ object: [String: Any], to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        try data.write(to: url, options: .atomic)
    }

    func usageDict(messages: Int, input: Int, output: Int) -> [String: Int] {
        [
            "messages": messages,
            "input": input,
            "output": output,
            "cacheRead": 0,
            "cacheWrite": 0,
            "reasoning": 0
        ]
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

    func makeDevecoDatabase(at url: URL) throws -> OpaquePointer {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path(percentEncoded: false), &handle), SQLITE_OK)
        let opened = try XCTUnwrap(handle)
        let sql = "CREATE TABLE message (session_id TEXT, time_created INTEGER, time_updated INTEGER, data TEXT);"
        XCTAssertEqual(sqlite3_exec(opened, sql, nil, nil, nil), SQLITE_OK)
        return opened
    }

    func insertDevecoRow(
        _ database: OpaquePointer,
        sessionID: String,
        created: Int64,
        updated: Int64,
        tokens: (input: Int, output: Int)
    ) {
        var stmt: OpaquePointer?
        let sql = "INSERT INTO message VALUES (?, ?, ?, ?)"
        XCTAssertEqual(sqlite3_prepare_v2(database, sql, -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let tokenPart = "\"input\":\(tokens.input),\"output\":\(tokens.output)"
        let payload = "{\"role\":\"assistant\",\"modelID\":\"glm-5.3\",\"tokens\":" +
            "{\(tokenPart),\"cache\":{\"read\":0,\"write\":0},\"reasoning\":0}}"
        sqlite3_bind_text(stmt, 1, sessionID, -1, transient)
        sqlite3_bind_int64(stmt, 2, created)
        sqlite3_bind_int64(stmt, 3, updated)
        sqlite3_bind_text(stmt, 4, payload, -1, transient)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
    }
}
