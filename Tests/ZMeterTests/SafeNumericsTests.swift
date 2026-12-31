import Foundation
import SQLite3
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class SafeNumericsTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterSafeNumericsTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func localDayString(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = Calendar.current.timeZone
        return formatter.string(from: date)
    }

    private func utcISOString(for date: Date) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        iso.timeZone = TimeZone(identifier: "UTC")
        return iso.string(from: date)
    }

    func testSafeNumericsHelpers() {
        XCTAssertEqual(SafeNumerics.clampNonNegative(-1), 0)
        XCTAssertEqual(SafeNumerics.clampNonNegative(Int.min), 0)
        XCTAssertEqual(SafeNumerics.clampNonNegative(0), 0)
        XCTAssertEqual(SafeNumerics.clampNonNegative(42), 42)
        XCTAssertEqual(SafeNumerics.clampNonNegative(Int.max), Int.max)

        XCTAssertEqual(SafeNumerics.addingSaturating(Int.max, 1), Int.max)
        XCTAssertEqual(SafeNumerics.addingSaturating(Int.max, Int.max), Int.max)
        XCTAssertEqual(SafeNumerics.addingSaturating(Int.min, 5), 5)
        XCTAssertEqual(SafeNumerics.addingSaturating(-10, -20), 0)
        XCTAssertEqual(SafeNumerics.addingSaturating(100, 250), 350)

        XCTAssertEqual(SafeNumerics.addingSaturating(Int64.max, 1), Int64.max)
        XCTAssertEqual(SafeNumerics.addingSaturating(Int64.max, Int64.max), Int64.max)
        XCTAssertEqual(SafeNumerics.addingSaturating(Int64.min, 5), 5)
        XCTAssertEqual(SafeNumerics.addingSaturating(Int64(-10), -20), 0)
        XCTAssertEqual(SafeNumerics.addingSaturating(Int64(100), 250), 350)

        XCTAssertEqual(SafeNumerics.sumSaturating([Int.max, 1, 2]), Int.max)
        XCTAssertEqual(SafeNumerics.sumSaturating([-5, 10, 20]), 30)
        XCTAssertEqual(SafeNumerics.sumSaturating([Int]()), 0)

        XCTAssertEqual(SafeNumerics.subtractingClampedToZero(Int.max, -1), Int.max)
        XCTAssertEqual(SafeNumerics.subtractingClampedToZero(Int.max, Int.min), Int.max)
        XCTAssertEqual(SafeNumerics.subtractingClampedToZero(Int.min, 1), 0)
        XCTAssertEqual(SafeNumerics.subtractingClampedToZero(Int.min, Int.max), 0)
        XCTAssertEqual(SafeNumerics.subtractingClampedToZero(500, 200), 300)
        XCTAssertEqual(SafeNumerics.subtractingClampedToZero(100, 200), 0)
    }

    func testSafeNumericsFloatHelpers() {
        XCTAssertNil(SafeNumerics.safeRoundedInt(.nan))
        XCTAssertNil(SafeNumerics.safeRoundedInt(.infinity))
        XCTAssertNil(SafeNumerics.safeRoundedInt(-.infinity))
        XCTAssertNil(SafeNumerics.safeRoundedInt(1e20))
        XCTAssertNil(SafeNumerics.safeRoundedInt(-1e20))
        XCTAssertNil(SafeNumerics.safeRoundedInt(9_223_372_036_854_775_808.0))
        XCTAssertEqual(SafeNumerics.safeRoundedInt(-9_223_372_036_854_775_808.0), Int.min)
        XCTAssertEqual(SafeNumerics.safeRoundedInt(42.6), 43)
        XCTAssertEqual(SafeNumerics.safeRoundedInt(-42.6), -43)
        XCTAssertEqual(SafeNumerics.safeRoundedInt(0.0), 0)

        XCTAssertNil(SafeNumerics.safeRoundedInt64(.nan))
        XCTAssertNil(SafeNumerics.safeRoundedInt64(.infinity))
        XCTAssertNil(SafeNumerics.safeRoundedInt64(-.infinity))
        XCTAssertNil(SafeNumerics.safeRoundedInt64(1e20))
        XCTAssertNil(SafeNumerics.safeRoundedInt64(-1e20))
        XCTAssertNil(SafeNumerics.safeRoundedInt64(9_223_372_036_854_775_808.0))
        XCTAssertEqual(SafeNumerics.safeRoundedInt64(-9_223_372_036_854_775_808.0), Int64.min)
        XCTAssertEqual(SafeNumerics.safeRoundedInt64(42.6), 43)
        XCTAssertEqual(SafeNumerics.safeRoundedInt64(-42.6), -43)
        XCTAssertEqual(SafeNumerics.safeRoundedInt64(0.0), 0)

        XCTAssertNil(SafeNumerics.safeSaturatingRoundedInt(.nan))
        XCTAssertNil(SafeNumerics.safeSaturatingRoundedInt(.infinity))
        XCTAssertEqual(SafeNumerics.safeSaturatingRoundedInt(1e20), Int.max)
        XCTAssertEqual(SafeNumerics.safeSaturatingRoundedInt(-1e20), 0)
        XCTAssertEqual(SafeNumerics.safeSaturatingRoundedInt(42.6), 43)

        XCTAssertNil(SafeNumerics.clampedPercent(.nan))
        XCTAssertNil(SafeNumerics.clampedPercent(.infinity))
        XCTAssertNil(SafeNumerics.clampedPercent(-.infinity))
        XCTAssertEqual(SafeNumerics.clampedPercent(1e20), 100)
        XCTAssertEqual(SafeNumerics.clampedPercent(-15), 0)
        XCTAssertEqual(SafeNumerics.clampedPercent(73.5), 73.5)

        XCTAssertNil(SafeNumerics.clampedRoundedPercent(.nan))
        XCTAssertNil(SafeNumerics.clampedRoundedPercent(.infinity))
        XCTAssertEqual(SafeNumerics.clampedRoundedPercent(1e20), 100)
        XCTAssertEqual(SafeNumerics.clampedRoundedPercent(-15), 0)
        XCTAssertEqual(SafeNumerics.clampedRoundedPercent(73.6), 74)
    }

    func testDayModelUsageAndReaderHourStatsSaturate() {
        var usage = DayModelUsage(
            messages: Int.max,
            input: Int.max,
            output: 1,
            cacheRead: 2,
            cacheWrite: 3,
            reasoning: 4
        )
        XCTAssertEqual(usage.tokens, Int.max)

        usage.add(DayModelUsage(
            messages: 1,
            input: 1,
            output: Int.max,
            cacheRead: Int.max,
            cacheWrite: Int.max,
            reasoning: Int.max
        ))
        XCTAssertEqual(usage.messages, Int.max)
        XCTAssertEqual(usage.input, Int.max)
        XCTAssertEqual(usage.output, Int.max)
        XCTAssertEqual(usage.cacheRead, Int.max)
        XCTAssertEqual(usage.cacheWrite, Int.max)
        XCTAssertEqual(usage.reasoning, Int.max)
        XCTAssertEqual(usage.tokens, Int.max)

        var hour = ReaderHourStats(tokens: Int.max, messages: Int.max)
        hour.add(ReaderHourStats(tokens: 1, messages: 1))
        XCTAssertEqual(hour.tokens, Int.max)
        XCTAssertEqual(hour.messages, Int.max)
    }

    private func seedT3OverflowDatabase(at dbURL: URL, stamp: String) throws {
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path(percentEncoded: false), &database), SQLITE_OK)
        defer { sqlite3_close(database) }

        let schema = """
        CREATE TABLE orchestration_v2_projection_provider_sessions (
            provider_session_id TEXT,
            provider TEXT,
            updated_at TEXT,
            payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT,
            provider_session_id TEXT,
            provider TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_turns (
            provider_thread_id TEXT,
            started_at TEXT,
            completed_at TEXT,
            payload_json TEXT
        );
        """
        XCTAssertEqual(sqlite3_exec(database, schema, nil, nil, nil), SQLITE_OK)

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        func exec(_ sql: String, _ params: [String]) {
            var stmt: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(database, sql, -1, &stmt, nil), SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            for (idx, val) in params.enumerated() {
                sqlite3_bind_text(stmt, Int32(idx + 1), val, -1, transient)
            }
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }

        exec(
            "INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)",
            ["ps-1", "antigravity", stamp, #"{"model":"gemini-4-pro"}"#]
        )
        exec(
            "INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)",
            ["pt-1", "ps-1", "antigravity"]
        )
        let extremePayload = """
        {"turnTokenUsage":{"inputTokens":9223372036854775807,"outputTokens":10,\
        "cachedInputTokens":-1,"cacheCreationTokens":-5,"reasoningTokens":5}}
        """
        exec(
            "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
            ["pt-1", stamp, stamp, extremePayload]
        )
    }

    func testT3ReaderHandlesSubtractionOverflowAndNegativeColumns() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2.sqlite")
        let cacheName = "test-t3-overflow-\(UUID().uuidString).json"
        addTeardownBlock { ReaderDiskCache.removePartitioned(name: cacheName) }

        let now = Date()
        let stamp = utcISOString(for: now.addingTimeInterval(-30))
        let dayKey = localDayString(for: now)
        try seedT3OverflowDatabase(at: dbURL, stamp: stamp)

        let reader = T3Reader(dbURL: dbURL, cacheName: cacheName)
        let summary = reader.summarySync()
        let dayUsage = summary.daily[dayKey]?["gemini-4-pro"]
        XCTAssertEqual(dayUsage?.input, Int.max)
        XCTAssertEqual(dayUsage?.output, 10)
        XCTAssertEqual(dayUsage?.cacheRead, 0)
        XCTAssertEqual(dayUsage?.cacheWrite, 0)
        XCTAssertEqual(dayUsage?.reasoning, 5)
        XCTAssertEqual(dayUsage?.tokens, Int.max)
    }

    func testOmpReaderAndAutoClawReaderSaturateExtremeTokens() throws {
        let now = Date()
        let stamp = utcISOString(for: now)
        let dayKey = localDayString(for: now)

        // OmpReader with Int.max + 1 and negative values
        let ompDir = try makeTempDir()
        let ompFile = ompDir.appending(component: "session.jsonl")
        let ompLine = """
        {"timestamp":"\(stamp)","message":{"model":"claude-opus-4","usage":\
        {"input":9223372036854775807,"output":1,"cacheRead":-10,"cacheWrite":5}}}
        """
        try Data((ompLine + "\n").utf8).write(to: ompFile)
        let ompSummary = OmpReader(sessionRoot: ompDir).summarySync()
        XCTAssertEqual(ompSummary.liveModels, ["claude-opus-4"])

        // AutoClawReader with Int.max + 1 in the current hour
        let acDir = try makeTempDir()
        let traceDir = acDir
            .appending(path: "acct1/runtime/traces/run1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: traceDir, withIntermediateDirectories: true)
        let acFile = traceDir.appending(component: "transcript-run1.jsonl")
        let acLine = """
        {"entryType":"assistant","committedAt":"\(stamp)","payload":{"data":\
        {"model":{"model":"glm-5"},"usage":{"input":9223372036854775807,"output":1,\
        "cacheRead":2,"cacheWrite":3}}}}
        """
        try Data((acLine + "\n").utf8).write(to: acFile)
        let acSummary = AutoClawReader(traceRoots: [acDir], cacheName: nil).summarySync()
        XCTAssertEqual(acSummary.daily[dayKey]?["glm-5"]?.tokens, Int.max)
        XCTAssertEqual(acSummary.currentHour?.tokens, Int.max)
    }
}
