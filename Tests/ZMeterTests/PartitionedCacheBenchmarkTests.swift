import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore

final class PartitionedCacheBenchmarkTests: XCTestCase {
    private static let historicalSessionCount = 2000

    func testAutoClawActiveRefreshWritesOnlyHotAndReducesBytesOver95Percent() throws {
        let tempDir = try makeTempDir()
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        let root = tempDir.appending(component: "autoclaw", directoryHint: .isDirectory)
        let runDir = root.appending(path: "acc1/runtime/traces/run-bench", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)

        let now = Date()
        let oldDate = now.addingTimeInterval(-48 * 3600)
        let oldLine = autoClawLine(at: oldDate, input: 100, output: 50) + "\n"
        let oldData = Data(oldLine.utf8)

        for index in 0 ..< Self.historicalSessionCount {
            let fileURL = runDir.appending(component: "transcript-hist-\(index).jsonl")
            try oldData.write(to: fileURL)
            try setMtime(oldDate, on: fileURL)
        }

        let activeFile = runDir.appending(component: "transcript-active.jsonl")
        let firstLine = autoClawLine(at: now.addingTimeInterval(-60), input: 200, output: 100) + "\n"
        try Data(firstLine.utf8).write(to: activeFile)

        let cacheName = "autoclaw-bench.json"
        let reader = AutoClawReader(traceRoots: [root], cacheName: cacheName, cacheDir: cacheDir)
        _ = reader.summarySync()

        let coldURL = ReaderDiskCache.coldURL(for: cacheName, in: cacheDir)
        let hotURL = ReaderDiskCache.hotURL(for: cacheName, in: cacheDir)
        let coldBytes = try fileSize(of: coldURL)
        let sentinel = Date(timeIntervalSinceNow: -180)
        try setMtime(sentinel, on: coldURL)

        let secondLine = autoClawLine(at: now, input: 50, output: 25) + "\n"
        try appendLine(secondLine, to: activeFile)

        let refreshed = reader.summarySync()
        let todayKey = localDayString(for: now)
        XCTAssertEqual(refreshed.daily[todayKey]?["zai_auto"]?.tokens, 375)
        XCTAssertEqual(reader.coldSummaryRebuildCount, 1)
        XCTAssertEqual(try mtimeOf(coldURL).timeIntervalSince1970, sentinel.timeIntervalSince1970, accuracy: 2.0)

        let hotBytes = try fileSize(of: hotURL)
        let baselineBytes = coldBytes + hotBytes
        XCTAssertGreaterThan(baselineBytes, 0)
        XCTAssertLessThan(Double(hotBytes) / Double(baselineBytes), 0.05)
    }

    func testAntigravityActiveRefreshWritesOnlyHotAndReducesBytesOver95Percent() throws {
        let tempDir = try makeTempDir()
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        let brain = tempDir.appending(component: "brain", directoryHint: .isDirectory)
        let now = Date()
        let oldDate = now.addingTimeInterval(-48 * 3600)
        let oldData = Data((antigravityLine(at: oldDate, input: 100, output: 40) + "\n").utf8)

        for index in 0 ..< Self.historicalSessionCount {
            let logsDir = brain.appending(
                path: "sess-hist-\(index)/.system_generated/logs",
                directoryHint: .isDirectory
            )
            try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
            let fileURL = logsDir.appending(component: "transcript.jsonl")
            try oldData.write(to: fileURL)
            try setMtime(oldDate, on: fileURL)
        }

        let activeLogs = brain.appending(path: "sess-active/.system_generated/logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: activeLogs, withIntermediateDirectories: true)
        let activeFile = activeLogs.appending(component: "transcript.jsonl")
        let firstLine = antigravityLine(at: now.addingTimeInterval(-60), input: 200, output: 50) + "\n"
        try Data(firstLine.utf8).write(to: activeFile)

        let cacheName = "antigravity-bench.json"
        let reader = AntigravityReader(
            brainRoot: brain,
            manifestURL: tempDir.appending(component: "missing-manifest.json"),
            summariesDBURL: tempDir.appending(component: "missing.db"),
            cacheName: cacheName,
            cacheDir: cacheDir
        )
        _ = reader.summarySync()

        let coldURL = ReaderDiskCache.coldURL(for: cacheName, in: cacheDir)
        let hotURL = ReaderDiskCache.hotURL(for: cacheName, in: cacheDir)
        let coldBytes = try fileSize(of: coldURL)
        let sentinel = Date(timeIntervalSinceNow: -180)
        try setMtime(sentinel, on: coldURL)

        let secondLine = antigravityLine(at: now, input: 60, output: 40) + "\n"
        try appendLine(secondLine, to: activeFile)

        let refreshed = reader.summarySync()
        let todayKey = localDayString(for: now)
        XCTAssertEqual(refreshed.daily[todayKey]?["gemini-4-pro"]?.tokens, 350)
        XCTAssertEqual(reader.coldSummaryRebuildCount, 1)
        XCTAssertEqual(try mtimeOf(coldURL).timeIntervalSince1970, sentinel.timeIntervalSince1970, accuracy: 2.0)

        let hotBytes = try fileSize(of: hotURL)
        let baselineBytes = coldBytes + hotBytes
        XCTAssertGreaterThan(baselineBytes, 0)
        XCTAssertLessThan(Double(hotBytes) / Double(baselineBytes), 0.05)
    }

    func testDevecoActiveRefreshWritesOnlyHotAndReducesBytesOver95Percent() throws {
        let tempDir = try makeTempDir()
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        let dbURL = tempDir.appending(component: "deveco.db")
        let database = try makeDevecoDatabase(at: dbURL)
        defer { sqlite3_close(database) }

        let now = Date()
        let oldMs = Int64(now.addingTimeInterval(-48 * 3600).timeIntervalSince1970 * 1000)
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let activeSeq = seedDevecoBenchmarkRows(database, oldMs: oldMs, nowMs: nowMs)

        let cacheName = "deveco-bench.json"
        let reader = DevecoReader(dbURL: dbURL, cacheName: cacheName, cacheDir: cacheDir)
        _ = reader.summarySync()

        let coldURL = ReaderDiskCache.coldURL(for: cacheName, in: cacheDir)
        let hotURL = ReaderDiskCache.hotURL(for: cacheName, in: cacheDir)
        let coldBytes = try fileSize(of: coldURL)
        let sentinel = Date(timeIntervalSinceNow: -180)
        try setMtime(sentinel, on: coldURL)

        insertDevecoRow(
            database,
            sessionID: "ses-active",
            created: nowMs,
            updated: activeSeq + 1,
            tokens: (80, 20)
        )
        let refreshed = reader.summarySync()
        let todayKey = localDayString(for: now)
        XCTAssertEqual(refreshed.daily[todayKey]?["glm-5.3"]?.tokens, 350)
        XCTAssertEqual(reader.coldMergeCount, 1)
        XCTAssertEqual(try mtimeOf(coldURL).timeIntervalSince1970, sentinel.timeIntervalSince1970, accuracy: 2.0)

        let hotBytes = try fileSize(of: hotURL)
        let baselineBytes = coldBytes + hotBytes
        XCTAssertGreaterThan(baselineBytes, 0)
        XCTAssertLessThan(Double(hotBytes) / Double(baselineBytes), 0.05)
    }
}

private extension PartitionedCacheBenchmarkTests {
    func seedDevecoBenchmarkRows(_ database: OpaquePointer, oldMs: Int64, nowMs: Int64) -> Int64 {
        XCTAssertEqual(sqlite3_exec(database, "BEGIN TRANSACTION;", nil, nil, nil), SQLITE_OK)
        for index in 0 ..< Self.historicalSessionCount {
            insertDevecoRow(
                database,
                sessionID: "ses-hist-\(index)",
                created: oldMs,
                updated: Int64(index + 1),
                tokens: (100, 50)
            )
        }
        let activeSeq = Int64(Self.historicalSessionCount + 1)
        insertDevecoRow(
            database,
            sessionID: "ses-active",
            created: nowMs - 1000,
            updated: activeSeq,
            tokens: (200, 50)
        )
        XCTAssertEqual(sqlite3_exec(database, "COMMIT;", nil, nil, nil), SQLITE_OK)
        return activeSeq
    }

    func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "PartitionedCacheBench-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func fileSize(of url: URL) throws -> Int {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        return values.fileSize ?? 0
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

    func appendLine(_ line: String, to fileURL: URL) throws {
        let handle = try FileHandle(forUpdating: fileURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line.utf8))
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

    func autoClawLine(at date: Date, input: Int, output: Int) -> String {
        let iso = utcISOString(for: date)
        return "{\"entryType\":\"assistant\",\"committedAt\":\"\(iso)\"," +
            "\"payload\":{\"data\":{\"model\":{\"model\":\"zai_auto\"}," +
            "\"usage\":{\"input\":\(input),\"output\":\(output),\"cacheRead\":0,\"cacheWrite\":0}}}}"
    }

    func antigravityLine(at date: Date, input: Int, output: Int) -> String {
        let iso = utcISOString(for: date)
        let tokens = "\"input_tokens\":\(input),\"output_tokens\":\(output)"
        return "{\"step_index\":1,\"source\":\"MODEL\",\"type\":\"PLANNER_RESPONSE\",\"status\":\"DONE\"," +
            "\"created_at\":\"\(iso)\",\"model\":\"gemini-4-pro\",\(tokens)}"
    }

    func makeDevecoDatabase(at url: URL) throws -> OpaquePointer {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path(percentEncoded: false), &handle), SQLITE_OK)
        let opened = try XCTUnwrap(handle)
        let sql = """
        CREATE TABLE message (session_id TEXT, time_created INTEGER, time_updated INTEGER, data TEXT);
        CREATE INDEX idx_message_updated ON message (time_updated);
        CREATE INDEX idx_message_session_updated ON message (session_id, time_updated);
        """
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
