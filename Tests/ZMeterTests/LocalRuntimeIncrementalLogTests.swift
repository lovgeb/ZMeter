import Foundation
import XCTest
@testable import ZMeterCore

final class LocalRuntimeIncrementalLogTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)

    func testUnchangedLogsSkipFileReadsAcrossRepeatedPolls() async throws {
        let dir = try makeTempDir()
        let calendar = makeUTC()
        let dayKey = LocalRuntimeLogParser.isoDayKey(for: fixedNow, calendar: calendar)

        let lmLogsDir = dir.appending(component: "lmstudio", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lmLogsDir, withIntermediateDirectories: true)
        let lmFile = lmLogsDir.appending(component: "\(dayKey).log", directoryHint: .notDirectory)
        try Data("[\(dayKey) 10:00:00] total_tokens=400\n".utf8).write(to: lmFile)

        let omlxFile = dir.appending(component: "server.log", directoryHint: .notDirectory)
        try Data("\(dayKey) 10:05:00 INFO total_tokens=650\n".utf8).write(to: omlxFile)

        let collector = makeCollector(
            lmLogsDir: lmLogsDir,
            omlxLogFile: omlxFile,
            calendar: calendar,
            now: { self.fixedNow }
        )
        let targets = [
            LocalRuntimeTarget(kind: .lmstudio, port: 1234, isMonitored: true),
            LocalRuntimeTarget(kind: .omlx, port: 8000, isMonitored: true)
        ]

        let first = await collector.poll(targets: targets)
        XCTAssertEqual(first.first { $0.kind == .lmstudio }?.dailyTokens, 400)
        XCTAssertEqual(first.first { $0.kind == .omlx }?.dailyTokens, 650)

        let metricsAfterFirst = await collector.snapshotLogReadMetrics()
        XCTAssertEqual(metricsAfterFirst.fullReads, 2)
        XCTAssertEqual(metricsAfterFirst.cacheHits, 0)
        XCTAssertEqual(metricsAfterFirst.executedOnLogQueueCount, 2)
        XCTAssertEqual(metricsAfterFirst.executedOffLogQueueCount, 0)

        let second = await collector.poll(targets: targets)
        XCTAssertEqual(second.first { $0.kind == .lmstudio }?.dailyTokens, 400)
        XCTAssertEqual(second.first { $0.kind == .omlx }?.dailyTokens, 650)

        let metricsAfterSecond = await collector.snapshotLogReadMetrics()
        XCTAssertEqual(metricsAfterSecond.cacheHits, 2)
        XCTAssertEqual(metricsAfterSecond.fullReads, metricsAfterFirst.fullReads)
        XCTAssertEqual(metricsAfterSecond.incrementalReads, 0)
        XCTAssertEqual(metricsAfterSecond.totalBytesRead, metricsAfterFirst.totalBytesRead)
        XCTAssertEqual(metricsAfterSecond.executedOnLogQueueCount, 4)
        XCTAssertEqual(metricsAfterSecond.executedOffLogQueueCount, 0)
    }

    func testIncrementalAppendWithAndWithoutTrailingNewline() async throws {
        let dir = try makeTempDir()
        let calendar = makeUTC()
        let dayKey = LocalRuntimeLogParser.isoDayKey(for: fixedNow, calendar: calendar)
        let lmLogsDir = dir.appending(component: "lmstudio", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lmLogsDir, withIntermediateDirectories: true)

        let omlxFile = dir.appending(component: "server.log", directoryHint: .notDirectory)
        let line1 = "\(dayKey) 10:00:00 INFO total_tokens=100\n"
        let partialLine2 = "\(dayKey) 10:01:00 INFO total_tokens=20"
        try Data((line1 + partialLine2).utf8).write(to: omlxFile)

        let collector = makeCollector(
            lmLogsDir: lmLogsDir,
            omlxLogFile: omlxFile,
            calendar: calendar,
            now: { self.fixedNow }
        )
        let targets = [LocalRuntimeTarget(kind: .omlx, port: 8000, isMonitored: true)]

        let poll1 = await collector.poll(targets: targets)
        XCTAssertEqual(poll1.first?.dailyTokens, 120)
        let metrics1 = await collector.snapshotLogReadMetrics()

        let append1 = "0\n\(dayKey) 10:02:00 INFO prompt_tokens=40 completion_tokens=60"
        try append(append1, to: omlxFile)

        let poll2 = await collector.poll(targets: targets)
        XCTAssertEqual(poll2.first?.dailyTokens, 400)
        let metrics2 = await collector.snapshotLogReadMetrics()
        XCTAssertEqual(metrics2.incrementalReads, 1)
        XCTAssertEqual(metrics2.fullReads, metrics1.fullReads)
        XCTAssertEqual(
            metrics2.totalBytesRead - metrics1.totalBytesRead,
            Int64((partialLine2 + append1).utf8.count)
        )

        let poll3 = await collector.poll(targets: targets)
        XCTAssertEqual(poll3.first?.dailyTokens, 400)
        let metrics3 = await collector.snapshotLogReadMetrics()
        XCTAssertEqual(metrics3.cacheHits, 1)
        XCTAssertEqual(metrics3.totalBytesRead, metrics2.totalBytesRead)

        let append2 = "\n\(dayKey) 10:03:00 INFO total_tokens=50\n"
        try append(append2, to: omlxFile)

        let poll4 = await collector.poll(targets: targets)
        XCTAssertEqual(poll4.first?.dailyTokens, 450)
        let metrics4 = await collector.snapshotLogReadMetrics()
        XCTAssertEqual(metrics4.incrementalReads, 2)
    }

    func testDateInheritanceAcrossIncrementalAppends() async throws {
        let dir = try makeTempDir()
        let calendar = makeUTC()
        let dayKey = LocalRuntimeLogParser.isoDayKey(for: fixedNow, calendar: calendar)
        let lmLogsDir = dir.appending(component: "lmstudio", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lmLogsDir, withIntermediateDirectories: true)

        let omlxFile = dir.appending(component: "server.log", directoryHint: .notDirectory)
        try Data("\(dayKey) 09:00:00 INFO total_tokens=100\n".utf8).write(to: omlxFile)

        let collector = makeCollector(
            lmLogsDir: lmLogsDir,
            omlxLogFile: omlxFile,
            calendar: calendar,
            now: { self.fixedNow }
        )
        let targets = [LocalRuntimeTarget(kind: .omlx, port: 8000, isMonitored: true)]

        let first = await collector.poll(targets: targets)
        XCTAssertEqual(first.first?.dailyTokens, 100)

        try append("continuation prompt_tokens=25 completion_tokens=75\n", to: omlxFile)
        let second = await collector.poll(targets: targets)
        XCTAssertEqual(second.first?.dailyTokens, 200)
    }

    func testTruncationAndInodeRotationResetOffsets() async throws {
        let dir = try makeTempDir()
        let calendar = makeUTC()
        let dayKey = LocalRuntimeLogParser.isoDayKey(for: fixedNow, calendar: calendar)
        let lmLogsDir = dir.appending(component: "lmstudio", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lmLogsDir, withIntermediateDirectories: true)

        let omlxFile = dir.appending(component: "server.log", directoryHint: .notDirectory)
        let initial = "\(dayKey) 10:00:00 INFO total_tokens=600\n\(dayKey) 10:01:00 INFO total_tokens=400\n"
        try Data(initial.utf8).write(to: omlxFile)

        let collector = makeCollector(
            lmLogsDir: lmLogsDir,
            omlxLogFile: omlxFile,
            calendar: calendar,
            now: { self.fixedNow }
        )
        let targets = [LocalRuntimeTarget(kind: .omlx, port: 8000, isMonitored: true)]

        let first = await collector.poll(targets: targets)
        XCTAssertEqual(first.first?.dailyTokens, 1000)

        try Data("\(dayKey) 10:02:00 INFO total_tokens=250\n".utf8).write(to: omlxFile)
        let afterTruncate = await collector.poll(targets: targets)
        XCTAssertEqual(afterTruncate.first?.dailyTokens, 250)

        let rotatedURL = dir.appending(component: "server.log.1", directoryHint: .notDirectory)
        try FileManager.default.moveItem(at: omlxFile, to: rotatedURL)
        let replacement = "\(dayKey) 10:03:00 INFO a total_tokens=150\n\(dayKey) 10:04:00 INFO b total_tokens=200\n"
        try Data(replacement.utf8).write(to: omlxFile)

        let afterRotation = await collector.poll(targets: targets)
        XCTAssertEqual(afterRotation.first?.dailyTokens, 350)
        let metrics = await collector.snapshotLogReadMetrics()
        XCTAssertEqual(metrics.fullReads, 3)
    }

    func testMidnightRolloverAndRecentFilePruning() async throws {
        let dir = try makeTempDir()
        let calendar = makeUTC()
        let day1 = fixedNow
        let day2 = day1.addingTimeInterval(24 * 60 * 60)
        let day1Key = LocalRuntimeLogParser.isoDayKey(for: day1, calendar: calendar)
        let day2Key = LocalRuntimeLogParser.isoDayKey(for: day2, calendar: calendar)

        let lmLogsDir = dir.appending(component: "lmstudio", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lmLogsDir, withIntermediateDirectories: true)
        let lmDay1 = lmLogsDir.appending(component: "\(day1Key).log", directoryHint: .notDirectory)
        try Data("[\(day1Key) 23:55:00] total_tokens=900\n".utf8).write(to: lmDay1)
        let omlxFile = dir.appending(component: "server.log", directoryHint: .notDirectory)
        try Data("\(day1Key) 23:55:00 INFO total_tokens=500\n".utf8).write(to: omlxFile)

        let clock = MutableTestClock(now: day1)
        let collector = makeCollector(
            lmLogsDir: lmLogsDir,
            omlxLogFile: omlxFile,
            calendar: calendar,
            now: { clock.current }
        )
        let targets = [
            LocalRuntimeTarget(kind: .lmstudio, port: 1234, isMonitored: true),
            LocalRuntimeTarget(kind: .omlx, port: 8000, isMonitored: true)
        ]

        let pollDay1 = await collector.poll(targets: targets)
        XCTAssertEqual(pollDay1.first { $0.kind == .lmstudio }?.dailyTokens, 900)
        XCTAssertEqual(pollDay1.first { $0.kind == .omlx }?.dailyTokens, 500)

        clock.set(day2)
        try append("\(day2Key) 00:05:00 INFO total_tokens=175\n", to: omlxFile)
        let pollDay2 = await collector.poll(targets: targets)
        XCTAssertEqual(pollDay2.first { $0.kind == .lmstudio }?.dailyTokens, 0)
        XCTAssertEqual(pollDay2.first { $0.kind == .omlx }?.dailyTokens, 175)

        let metrics = await collector.snapshotLogReadMetrics()
        XCTAssertEqual(metrics.cachedFileCount, 1)
    }
}

private extension LocalRuntimeIncrementalLogTests {
    func makeUTC() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }

    func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-incremental-log-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    func append(_ text: String, to fileURL: URL) throws {
        let handle = try FileHandle(forWritingTo: fileURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    func makeCollector(
        lmLogsDir: URL,
        omlxLogFile: URL,
        calendar: Calendar,
        now: @escaping @Sendable () -> Date
    ) -> LocalRuntimeCollector {
        LocalRuntimeCollector(
            transport: { url, _ in Self.mockResponse(for: url) },
            lmStudioLogsDirectory: lmLogsDir,
            omlxLogFile: omlxLogFile,
            now: now,
            calendar: calendar
        )
    }

    static func mockResponse(for url: URL) -> (Data, Int)? {
        switch (url.port, url.path(percentEncoded: false)) {
        case (1234, "/api/v0/models"):
            let json = #"{"data":[{"id":"llama-3.3-70b","state":"loaded"}]}"#
            return (Data(json.utf8), 200)
        case (8000, "/status"):
            let json = #"{"models":[{"id":"qwen","loaded":true}]}"#
            return (Data(json.utf8), 200)
        default:
            return nil
        }
    }
}

private final class MutableTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date

    init(now: Date) {
        date = now
    }

    var current: Date {
        lock.lock()
        defer { lock.unlock() }
        return date
    }

    func set(_ newDate: Date) {
        lock.lock()
        date = newDate
        lock.unlock()
    }
}
