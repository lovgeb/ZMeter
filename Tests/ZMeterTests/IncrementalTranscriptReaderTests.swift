import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class IncrementalTranscriptReaderTests: XCTestCase {
    let anchor = Date(timeIntervalSince1970: 1_760_000_000)

    func testAutoClawWarmIdleRefreshAndAPFSAppendParity() throws {
        let fixture = try makeAutoClawTwoRunFixture()
        var currentNow = anchor
        let reader = AutoClawReader(traceRoots: [fixture.root], cacheName: nil, coldReconciliationInterval: 3600)
        reader.nowProvider = { currentNow }

        let first = reader.summarySync()
        XCTAssertGreaterThan(first.dailyRevision, 0)
        XCTAssertEqual(reader.summaryMergeCount, 1)
        XCTAssertEqual(reader.lastScanStats.filesStatted, 2)
        XCTAssertEqual(first.currentHour?.tokens, 30)

        let idle = reader.summarySync()
        XCTAssertEqual(idle, first)
        XCTAssertEqual(idle.dailyRevision, first.dailyRevision)
        XCTAssertEqual(reader.lastScanStats.directoriesVisited, 0)
        XCTAssertEqual(reader.lastScanStats.hotPathsRestatted, 1)
        XCTAssertEqual(reader.lastScanStats.filesStatted, 1)
        XCTAssertEqual(reader.lastScanStats.filesParsed, 0)
        XCTAssertEqual(reader.lastScanStats.summaryMerges, 0)

        let appendTime = anchor.addingTimeInterval(-30)
        try appendLine(autoClawLine(at: appendTime, input: 40, output: 10), to: fixture.hotFile, mtime: appendTime)
        try setMtime(fixture.hotTime, for: fixture.hotRun)
        try setMtime(fixture.hotTime, for: fixture.tracesDir)

        let afterAppend = reader.summarySync()
        XCTAssertEqual(reader.lastScanStats.directoriesVisited, 0)
        XCTAssertEqual(reader.lastScanStats.filesParsed, 1)
        XCTAssertGreaterThan(afterAppend.dailyRevision, first.dailyRevision)
        XCTAssertEqual(afterAppend, coldStartAutoClaw(root: fixture.root, now: currentNow))

        let revisionBeforeRollover = afterAppend.dailyRevision
        let mergesBeforeRollover = reader.summaryMergeCount
        currentNow = anchor.addingTimeInterval(3600)
        let afterRollover = reader.summarySync()
        XCTAssertNil(afterRollover.currentHour)
        XCTAssertEqual(afterRollover.dailyRevision, revisionBeforeRollover)
        XCTAssertEqual(reader.summaryMergeCount, mergesBeforeRollover)
        XCTAssertEqual(afterRollover, coldStartAutoClaw(root: fixture.root, now: currentNow))
    }

    func testAutoClawNewRunCreationAndDeletionParity() throws {
        let fixture = try makeAutoClawTwoRunFixture()
        let reader = AutoClawReader(traceRoots: [fixture.root], cacheName: nil, coldReconciliationInterval: 3600)
        reader.nowProvider = { self.anchor }
        _ = reader.summarySync()

        let newRun = fixture.tracesDir.appending(component: "run-new", directoryHint: .isDirectory)
        let newFile = newRun.appending(component: "transcript-new.jsonl")
        let newTime = anchor.addingTimeInterval(-10)
        try writeTranscript(at: newFile, lines: [autoClawLine(at: newTime, input: 60, output: 40)], mtime: newTime)
        try setMtime(newTime, for: newRun)
        try setMtime(newTime, for: fixture.tracesDir)

        let afterNewRun = reader.summarySync()
        XCTAssertEqual(afterNewRun, coldStartAutoClaw(root: fixture.root, now: anchor))

        try FileManager.default.removeItem(at: newRun)
        try setMtime(anchor.addingTimeInterval(-5), for: fixture.tracesDir)
        let afterDelete = reader.summarySync()
        XCTAssertEqual(afterDelete, coldStartAutoClaw(root: fixture.root, now: anchor))
    }

    func testAutoClawColdReconciliationSweepAndTimeZoneChange() throws {
        let root = try makeTempDir()
        var currentNow = anchor
        var currentTimeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let coldTime = anchor.addingTimeInterval(-48 * 3600)

        let tracesDir = root.appending(path: "acc1/runtime/traces", directoryHint: .isDirectory)
        let coldRun = tracesDir.appending(component: "run-cold", directoryHint: .isDirectory)
        let coldFile = coldRun.appending(component: "transcript-cold.jsonl")
        try writeTranscript(at: coldFile, lines: [autoClawLine(at: coldTime, input: 100, output: 50)], mtime: coldTime)
        try setMtime(coldTime, for: coldRun)
        try setMtime(coldTime, for: tracesDir)
        try setMtime(coldTime, for: root)

        let reader = AutoClawReader(traceRoots: [root], cacheName: nil, coldReconciliationInterval: 600)
        reader.nowProvider = { currentNow }
        reader.timeZoneProvider = { currentTimeZone }
        let initial = reader.summarySync()

        let resumedTime = anchor.addingTimeInterval(-60)
        try appendLine(autoClawLine(at: resumedTime, input: 30, output: 20), to: coldFile, mtime: resumedTime)
        try setMtime(coldTime, for: coldRun)
        try setMtime(coldTime, for: tracesDir)

        currentNow = anchor.addingTimeInterval(60)
        XCTAssertEqual(reader.summarySync().dailyRevision, initial.dailyRevision)
        XCTAssertEqual(reader.lastScanStats.coldReconciliationSweeps, 0)

        currentNow = anchor.addingTimeInterval(700)
        let swept = reader.summarySync()
        XCTAssertEqual(reader.lastScanStats.coldReconciliationSweeps, 1)
        XCTAssertGreaterThan(swept.dailyRevision, initial.dailyRevision)
        XCTAssertEqual(swept, coldStartAutoClaw(root: root, now: currentNow, timeZone: currentTimeZone))

        currentTimeZone = try XCTUnwrap(TimeZone(identifier: "Pacific/Honolulu"))
        let afterTZ = reader.summarySync()
        XCTAssertGreaterThan(afterTZ.dailyRevision, swept.dailyRevision)
        XCTAssertEqual(afterTZ, coldStartAutoClaw(root: root, now: currentNow, timeZone: currentTimeZone))
    }
}

@MainActor
extension IncrementalTranscriptReaderTests {
    func testStoreSkipsSnapshotRebuildWhenAutoClawRevisionUnchanged() throws {
        let store = try makeTestStore(now: anchor)
        let activeTime = anchor.addingTimeInterval(-60)
        let first = AutoClawSummary(
            daily: ["2025-10-10": ["zai_auto": DayModelUsage(messages: 1, input: 100)]],
            lastActivity: activeTime,
            lastWrite: activeTime,
            currentHour: ReaderHourStats(tokens: 100, messages: 1),
            dailyRevision: 5
        )
        store.applyAutoClawSummary(first)
        XCTAssertTrue(store.pendingSnapshotRebuild)
        store.flushUpdates()
        XCTAssertFalse(store.pendingSnapshotRebuild)

        let sameRevision = AutoClawSummary(
            daily: ["2025-10-10": ["zai_auto": DayModelUsage(messages: 99, input: 999)]],
            lastActivity: activeTime,
            lastWrite: activeTime,
            currentHour: ReaderHourStats(tokens: 100, messages: 1),
            dailyRevision: 5
        )
        store.applyAutoClawSummary(sameRevision)
        XCTAssertFalse(store.pendingSnapshotRebuild)
        XCTAssertFalse(store.hasPendingFlush)

        let rollover = AutoClawSummary(
            daily: first.daily, lastActivity: activeTime, lastWrite: activeTime, currentHour: nil, dailyRevision: 5
        )
        store.applyAutoClawSummary(rollover)
        XCTAssertFalse(store.pendingSnapshotRebuild)
        XCTAssertTrue(store.hasPendingFlush)
        store.flushUpdates()

        let nextRevision = AutoClawSummary(
            daily: ["2025-10-10": ["zai_auto": DayModelUsage(messages: 2, input: 200)]],
            lastActivity: activeTime, lastWrite: activeTime, currentHour: nil, dailyRevision: 6
        )
        store.applyAutoClawSummary(nextRevision)
        XCTAssertTrue(store.pendingSnapshotRebuild)
    }

    func testStoreSkipsSnapshotRebuildWhenAntigravityRevisionUnchanged() throws {
        let store = try makeTestStore(now: anchor)
        let activeTime = anchor.addingTimeInterval(-60)
        let first = AntigravitySummary(
            daily: ["2025-10-10": ["gemini-live": DayModelUsage(messages: 1, input: 100)]],
            lastActivity: activeTime,
            lastWrite: activeTime,
            currentHour: ReaderHourStats(tokens: 100, messages: 1),
            liveModels: ["gemini-live"],
            dailyRevision: 3
        )
        store.applyAntigravitySummary(first)
        XCTAssertTrue(store.pendingSnapshotRebuild)
        store.flushUpdates()

        let sameRevision = AntigravitySummary(
            daily: ["2025-10-10": ["gemini-live": DayModelUsage(messages: 88, input: 888)]],
            lastActivity: activeTime,
            lastWrite: activeTime,
            currentHour: ReaderHourStats(tokens: 100, messages: 1),
            liveModels: ["gemini-live"],
            dailyRevision: 3
        )
        store.applyAntigravitySummary(sameRevision)
        XCTAssertFalse(store.pendingSnapshotRebuild)
        XCTAssertFalse(store.hasPendingFlush)

        let liveCleared = AntigravitySummary(
            daily: first.daily, lastActivity: activeTime, lastWrite: activeTime,
            currentHour: first.currentHour, liveModels: [], dailyRevision: 3
        )
        store.applyAntigravitySummary(liveCleared)
        XCTAssertFalse(store.pendingSnapshotRebuild)
        XCTAssertTrue(store.hasPendingFlush)
        store.flushUpdates()

        let nextRevision = AntigravitySummary(
            daily: ["2025-10-10": ["gemini-live": DayModelUsage(messages: 2, input: 200)]],
            lastActivity: activeTime, lastWrite: activeTime,
            currentHour: first.currentHour, liveModels: [], dailyRevision: 4
        )
        store.applyAntigravitySummary(nextRevision)
        XCTAssertTrue(store.pendingSnapshotRebuild)
    }

    func makeTestStore(now: Date) throws -> Store {
        let suiteName = "com.zmeter.tests.incremental.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        let store = Store(defaults: defaults, now: { now })
        let emptyGraph = GraphJSON(summary: GraphJSON.Summary(totalTokens: 0), contributions: [])
        store.snapshot = SnapshotBuilder.build(from: emptyGraph, now: now)
        return store
    }
}

struct AutoClawTwoRunFixture {
    let root: URL
    let tracesDir: URL
    let hotRun: URL
    let hotFile: URL
    let hotTime: Date
}

extension IncrementalTranscriptReaderTests {
    func makeAutoClawTwoRunFixture() throws -> AutoClawTwoRunFixture {
        let root = try makeTempDir()
        let hotTime = anchor.addingTimeInterval(-120)
        let coldTime = anchor.addingTimeInterval(-48 * 3600)
        let tracesDir = root.appending(path: "acc1/runtime/traces", directoryHint: .isDirectory)
        let coldRun = tracesDir.appending(component: "run-cold", directoryHint: .isDirectory)
        let hotRun = tracesDir.appending(component: "run-hot", directoryHint: .isDirectory)
        let coldFile = coldRun.appending(component: "transcript-cold.jsonl")
        let hotFile = hotRun.appending(component: "transcript-hot.jsonl")

        try writeTranscript(at: coldFile, lines: [autoClawLine(at: coldTime, input: 100, output: 50)], mtime: coldTime)
        try setMtime(coldTime, for: coldRun)
        try writeTranscript(at: hotFile, lines: [autoClawLine(at: hotTime, input: 20, output: 10)], mtime: hotTime)
        try setMtime(hotTime, for: hotRun)
        try setMtime(hotTime, for: tracesDir)
        try setMtime(hotTime, for: root)
        return AutoClawTwoRunFixture(
            root: root,
            tracesDir: tracesDir,
            hotRun: hotRun,
            hotFile: hotFile,
            hotTime: hotTime
        )
    }

    func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "IncrementalReaderTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func utcISOString(for date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    func autoClawLine(at date: Date, input: Int, output: Int) -> String {
        let iso = utcISOString(for: date)
        let usage = "\"input\":\(input),\"output\":\(output),\"cacheRead\":0,\"cacheWrite\":0"
        return "{\"entryType\":\"assistant\",\"committedAt\":\"\(iso)\","
            + "\"payload\":{\"data\":{\"model\":{\"model\":\"zai_auto\"},\"usage\":{\(usage)}}}}"
    }

    func antigravityLine(at date: Date, model: String, input: Int, output: Int) -> String {
        let iso = utcISOString(for: date)
        return "{\"created_at\":\"\(iso)\",\"model\":\"\(model)\","
            + "\"input_tokens\":\(input),\"output_tokens\":\(output),\"cache_read_tokens\":0}"
    }

    func writeTranscript(at url: URL, lines: [String], mtime: Date) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        try setMtime(mtime, for: url)
    }

    func appendLine(_ line: String, to url: URL, mtime: Date) throws {
        let handle = try FileHandle(forUpdating: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((line + "\n").utf8))
        try handle.close()
        try setMtime(mtime, for: url)
    }

    func setMtime(_ date: Date, for url: URL) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: date],
            ofItemAtPath: url.path(percentEncoded: false)
        )
    }

    func coldStartAutoClaw(root: URL, now: Date, timeZone: TimeZone = Calendar.current.timeZone) -> AutoClawSummary {
        let reader = AutoClawReader(traceRoots: [root], cacheName: nil)
        reader.nowProvider = { now }
        reader.timeZoneProvider = { timeZone }
        return reader.summarySync()
    }

    func coldStartAntigravity(
        brain: URL,
        manifest: URL,
        summariesDB: URL,
        now: Date,
        timeZone: TimeZone = Calendar.current.timeZone
    ) -> AntigravitySummary {
        let reader = AntigravityReader(
            brainRoot: brain, manifestURL: manifest, summariesDBURL: summariesDB, cacheName: nil
        )
        reader.nowProvider = { now }
        reader.timeZoneProvider = { timeZone }
        return reader.summarySync()
    }
}
