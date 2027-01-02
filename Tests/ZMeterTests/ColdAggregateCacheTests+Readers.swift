import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore

extension ColdAggregateCacheTests {
    func testAutoClawColdAggregateEquivalenceAndTimezoneReset() throws {
        let currentNow = Date(timeIntervalSince1970: 1_760_000_000)
        var currentTZ = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let fixture = try makeAutoClawFixture(now: currentNow, cacheName: "ac-cold-agg.json")
        fixture.reader.nowProvider = { currentNow }
        fixture.reader.timeZoneProvider = { currentTZ }

        let first = fixture.reader.summarySync()
        XCTAssertEqual(fixture.reader.coldSummaryRebuildCount, 1)
        XCTAssertEqual(first, referenceAutoClawSummary(reader: fixture.reader, now: currentNow, timeZone: currentTZ))

        try appendText(autoClawLine(at: currentNow, input: 40, output: 20) + "\n", to: fixture.hotFile)
        try setMtime(currentNow, on: fixture.hotFile)
        let second = fixture.reader.summarySync()
        XCTAssertEqual(fixture.reader.coldSummaryRebuildCount, 1)
        XCTAssertEqual(second, referenceAutoClawSummary(reader: fixture.reader, now: currentNow, timeZone: currentTZ))

        try FileManager.default.removeItem(at: fixture.coldFile)
        let third = fixture.reader.summarySync(forceFullScan: true)
        XCTAssertEqual(fixture.reader.coldSummaryRebuildCount, 2)
        XCTAssertEqual(third, referenceAutoClawSummary(reader: fixture.reader, now: currentNow, timeZone: currentTZ))

        currentTZ = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let fourth = fixture.reader.summarySync()
        XCTAssertEqual(fixture.reader.coldSummaryRebuildCount, 3)
        XCTAssertEqual(fourth, referenceAutoClawSummary(reader: fixture.reader, now: currentNow, timeZone: currentTZ))
    }

    func testAntigravityColdAggregateEquivalenceMissingRootResetAndLiveModels() throws {
        let currentNow = Date(timeIntervalSince1970: 1_760_000_000)
        var currentTZ = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let fixture = try makeAntigravityFixture(now: currentNow)
        fixture.reader.nowProvider = { currentNow }
        fixture.reader.timeZoneProvider = { currentTZ }

        let first = fixture.reader.summarySync()
        XCTAssertEqual(fixture.reader.coldSummaryRebuildCount, 1)
        XCTAssertEqual(first, referenceAntigravitySummary(reader: fixture.reader, now: currentNow, timeZone: currentTZ))
        XCTAssertEqual(first.liveModels, ["gemini-4-flash"])

        try appendText(
            antigravityLine(at: currentNow, model: "gemini-4-ultra", input: 60, output: 40) + "\n",
            to: fixture.hotFile
        )
        try setMtime(currentNow, on: fixture.hotFile)
        let second = fixture.reader.summarySync()
        XCTAssertEqual(fixture.reader.coldSummaryRebuildCount, 1)
        XCTAssertEqual(
            second,
            referenceAntigravitySummary(reader: fixture.reader, now: currentNow, timeZone: currentTZ)
        )
        XCTAssertEqual(second.liveModels, ["gemini-4-ultra"])

        currentTZ = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let third = fixture.reader.summarySync()
        XCTAssertEqual(fixture.reader.coldSummaryRebuildCount, 2)
        XCTAssertEqual(third, referenceAntigravitySummary(reader: fixture.reader, now: currentNow, timeZone: currentTZ))

        try FileManager.default.removeItem(at: fixture.brainRoot)
        let missing = fixture.reader.summarySync()
        XCTAssertTrue(missing.daily.isEmpty)
        XCTAssertNil(fixture.reader.cachedColdAggregate)
    }

    func testDevecoColdAggregateEquivalenceAndZeroColdMergesOnHotUpdates() throws {
        let tempDir = try makeTempDir()
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        let dbURL = tempDir.appending(component: "deveco.db")
        let database = try makeDevecoDatabase(at: dbURL)
        defer { sqlite3_close(database) }

        let now = Date()
        let oldMs = Int64(now.addingTimeInterval(-48 * 3600).timeIntervalSince1970 * 1000)
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        insertDevecoRow(database, sessionID: "ses-cold", created: oldMs, updated: 1, tokens: (100, 50))
        insertDevecoRow(database, sessionID: "ses-hot", created: nowMs - 1000, updated: 2, tokens: (200, 60))

        let reader = DevecoReader(
            dbURL: dbURL, cacheName: "deveco-cold-agg.json", cacheDir: cacheDir, coldThrottleInterval: 0
        )
        let first = reader.summarySync()
        XCTAssertEqual(reader.coldMergeCount, 1)
        XCTAssertEqual(first, referenceDevecoSummary(reader: reader))

        insertDevecoRow(database, sessionID: "ses-hot", created: nowMs, updated: 3, tokens: (80, 20))
        let second = reader.summarySync()
        XCTAssertEqual(reader.coldMergeCount, 1)
        XCTAssertEqual(reader.mergeCount, 2)
        XCTAssertEqual(second, referenceDevecoSummary(reader: reader))

        XCTAssertEqual(
            sqlite3_exec(database, "DELETE FROM message WHERE session_id = 'ses-cold';", nil, nil, nil),
            SQLITE_OK
        )
        let third = reader.summarySync()
        XCTAssertEqual(reader.coldMergeCount, 2)
        XCTAssertEqual(third, referenceDevecoSummary(reader: reader))
    }

    func testAutoClawClockSkewInvalidatesColdAggregateWhenColdMatchesActiveHour() throws {
        let baseNow = Date(timeIntervalSince1970: 1_760_000_000)
        let oldDate = baseNow.addingTimeInterval(-48 * 3600)
        var currentNow = baseNow
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let fixture = try makeAutoClawFixture(now: baseNow, cacheName: "ac-skew.json")
        fixture.reader.nowProvider = { currentNow }
        fixture.reader.timeZoneProvider = { utc }

        let initial = fixture.reader.summarySync()
        XCTAssertEqual(fixture.reader.coldSummaryRebuildCount, 1)
        XCTAssertEqual(initial, referenceAutoClawSummary(reader: fixture.reader, now: currentNow, timeZone: utc))

        let skewedNow = oldDate.addingTimeInterval(30)
        let parsers = ReaderDateParsers()
        parsers.syncTimeZone(utc)
        if let coldKey = fixture.reader.cache.cold.keys.first, var coldEntry = fixture.reader.cache.cold[coldKey] {
            coldEntry.hourStamp = parsers.hourStamp(for: skewedNow)
            coldEntry.hourTokens = 150
            coldEntry.hourMessages = 1
            fixture.reader.cache.set(
                coldEntry, forKey: coldKey, wasCached: false, now: baseNow,
                activityDate: PartitionedDictionaryCache<AutoClawReader.CachedFile>.transcriptActivityDate(for:)
            )
        }
        _ = fixture.reader.summarySync()
        let rebuildsBeforeSkew = fixture.reader.coldSummaryRebuildCount

        currentNow = skewedNow
        try appendText(autoClawLine(at: skewedNow, input: 10, output: 5) + "\n", to: fixture.hotFile)
        try setMtime(skewedNow, on: fixture.hotFile)
        let skewedSummary = fixture.reader.summarySync()
        XCTAssertEqual(fixture.reader.coldSummaryRebuildCount, rebuildsBeforeSkew + 1)
        XCTAssertEqual(skewedSummary, referenceAutoClawSummary(reader: fixture.reader, now: currentNow, timeZone: utc))
    }
}

private extension ColdAggregateCacheTests {
    struct AutoClawFixture {
        let reader: AutoClawReader
        let coldFile: URL
        let hotFile: URL
    }

    struct AntigravityFixture {
        let reader: AntigravityReader
        let brainRoot: URL
        let hotFile: URL
    }

    func makeAutoClawFixture(
        now: Date,
        cacheName: String
    ) throws -> AutoClawFixture {
        let tempDir = try makeTempDir()
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        let root = tempDir.appending(component: "autoclaw", directoryHint: .isDirectory)
        let runDir = root.appending(path: "acc1/runtime/traces/run-1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)

        let oldDate = now.addingTimeInterval(-48 * 3600)
        let coldFile = runDir.appending(component: "transcript-cold.jsonl")
        let hotFile = runDir.appending(component: "transcript-hot.jsonl")
        try Data((autoClawLine(at: oldDate, input: 100, output: 50) + "\n").utf8).write(to: coldFile)
        try setMtime(oldDate, on: coldFile)
        try Data((autoClawLine(at: now.addingTimeInterval(-60), input: 200, output: 80) + "\n").utf8).write(to: hotFile)
        try setMtime(now.addingTimeInterval(-60), on: hotFile)

        let reader = AutoClawReader(
            traceRoots: [root], cacheName: cacheName, cacheDir: cacheDir, coldThrottleInterval: 0
        )
        return AutoClawFixture(reader: reader, coldFile: coldFile, hotFile: hotFile)
    }

    func makeAntigravityFixture(
        now: Date
    ) throws -> AntigravityFixture {
        let tempDir = try makeTempDir()
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        let brain = tempDir.appending(component: "brain", directoryHint: .isDirectory)
        let coldLogs = brain.appending(path: "sess-cold/.system_generated/logs", directoryHint: .isDirectory)
        let hotLogs = brain.appending(path: "sess-hot/.system_generated/logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: coldLogs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hotLogs, withIntermediateDirectories: true)

        let oldDate = now.addingTimeInterval(-48 * 3600)
        let coldFile = coldLogs.appending(component: "transcript.jsonl")
        let hotFile = hotLogs.appending(component: "transcript.jsonl")
        try Data((antigravityLine(at: oldDate, model: "gemini-4-pro", input: 100, output: 40) + "\n").utf8)
            .write(to: coldFile)
        try setMtime(oldDate, on: coldFile)
        try Data((antigravityLine(
            at: now.addingTimeInterval(-60), model: "gemini-4-flash", input: 200, output: 50
        ) + "\n").utf8).write(to: hotFile)
        try setMtime(now.addingTimeInterval(-60), on: hotFile)

        let reader = AntigravityReader(
            brainRoot: brain,
            manifestURL: tempDir.appending(component: "missing-manifest.json"),
            summariesDBURL: tempDir.appending(component: "missing.db"),
            cacheName: "agy-cold-agg.json",
            cacheDir: cacheDir,
            coldThrottleInterval: 0
        )
        return AntigravityFixture(reader: reader, brainRoot: brain, hotFile: hotFile)
    }

    func autoClawLine(at date: Date, input: Int, output: Int) -> String {
        let iso = utcISOString(for: date)
        return "{\"entryType\":\"assistant\",\"committedAt\":\"\(iso)\"," +
            "\"payload\":{\"data\":{\"model\":{\"model\":\"zai_auto\"}," +
            "\"usage\":{\"input\":\(input),\"output\":\(output),\"cacheRead\":0,\"cacheWrite\":0}}}}"
    }

    func antigravityLine(at date: Date, model: String, input: Int, output: Int) -> String {
        let iso = utcISOString(for: date)
        let tokens = "\"input_tokens\":\(input),\"output_tokens\":\(output)"
        return "{\"step_index\":1,\"source\":\"MODEL\",\"type\":\"PLANNER_RESPONSE\",\"status\":\"DONE\"," +
            "\"created_at\":\"\(iso)\",\"model\":\"\(model)\",\(tokens)}"
    }

    func referenceAutoClawSummary(reader: AutoClawReader, now: Date, timeZone: TimeZone) -> AutoClawSummary {
        let parsers = ReaderDateParsers()
        parsers.syncTimeZone(timeZone)
        let hourStamp = parsers.hourStamp(for: now)
        var summary = AutoClawSummary()
        reader.cache.forEachEntry { _, entry in
            summary.merge(entry, mtime: Date(timeIntervalSince1970: entry.mtime), nowHourStamp: hourStamp)
        }
        return summary
    }

    func referenceAntigravitySummary(reader: AntigravityReader, now: Date, timeZone: TimeZone) -> AntigravitySummary {
        let parsers = ReaderDateParsers()
        parsers.syncTimeZone(timeZone)
        let hourStamp = parsers.hourStamp(for: now)
        var summary = AntigravitySummary()
        var replies: [AntigravityModelReply] = []
        reader.cache.forEachEntry { _, entry in
            summary.merge(entry, mtime: Date(timeIntervalSince1970: entry.mtime), nowHourStamp: hourStamp)
            if let modelDate = entry.latestModelDate, let model = entry.latestModel {
                replies.append(AntigravityModelReply(date: Date(timeIntervalSince1970: modelDate), model: model))
            }
        }
        var seen = Set<String>()
        for reply in replies.sorted(by: { $0.date > $1.date }) {
            if now.timeIntervalSince(reply.date) > AntigravityReader.liveWindow { break }
            if seen.insert(reply.model).inserted { summary.liveModels.append(reply.model) }
        }
        return summary
    }

    func referenceDevecoSummary(reader: DevecoReader) -> DevecoSummary {
        var daily: DailyUsageTable = [:]
        var last: Date?
        reader.store.forEachSession { _, entry in
            DayModelUsage.merge(entry.daily, into: &daily)
            if let entryLastSec = entry.last {
                let entryLast = Date(timeIntervalSince1970: entryLastSec)
                if entryLast > (last ?? .distantPast) { last = entryLast }
            }
        }
        return DevecoSummary(daily: daily, lastActivity: last)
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
