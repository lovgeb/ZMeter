import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore

extension PartitionedCacheBenchmarkTests {
    func testProjectSessionScannerWarmRefreshSkipsColdFoldAndSpeedsUp() throws {
        let tempDir = try makeBenchTempDir()
        let claudeRoot = tempDir.appending(component: "claude", directoryHint: .isDirectory)
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: claudeRoot, withIntermediateDirectories: true)

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let oldDate = now.addingTimeInterval(-48 * 3600)
        let coldLine = benchClaudeLine(at: oldDate, cwd: "/Users/dev/work/ColdRepo", input: 100, output: 50) + "\n"
        let oldData = Data(coldLine.utf8)

        for index in 0 ..< 2000 {
            let fileURL = claudeRoot.appending(component: "hist-\(index).jsonl")
            try oldData.write(to: fileURL)
            try setBenchMtime(oldDate, on: fileURL)
        }
        let activeFile = claudeRoot.appending(component: "active.jsonl")
        let initLine = benchClaudeLine(
            at: now.addingTimeInterval(-60),
            cwd: "/Users/dev/work/ActiveRepo",
            input: 200,
            output: 80
        ) + "\n"
        try Data(initLine.utf8).write(to: activeFile)
        try setBenchMtime(now.addingTimeInterval(-60), on: activeFile)

        let scanner = ProjectSessionScanner(
            claudeRoots: [claudeRoot], ompRoots: [], codexRoots: [],
            cacheName: "proj-bench.json", cacheDir: cacheDir
        )
        scanner.nowProvider = { now }
        scanner.timeZoneProvider = { TimeZone(identifier: "UTC") ?? .current }
        _ = scanner.summarySync()
        XCTAssertEqual(scanner.coldSummaryRebuildCount, 1)

        let appendLine = benchClaudeLine(
            at: now,
            cwd: "/Users/dev/work/ActiveRepo",
            input: 10,
            output: 5
        ) + "\n"
        try appendBenchLine(appendLine, to: activeFile)
        let refreshed = scanner.summarySync()
        XCTAssertEqual(scanner.coldSummaryRebuildCount, 1)
        XCTAssertEqual(refreshed, scanner.fullReferenceSummary())

        let baselineStart = ContinuousClock.now
        for _ in 0 ..< 50 { _ = scanner.fullReferenceSummary() }
        let baselineDuration = ContinuousClock.now - baselineStart

        let warmStart = ContinuousClock.now
        for _ in 0 ..< 50 { _ = scanner.buildSummary() }
        let warmDuration = ContinuousClock.now - warmStart

        XCTAssertEqual(scanner.coldSummaryRebuildCount, 1)
        XCTAssertLessThan(warmDuration, baselineDuration)
    }

    func testSessionIndexScannerWarmRefreshSkipsColdSortAndSpeedsUp() throws {
        let tempDir = try makeBenchTempDir()
        let claudeRoot = tempDir.appending(component: "claude", directoryHint: .isDirectory)
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: claudeRoot, withIntermediateDirectories: true)

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let oldBase = now.addingTimeInterval(-48 * 3600)

        for index in 0 ..< 2000 {
            let fileDate = oldBase.addingTimeInterval(Double(-index))
            let fileURL = claudeRoot.appending(component: "idx-hist-\(index).jsonl")
            let cwd = "/Users/dev/work/Repo\(index % 10)"
            let line = benchClaudeLine(at: fileDate, cwd: cwd, input: 100, output: 50) + "\n"
            try Data(line.utf8).write(to: fileURL)
            try setBenchMtime(oldBase, on: fileURL)
        }
        let activeFile = claudeRoot.appending(component: "idx-active.jsonl")
        let initLine = benchClaudeLine(
            at: now.addingTimeInterval(-60),
            cwd: "/Users/dev/work/Active",
            input: 200,
            output: 80
        ) + "\n"
        try Data(initLine.utf8).write(to: activeFile)
        try setBenchMtime(now.addingTimeInterval(-60), on: activeFile)

        let missingT3 = T3Reader(dbURL: tempDir.appending(component: "missing.sqlite"), cacheName: nil)
        let scanner = SessionIndexScanner(
            claudeRoots: [claudeRoot], ompRoots: [], codexRoots: [], t3Reader: missingT3,
            cacheName: "idx-bench.json", cacheDir: cacheDir
        )
        scanner.nowProvider = { now }
        scanner.timeZoneProvider = { TimeZone(identifier: "UTC") ?? .current }
        let resolver = LocalPricingResolver(customRates: [:])
        _ = scanner.scanSync(pricingResolver: resolver)
        XCTAssertEqual(scanner.coldSessionRebuildCount, 1)

        let appendLine = benchClaudeLine(at: now, cwd: "/Users/dev/work/Active", input: 10, output: 5) + "\n"
        try appendBenchLine(appendLine, to: activeFile)
        let refreshed = scanner.scanSync(pricingResolver: resolver)
        XCTAssertEqual(scanner.coldSessionRebuildCount, 1)
        XCTAssertEqual(refreshed, scanner.fullReferenceSessions())

        let baselineStart = ContinuousClock.now
        for _ in 0 ..< 50 { _ = scanner.fullReferenceSessions() }
        let baselineDuration = ContinuousClock.now - baselineStart

        let warmStart = ContinuousClock.now
        for _ in 0 ..< 50 { _ = scanner.collectAllSessions(t3Sessions: []) }
        let warmDuration = ContinuousClock.now - warmStart

        XCTAssertEqual(scanner.coldSessionRebuildCount, 1)
        XCTAssertLessThan(warmDuration, baselineDuration)
    }

    func testAutoClawWarmRefreshSkipsColdFoldAndSpeedsUp() throws {
        let tempDir = try makeBenchTempDir()
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        let root = tempDir.appending(component: "ac", directoryHint: .isDirectory)
        let runDir = root.appending(path: "acc1/runtime/traces/run-1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let oldDate = now.addingTimeInterval(-48 * 3600)
        let oldData = Data((benchAutoClawLine(at: oldDate, input: 100, output: 50) + "\n").utf8)
        for index in 0 ..< 2000 {
            let fileURL = runDir.appending(component: "transcript-hist-\(index).jsonl")
            try oldData.write(to: fileURL)
            try setBenchMtime(oldDate, on: fileURL)
        }
        let activeFile = runDir.appending(component: "transcript-active.jsonl")
        let firstLine = benchAutoClawLine(at: now.addingTimeInterval(-60), input: 200, output: 100) + "\n"
        try Data(firstLine.utf8).write(to: activeFile)
        try setBenchMtime(now.addingTimeInterval(-60), on: activeFile)

        let reader = AutoClawReader(traceRoots: [root], cacheName: "ac-cold-bench.json", cacheDir: cacheDir)
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        reader.nowProvider = { now }
        reader.timeZoneProvider = { utc }
        _ = reader.summarySync()
        XCTAssertEqual(reader.coldSummaryRebuildCount, 1)

        try appendBenchLine(benchAutoClawLine(at: now, input: 10, output: 5) + "\n", to: activeFile)
        _ = reader.summarySync()
        XCTAssertEqual(reader.coldSummaryRebuildCount, 1)

        let parsers = ReaderDateParsers()
        parsers.syncTimeZone(utc)
        let hourStamp = parsers.hourStamp(for: now)
        let baselineStart = ContinuousClock.now
        for _ in 0 ..< 50 {
            var ref = AutoClawSummary()
            reader.cache.forEachEntry { _, entry in
                ref.merge(entry, mtime: Date(timeIntervalSince1970: entry.mtime), nowHourStamp: hourStamp)
            }
        }
        let baselineDuration = ContinuousClock.now - baselineStart

        let warmStart = ContinuousClock.now
        var stats = AutoClawScanStats()
        for _ in 0 ..< 50 {
            reader.rebuildCachedSummary(nowHourStamp: hourStamp, stats: &stats)
        }
        let warmDuration = ContinuousClock.now - warmStart

        XCTAssertEqual(reader.coldSummaryRebuildCount, 1)
        XCTAssertLessThan(warmDuration, baselineDuration)
    }

    func testAntigravityWarmRefreshSkipsColdFoldAndSpeedsUp() throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let (reader, activeFile) = try seedAntigravityBenchmark(now: now, timeZone: utc)
        _ = reader.summarySync()
        XCTAssertEqual(reader.coldSummaryRebuildCount, 1)

        try appendBenchLine(benchAntigravityLine(at: now, input: 10, output: 5) + "\n", to: activeFile)
        _ = reader.summarySync()
        XCTAssertEqual(reader.coldSummaryRebuildCount, 1)

        let parsers = ReaderDateParsers()
        parsers.syncTimeZone(utc)
        let hourStamp = parsers.hourStamp(for: now)
        let baselineStart = ContinuousClock.now
        for _ in 0 ..< 50 {
            var ref = AntigravitySummary()
            var replies: [AntigravityModelReply] = []
            reader.cache.forEachEntry { _, entry in
                ref.merge(entry, mtime: Date(timeIntervalSince1970: entry.mtime), nowHourStamp: hourStamp)
                if let modelDate = entry.latestModelDate, let model = entry.latestModel {
                    replies.append(AntigravityModelReply(date: Date(timeIntervalSince1970: modelDate), model: model))
                }
            }
            _ = replies.sorted { $0.date > $1.date }
        }
        let baselineDuration = ContinuousClock.now - baselineStart

        let warmStart = ContinuousClock.now
        for _ in 0 ..< 50 {
            reader.rebuildCachedSummaryForBenchmark(nowHourStamp: hourStamp)
        }
        let warmDuration = ContinuousClock.now - warmStart

        XCTAssertEqual(reader.coldSummaryRebuildCount, 1)
        XCTAssertLessThan(warmDuration, baselineDuration)
    }

    func testDevecoWarmRefreshSkipsColdFoldAndSpeedsUp() throws {
        let now = Date()
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let (database, reader) = try seedDevecoColdBenchmark(now: now, nowMs: nowMs)
        defer { sqlite3_close(database) }

        _ = reader.summarySync()
        XCTAssertEqual(reader.coldMergeCount, 1)

        insertBenchDevecoRow(
            database, sessionID: "ses-active", created: nowMs, updated: 2002, tokens: (10, 5)
        )
        _ = reader.summarySync()
        XCTAssertEqual(reader.coldMergeCount, 1)

        let baselineStart = ContinuousClock.now
        for _ in 0 ..< 50 {
            var daily: DailyUsageTable = [:]
            var last: Date?
            reader.store.forEachSession { _, entry in
                DayModelUsage.merge(entry.daily, into: &daily)
                if let sec = entry.last {
                    let date = Date(timeIntervalSince1970: sec)
                    if date > (last ?? .distantPast) { last = date }
                }
            }
        }
        let baselineDuration = ContinuousClock.now - baselineStart

        let warmStart = ContinuousClock.now
        for _ in 0 ..< 50 { _ = reader.merged() }
        let warmDuration = ContinuousClock.now - warmStart

        XCTAssertEqual(reader.coldMergeCount, 1)
        XCTAssertLessThan(warmDuration, baselineDuration)
    }
}

private extension PartitionedCacheBenchmarkTests {
    func seedAntigravityBenchmark(now: Date, timeZone: TimeZone) throws -> (AntigravityReader, URL) {
        let tempDir = try makeBenchTempDir()
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        let brain = tempDir.appending(component: "brain", directoryHint: .isDirectory)
        let oldDate = now.addingTimeInterval(-48 * 3600)
        let oldData = Data((benchAntigravityLine(at: oldDate, input: 100, output: 40) + "\n").utf8)

        for index in 0 ..< 2000 {
            let logsDir = brain.appending(
                path: "sess-hist-\(index)/.system_generated/logs", directoryHint: .isDirectory
            )
            try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
            let fileURL = logsDir.appending(component: "transcript.jsonl")
            try oldData.write(to: fileURL)
            try setBenchMtime(oldDate, on: fileURL)
        }
        let activeLogs = brain.appending(path: "sess-active/.system_generated/logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: activeLogs, withIntermediateDirectories: true)
        let activeFile = activeLogs.appending(component: "transcript.jsonl")
        let firstLine = benchAntigravityLine(at: now.addingTimeInterval(-60), input: 200, output: 50) + "\n"
        try Data(firstLine.utf8).write(to: activeFile)
        try setBenchMtime(now.addingTimeInterval(-60), on: activeFile)

        let reader = AntigravityReader(
            brainRoot: brain,
            manifestURL: tempDir.appending(component: "missing-manifest.json"),
            summariesDBURL: tempDir.appending(component: "missing.db"),
            cacheName: "agy-cold-bench.json",
            cacheDir: cacheDir
        )
        reader.nowProvider = { now }
        reader.timeZoneProvider = { timeZone }
        return (reader, activeFile)
    }

    func seedDevecoColdBenchmark(now: Date, nowMs: Int64) throws -> (OpaquePointer, DevecoReader) {
        let tempDir = try makeBenchTempDir()
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        let dbURL = tempDir.appending(component: "deveco.db")
        let database = try makeBenchDevecoDatabase(at: dbURL)
        let oldMs = Int64(now.addingTimeInterval(-48 * 3600).timeIntervalSince1970 * 1000)

        XCTAssertEqual(sqlite3_exec(database, "BEGIN TRANSACTION;", nil, nil, nil), SQLITE_OK)
        for index in 0 ..< 2000 {
            insertBenchDevecoRow(
                database, sessionID: "ses-hist-\(index)", created: oldMs,
                updated: Int64(index + 1), tokens: (100, 50)
            )
        }
        insertBenchDevecoRow(
            database, sessionID: "ses-active", created: nowMs - 1000, updated: 2001, tokens: (200, 50)
        )
        XCTAssertEqual(sqlite3_exec(database, "COMMIT;", nil, nil, nil), SQLITE_OK)
        let reader = DevecoReader(dbURL: dbURL, cacheName: "deveco-cold-bench.json", cacheDir: cacheDir)
        return (database, reader)
    }

    func makeBenchTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ColdAggBench-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func setBenchMtime(_ date: Date, on url: URL) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: date],
            ofItemAtPath: url.path(percentEncoded: false)
        )
    }

    func appendBenchLine(_ line: String, to fileURL: URL) throws {
        let handle = try FileHandle(forUpdating: fileURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line.utf8))
    }

    func benchUTCISOString(for date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    func benchClaudeLine(at date: Date, cwd: String, input: Int, output: Int) -> String {
        let iso = benchUTCISOString(for: date)
        return "{\"timestamp\":\"\(iso)\",\"cwd\":\"\(cwd)\",\"gitBranch\":\"main\"," +
            "\"message\":{\"model\":\"claude-sonnet-4-6\"," +
            "\"usage\":{\"input_tokens\":\(input),\"output_tokens\":\(output)}}}"
    }

    func benchAutoClawLine(at date: Date, input: Int, output: Int) -> String {
        let iso = benchUTCISOString(for: date)
        return "{\"entryType\":\"assistant\",\"committedAt\":\"\(iso)\"," +
            "\"payload\":{\"data\":{\"model\":{\"model\":\"zai_auto\"}," +
            "\"usage\":{\"input\":\(input),\"output\":\(output),\"cacheRead\":0,\"cacheWrite\":0}}}}"
    }

    func benchAntigravityLine(at date: Date, input: Int, output: Int) -> String {
        let iso = benchUTCISOString(for: date)
        let tokens = "\"input_tokens\":\(input),\"output_tokens\":\(output)"
        return "{\"step_index\":1,\"source\":\"MODEL\",\"type\":\"PLANNER_RESPONSE\",\"status\":\"DONE\"," +
            "\"created_at\":\"\(iso)\",\"model\":\"gemini-4-pro\",\(tokens)}"
    }

    func makeBenchDevecoDatabase(at url: URL) throws -> OpaquePointer {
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

    func insertBenchDevecoRow(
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
