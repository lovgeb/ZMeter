import Foundation
import XCTest
@testable import ZMeterCore

final class LocalRuntimeProbeOptimizationTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)

    func testProbeOllamaRunsPSAndTagsConcurrently() async {
        let tracker = ConcurrentProbeTracker()
        let collector = LocalRuntimeCollector(
            now: { self.fixedNow },
            detailedTransport: { url, _ in
                let path = url.path(percentEncoded: false)
                tracker.enter(path)
                try? await Task.sleep(nanoseconds: 100_000_000)
                tracker.exit()
                switch path {
                case "/api/ps":
                    let json = #"{"models":[{"name":"qwen3:8b","size":1024,"size_vram":1024}]}"#
                    return .response(Data(json.utf8), 200)
                case "/api/tags":
                    let json = #"{"models":[{"name":"qwen3:8b"},{"name":"llama3.2:3b"},{"name":"gemma3:4b"}]}"#
                    return .response(Data(json.utf8), 200)
                default:
                    return .connectionFailed
                }
            }
        )

        let start = Date()
        let result = await collector.probeOllama(port: 11434, now: fixedNow)
        let elapsed = Date().timeIntervalSince(start)

        switch result {
        case let .success(snapshot):
            XCTAssertTrue(snapshot.isRunning)
            XCTAssertEqual(snapshot.loadedModels.map(\.name), ["qwen3:8b"])
            XCTAssertEqual(snapshot.availableModelCount, 3)
        case let .failure(reason):
            XCTFail("Expected Ollama probe success, got \(reason)")
        }

        XCTAssertEqual(Set(tracker.recordedPaths), ["/api/ps", "/api/tags"])
        XCTAssertEqual(tracker.maxConcurrent, 2, "Expected /api/ps and /api/tags to overlap concurrently")
        XCTAssertLessThan(
            elapsed,
            0.18,
            "Expected parallel Ollama probe (~100ms) rather than two sequential 100ms round-trips, got \(elapsed)s"
        )
    }

    func testProbeOllamaReturnsPSFailureReasonEvenWhenTagsSucceeds() async {
        let cases: [(LocalRuntimeTransportOutcome, LocalRuntimeStatusReason)] = [
            (.timedOut, .timedOut),
            (.connectionFailed, .stopped),
            (.invalidResponse, .invalidResponse),
            (.response(Data(), 503), .httpError(statusCode: 503)),
            (.response(Data("not-json".utf8), 200), .invalidResponse)
        ]

        for (psOutcome, expectedReason) in cases {
            let collector = LocalRuntimeCollector(
                now: { self.fixedNow },
                detailedTransport: { url, _ in
                    if url.path(percentEncoded: false) == "/api/ps" {
                        return psOutcome
                    }
                    return .response(Data(#"{"models":[{"name":"llama3.2:3b"}]}"#.utf8), 200)
                }
            )
            let result = await collector.probeOllama(port: 11434, now: fixedNow)
            XCTAssertEqual(result, .failure(expectedReason))
        }
    }

    func testProbeLMStudioAndOMLXSkipModelsFallbackOnTransportFailures() async {
        let cases: [(LocalRuntimeTransportOutcome, LocalRuntimeStatusReason)] = [
            (.timedOut, .timedOut),
            (.connectionFailed, .stopped),
            (.invalidResponse, .invalidResponse)
        ]

        for (outcome, expectedReason) in cases {
            let lmTracker = ConcurrentProbeTracker()
            let lmCollector = LocalRuntimeCollector(
                now: { self.fixedNow },
                detailedTransport: { url, _ in
                    lmTracker.record(url.path(percentEncoded: false))
                    return outcome
                }
            )
            let lmResult = await lmCollector.probeLMStudio(port: 1234, now: fixedNow)
            XCTAssertEqual(lmResult, .failure(expectedReason))
            XCTAssertEqual(lmTracker.recordedPaths, ["/api/v0/models"])

            let omlxTracker = ConcurrentProbeTracker()
            let omlxCollector = LocalRuntimeCollector(
                now: { self.fixedNow },
                detailedTransport: { url, _ in
                    omlxTracker.record(url.path(percentEncoded: false))
                    return outcome
                }
            )
            let omlxResult = await omlxCollector.probeOMLX(port: 8000, now: fixedNow)
            XCTAssertEqual(omlxResult, .failure(expectedReason))
            XCTAssertEqual(omlxTracker.recordedPaths, ["/status"])
        }
    }

    func testProbeLMStudioAndOMLXFallbackToV1ModelsOnNon2xxHTTP() async {
        let fallbackBody = Data(#"{"data":[{"id":"qwen-fallback"}]}"#.utf8)

        for statusCode in [404, 501] {
            let lmTracker = ConcurrentProbeTracker()
            let lmCollector = LocalRuntimeCollector(
                now: { self.fixedNow },
                detailedTransport: { url, _ in
                    let path = url.path(percentEncoded: false)
                    lmTracker.record(path)
                    if path == "/api/v0/models" {
                        return .response(Data(), statusCode)
                    }
                    return .response(fallbackBody, 200)
                }
            )
            let lmResult = await lmCollector.probeLMStudio(port: 1234, now: fixedNow)
            if case let .success(snapshot) = lmResult {
                XCTAssertEqual(snapshot.loadedModels.map(\.name), ["qwen-fallback"])
                XCTAssertEqual(snapshot.availableModelCount, 1)
            } else {
                XCTFail("Expected LM Studio fallback success for HTTP \(statusCode), got \(lmResult)")
            }
            XCTAssertEqual(lmTracker.recordedPaths, ["/api/v0/models", "/v1/models"])

            let omlxTracker = ConcurrentProbeTracker()
            let omlxCollector = LocalRuntimeCollector(
                now: { self.fixedNow },
                detailedTransport: { url, _ in
                    let path = url.path(percentEncoded: false)
                    omlxTracker.record(path)
                    if path == "/status" {
                        return .response(Data(), statusCode)
                    }
                    return .response(fallbackBody, 200)
                }
            )
            let omlxResult = await omlxCollector.probeOMLX(port: 8000, now: fixedNow)
            if case let .success(snapshot) = omlxResult {
                XCTAssertEqual(snapshot.loadedModels.map(\.name), ["qwen-fallback"])
                XCTAssertEqual(snapshot.availableModelCount, 1)
            } else {
                XCTFail("Expected oMLX fallback success for HTTP \(statusCode), got \(omlxResult)")
            }
            XCTAssertEqual(omlxTracker.recordedPaths, ["/status", "/v1/models"])
        }
    }

    func testProbeLMStudioAndOMLXPreservePreferredFailureReasonWhenBothHTTPFail() async {
        let lmCollector = LocalRuntimeCollector(
            now: { self.fixedNow },
            detailedTransport: { url, _ in
                if url.path(percentEncoded: false) == "/api/v0/models" {
                    return .response(Data(), 404)
                }
                return .response(Data(), 503)
            }
        )
        let lmFailure = await lmCollector.probeLMStudio(port: 1234, now: fixedNow)
        XCTAssertEqual(lmFailure, .failure(.httpError(statusCode: 503)))

        let omlxCollector = LocalRuntimeCollector(
            now: { self.fixedNow },
            detailedTransport: { url, _ in
                if url.path(percentEncoded: false) == "/status" {
                    return .response(Data(), 501)
                }
                return .connectionFailed
            }
        )
        let omlxFailure = await omlxCollector.probeOMLX(port: 8000, now: fixedNow)
        XCTAssertEqual(omlxFailure, .failure(.httpError(statusCode: 501)))
    }

    func testPollOverlapsReadDailyTokensWithHTTPProbingWhenRunning() async throws {
        let fixtures = try makeTempLogFixtures(for: fixedNow)
        defer { try? FileManager.default.removeItem(at: fixtures.tempDir) }

        var startedContinuation: AsyncStream<Void>.Continuation?
        let probeStarted = AsyncStream<Void> { startedContinuation = $0 }
        var releaseContinuation: AsyncStream<Void>.Continuation?
        let allowProbeFinish = AsyncStream<Void> { releaseContinuation = $0 }
        let signalStarted = startedContinuation
        let collector = LocalRuntimeCollector(
            lmStudioLogsDirectory: fixtures.lmLogsDir,
            omlxLogFile: fixtures.omlxLogFile,
            now: { self.fixedNow },
            calendar: fixtures.calendar,
            detailedTransport: { url, _ in
                signalStarted?.yield()
                signalStarted?.finish()
                for await _ in allowProbeFinish { break }
                if url.path(percentEncoded: false) == "/api/v0/models" {
                    return .response(Data(#"{"data":[{"id":"llama-3.3-70b","state":"loaded"}]}"#.utf8), 200)
                }
                return .connectionFailed
            }
        )

        let lmTarget = [LocalRuntimeTarget(kind: .lmstudio, port: 1234, isMonitored: true)]
        let pollTask = Task { await collector.poll(targets: lmTarget) }

        for await _ in probeStarted { break }
        let metricsWhileProbing = await collector.snapshotLogReadMetrics()
        XCTAssertEqual(
            metricsWhileProbing.executedOnLogQueueCount,
            1,
            "Expected readDailyTokens to execute on logQueue while HTTP probe is still in-flight"
        )
        releaseContinuation?.yield()
        releaseContinuation?.finish()

        let runningSnapshots = await pollTask.value
        XCTAssertEqual(runningSnapshots.first?.isRunning, true)
        XCTAssertEqual(runningSnapshots.first?.dailyTokens, 600)
    }

    func testPollPreservesOverlappedDailyTokensOnStoppedSnapshots() async throws {
        let fixtures = try makeTempLogFixtures(for: fixedNow)
        defer { try? FileManager.default.removeItem(at: fixtures.tempDir) }

        let stoppedCollector = LocalRuntimeCollector(
            lmStudioLogsDirectory: fixtures.lmLogsDir,
            omlxLogFile: fixtures.omlxLogFile,
            now: { self.fixedNow },
            calendar: fixtures.calendar,
            detailedTransport: { _, _ in .connectionFailed }
        )
        let targets = [
            LocalRuntimeTarget(kind: .lmstudio, port: 1234, isMonitored: true),
            LocalRuntimeTarget(kind: .omlx, port: 8000, isMonitored: true)
        ]
        let stoppedSnapshots = await stoppedCollector.poll(targets: targets)
        let lmStopped = stoppedSnapshots.first { $0.kind == .lmstudio }
        let omlxStopped = stoppedSnapshots.first { $0.kind == .omlx }
        XCTAssertEqual(lmStopped?.isRunning, false)
        XCTAssertEqual(lmStopped?.statusReason, .stopped)
        XCTAssertEqual(lmStopped?.dailyTokens, 600)
        XCTAssertEqual(omlxStopped?.isRunning, false)
        XCTAssertEqual(omlxStopped?.statusReason, .stopped)
        XCTAssertEqual(omlxStopped?.dailyTokens, 750)
    }
}

private extension LocalRuntimeProbeOptimizationTests {
    struct TempLogFixture {
        let tempDir: URL
        let lmLogsDir: URL
        let omlxLogFile: URL
        let calendar: Calendar
    }

    func makeTempLogFixtures(for now: Date) throws -> TempLogFixture {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-probe-opt-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let dayKey = LocalRuntimeLogParser.isoDayKey(for: now, calendar: calendar)

        let lmLogsDir = tempDir.appending(component: "lmstudio-logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lmLogsDir, withIntermediateDirectories: true)
        let lmLogFile = lmLogsDir.appending(component: "\(dayKey).log", directoryHint: .notDirectory)
        try Data("[\(dayKey) 10:15:00] total_tokens=600\n".utf8).write(to: lmLogFile)

        let omlxLogFile = tempDir.appending(component: "omlx-server.log", directoryHint: .notDirectory)
        try Data("\(dayKey) 12:05:00 INFO total_tokens=750\n".utf8).write(to: omlxLogFile)

        return TempLogFixture(
            tempDir: tempDir,
            lmLogsDir: lmLogsDir,
            omlxLogFile: omlxLogFile,
            calendar: calendar
        )
    }
}

private final class ConcurrentProbeTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []
    private var active = 0
    private var maxActive = 0

    var recordedPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return paths
    }

    var maxConcurrent: Int {
        lock.lock()
        defer { lock.unlock() }
        return maxActive
    }

    func record(_ path: String) {
        lock.lock()
        paths.append(path)
        lock.unlock()
    }

    func enter(_ path: String) {
        lock.lock()
        paths.append(path)
        active += 1
        if active > maxActive {
            maxActive = active
        }
        lock.unlock()
    }

    func exit() {
        lock.lock()
        active -= 1
        lock.unlock()
    }
}
