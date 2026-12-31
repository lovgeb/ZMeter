#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif
import Foundation
import XCTest
@testable import ZMeterCore

final class LocalRuntimeLogScannerTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)

    private func makeUTC() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-log-scanner-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeOMLXCollector(
        lmLogsDir: URL,
        omlxLogFile: URL,
        calendar: Calendar
    ) -> LocalRuntimeCollector {
        LocalRuntimeCollector(
            transport: { url, _ in
                guard url.port == 8000, url.path(percentEncoded: false) == "/status" else { return nil }
                return (Data(#"{"models":[{"id":"qwen","loaded":true}]}"#.utf8), 200)
            },
            lmStudioLogsDirectory: lmLogsDir,
            omlxLogFile: omlxLogFile,
            now: { self.fixedNow },
            calendar: calendar
        )
    }

    func testSymlinksAndFIFOsAreRejected() async throws {
        let dir = try makeTempDir()
        let calendar = makeUTC()
        let dayKey = LocalRuntimeLogParser.isoDayKey(for: fixedNow, calendar: calendar)
        let lmLogsDir = dir.appending(component: "lmstudio", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lmLogsDir, withIntermediateDirectories: true)
        let targets = [LocalRuntimeTarget(kind: .omlx, port: 8000, isMonitored: true)]

        let realFile = dir.appending(component: "real.log", directoryHint: .notDirectory)
        try Data("\(dayKey) 10:00:00 INFO total_tokens=500\n".utf8).write(to: realFile)
        let symlinkFile = dir.appending(component: "symlink.log", directoryHint: .notDirectory)
        try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: realFile)

        let symlinkCollector = makeOMLXCollector(lmLogsDir: lmLogsDir, omlxLogFile: symlinkFile, calendar: calendar)
        let symlinkResult = await symlinkCollector.poll(targets: targets)
        XCTAssertEqual(symlinkResult.first?.dailyTokens, 0)

        let fifoFile = dir.appending(component: "server.fifo", directoryHint: .notDirectory)
        XCTAssertEqual(mkfifo(fifoFile.path(percentEncoded: false), 0o600), 0)
        let fifoCollector = makeOMLXCollector(lmLogsDir: lmLogsDir, omlxLogFile: fifoFile, calendar: calendar)
        let fifoResult = await fifoCollector.poll(targets: targets)
        XCTAssertEqual(fifoResult.first?.dailyTokens, 0)
    }

    func testFileGrowingPastTwoMiBIsEvictedFromCache() async throws {
        let dir = try makeTempDir()
        let calendar = makeUTC()
        let dayKey = LocalRuntimeLogParser.isoDayKey(for: fixedNow, calendar: calendar)
        let lmLogsDir = dir.appending(component: "lmstudio", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lmLogsDir, withIntermediateDirectories: true)
        let targets = [LocalRuntimeTarget(kind: .omlx, port: 8000, isMonitored: true)]

        let growingFile = dir.appending(component: "growing.log", directoryHint: .notDirectory)
        try Data("\(dayKey) 10:00:00 INFO total_tokens=300\n".utf8).write(to: growingFile)
        let collector = makeOMLXCollector(lmLogsDir: lmLogsDir, omlxLogFile: growingFile, calendar: calendar)

        let validPoll = await collector.poll(targets: targets)
        XCTAssertEqual(validPoll.first?.dailyTokens, 300)

        let fileDescriptor = open(growingFile.path(percentEncoded: false), O_WRONLY)
        XCTAssertGreaterThanOrEqual(fileDescriptor, 0)
        XCTAssertEqual(ftruncate(fileDescriptor, off_t(LocalRuntimeLogParser.maxLogFileBytes + 1)), 0)
        close(fileDescriptor)

        let oversizedPoll = await collector.poll(targets: targets)
        XCTAssertEqual(oversizedPoll.first?.dailyTokens, 0)
    }

    func testSinglePassUTF8ScannerPrecedenceAndEdgeCases() {
        let day = "2026-03-10"
        let text = """
        [2026-03-09 23:59:59] total_tokens=999
          [\(day) 00:01:00] totalTokens=50 total_tokens=120
        continuation prompt_tokens=30 completion_tokens=70
        \(day) 00:02:00 total_tokens=0 prompt_tokens=500 completion_tokens=500
        \(day) 00:03:00 input_tokens: 11, generated_tokens: 19
        \(day) 00:04:00 total_tokens=999999999999999999999999999 totalTokens=45
        \(day) 00:05:00 prompt_tokens=10 prompt_tokens=999 output_tokens=15
        """
        let tokens = LocalRuntimeLogParser.parseDailyTokens(
            from: text,
            dayPrefix: day,
            fileMatchesDay: false
        )
        // 120 + (30+70) + 0 + (11+19) + 45 + (10+15) = 320
        XCTAssertEqual(tokens, 320)
    }

    func testTwoMiBLogFixtureSteadyStateAndIncrementalReadReduction() async throws {
        let dir = try makeTempDir()
        let calendar = makeUTC()
        let dayKey = LocalRuntimeLogParser.isoDayKey(for: fixedNow, calendar: calendar)
        let lmLogsDir = dir.appending(component: "lmstudio", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lmLogsDir, withIntermediateDirectories: true)

        let omlxFile = dir.appending(component: "two-mib-server.log", directoryHint: .notDirectory)
        let sampleLine = "\(dayKey) 12:00:00 INFO request id=0123456789abcdef total_tokens=10\n"
        let lineBytes = Array(sampleLine.utf8)
        let lineCount = 1_900_000 / lineBytes.count
        var fixture = Data()
        fixture.reserveCapacity(lineCount * lineBytes.count)
        for _ in 0 ..< lineCount {
            fixture.append(contentsOf: lineBytes)
        }
        try fixture.write(to: omlxFile)

        let collector = makeOMLXCollector(lmLogsDir: lmLogsDir, omlxLogFile: omlxFile, calendar: calendar)
        let targets = [LocalRuntimeTarget(kind: .omlx, port: 8000, isMonitored: true)]

        let initial = await collector.poll(targets: targets)
        XCTAssertEqual(initial.first?.dailyTokens, lineCount * 10)
        let metricsInitial = await collector.snapshotLogReadMetrics()
        XCTAssertEqual(metricsInitial.fullReads, 1)
        XCTAssertEqual(metricsInitial.totalBytesRead, Int64(fixture.count))

        let steady = await collector.poll(targets: targets)
        XCTAssertEqual(steady.first?.dailyTokens, lineCount * 10)
        let metricsSteady = await collector.snapshotLogReadMetrics()
        XCTAssertEqual(metricsSteady.cacheHits, 1)
        XCTAssertEqual(metricsSteady.totalBytesRead, Int64(fixture.count))

        let appendedLine = "\(dayKey) 12:01:00 INFO request total_tokens=77\n"
        let handle = try FileHandle(forWritingTo: omlxFile)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(appendedLine.utf8))

        let updated = await collector.poll(targets: targets)
        XCTAssertEqual(updated.first?.dailyTokens, lineCount * 10 + 77)
        let metricsUpdated = await collector.snapshotLogReadMetrics()
        XCTAssertEqual(metricsUpdated.incrementalReads, 1)
        XCTAssertEqual(
            metricsUpdated.totalBytesRead - metricsSteady.totalBytesRead,
            Int64(appendedLine.utf8.count)
        )
    }
}
