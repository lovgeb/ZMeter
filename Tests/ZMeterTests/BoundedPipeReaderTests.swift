import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class BoundedPipeReaderTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "BoundedPipeReaderTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeIsolatedUserDefaults() throws -> UserDefaults {
        let suiteName = "BoundedPipeReaderTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return defaults
    }

    private func makeExecutableScript(in dir: URL, name: String, contents: String) throws -> URL {
        let url = dir.appending(component: name)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try contents.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: url.path(percentEncoded: false)
        )
        return url
    }

    func testBoundedPipeReaderUnderExactAndOverLimit() throws {
        let underPipe = Pipe()
        try underPipe.fileHandleForWriting.write(contentsOf: Data("abcdef".utf8))
        try underPipe.fileHandleForWriting.close()
        let under = try BoundedPipeReader.readUpToLimit(
            from: underPipe.fileHandleForReading,
            maxBytes: 10,
            chunkSize: 4,
            drainOnLimit: false
        )
        XCTAssertEqual(under.data, Data("abcdef".utf8))
        XCTAssertFalse(under.truncated)

        let exactPipe = Pipe()
        let exactPayload = Data(repeating: 0x41, count: 10)
        try exactPipe.fileHandleForWriting.write(contentsOf: exactPayload)
        try exactPipe.fileHandleForWriting.close()
        let exact = try BoundedPipeReader.readUpToLimit(
            from: exactPipe.fileHandleForReading,
            maxBytes: 10,
            chunkSize: 4,
            drainOnLimit: false
        )
        XCTAssertEqual(exact.data, exactPayload)
        XCTAssertFalse(exact.truncated)

        let overPipe = Pipe()
        try overPipe.fileHandleForWriting.write(contentsOf: Data(repeating: 0x42, count: 25))
        try overPipe.fileHandleForWriting.close()
        let over = try BoundedPipeReader.readUpToLimit(
            from: overPipe.fileHandleForReading,
            maxBytes: 10,
            chunkSize: 4,
            drainOnLimit: false
        )
        XCTAssertEqual(over.data.count, 10)
        XCTAssertTrue(over.truncated)
    }

    func testBoundedPipeReaderDrainsExcessWithoutDeadlock() throws {
        let pipe = Pipe()
        let writerFinished = expectation(description: "writer completes large payload")
        DispatchQueue.global(qos: .utility).async {
            let chunk = Data(repeating: 0x45, count: 16 * 1024)
            for _ in 0 ..< 16 {
                try? pipe.fileHandleForWriting.write(contentsOf: chunk)
            }
            try? pipe.fileHandleForWriting.close()
            writerFinished.fulfill()
        }

        let result = try BoundedPipeReader.readUpToLimit(
            from: pipe.fileHandleForReading,
            maxBytes: 1024,
            chunkSize: 4096,
            drainOnLimit: true
        )
        wait(for: [writerFinished], timeout: 5)
        XCTAssertEqual(result.data.count, 1024)
        XCTAssertTrue(result.truncated)
    }

    func testLoginShellRunnerOutputCapTermination() {
        let withinCap = LoginShellRunner.run("printf 'within-cap'", timeout: 5, maxOutputBytes: 1024)
        XCTAssertNotNil(withinCap)

        let floodStart = Date()
        let floodResult = LoginShellRunner.run(
            "while :; do printf '0123456789abcdef'; done",
            timeout: 10,
            killGracePeriod: 0.2,
            maxOutputBytes: 4096
        )
        let floodElapsed = Date().timeIntervalSince(floodStart)
        XCTAssertNil(floodResult)
        XCTAssertLessThan(floodElapsed, 3.0)

        let trappedStart = Date()
        let trappedResult = LoginShellRunner.run(
            "trap '' TERM; while :; do printf '0123456789abcdef'; done",
            timeout: 10,
            killGracePeriod: 0.15,
            maxOutputBytes: 1024
        )
        let trappedElapsed = Date().timeIntervalSince(trappedStart)
        XCTAssertNil(trappedResult)
        XCTAssertLessThan(trappedElapsed, 3.0)
    }

    func testTokscaleServiceRunCommandBoundedStdout() throws {
        let tempDir = try makeTempDir()
        let okScript = try makeExecutableScript(
            in: tempDir,
            name: "ok.sh",
            contents: "#!/bin/sh\nprintf '{\"ok\":true}'\n"
        ).path(percentEncoded: false)
        let floodScript = try makeExecutableScript(
            in: tempDir,
            name: "flood.sh",
            contents: "#!/bin/sh\ntrap '' TERM; while :; do printf '0123456789abcdef'; done\n"
        ).path(percentEncoded: false)
        let service = TokscaleService(maxStdoutBytes: 2048, maxStderrBytes: 512, killGracePeriod: 0.15)

        let okData = try service.runCommand(argv: [okScript], extraEnvironment: [:], timeout: 5, toolLabel: "tokscale")
        XCTAssertEqual(String(bytes: okData, encoding: .utf8), #"{"ok":true}"#)

        let start = Date()
        XCTAssertThrowsError(
            try service.runCommand(argv: [floodScript], extraEnvironment: [:], timeout: 10, toolLabel: "tokscale")
        ) { error in
            XCTAssertEqual(error as? TokscaleError, .outputLimitExceeded(tool: "tokscale", limitBytes: 2048))
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3.0)
    }

    func testTokscaleServiceRunCommandBoundedStderr() throws {
        let tempDir = try makeTempDir()
        let noisyOkScript = try makeExecutableScript(
            in: tempDir,
            name: "noisy-ok.sh",
            contents: "#!/bin/sh\nhead -c 200000 /dev/zero | tr '\\0' 'e' >&2; printf '{\"ok\":true}'\n"
        ).path(percentEncoded: false)
        let noisyFailScript = try makeExecutableScript(
            in: tempDir,
            name: "noisy-fail.sh",
            contents: "#!/bin/sh\nhead -c 200000 /dev/zero | tr '\\0' 'x' >&2; exit 2\n"
        ).path(percentEncoded: false)
        let service = TokscaleService(maxStdoutBytes: 16384, maxStderrBytes: 512, killGracePeriod: 0.15)

        let okData = try service.runCommand(
            argv: [noisyOkScript],
            extraEnvironment: [:],
            timeout: 10,
            toolLabel: "tokscale"
        )
        XCTAssertEqual(String(bytes: okData, encoding: .utf8), #"{"ok":true}"#)

        XCTAssertThrowsError(
            try service.runCommand(argv: [noisyFailScript], extraEnvironment: [:], timeout: 10, toolLabel: "tokscale")
        ) { error in
            guard case let .executionFailed(exitCode, message) = error as? TokscaleError else {
                return XCTFail("Expected executionFailed, got \(error)")
            }
            XCTAssertEqual(exitCode, 2)
            XCTAssertTrue(message.hasSuffix(TokscaleService.stderrTruncationMarker))
            XCTAssertLessThanOrEqual(
                message.utf8.count,
                512 + TokscaleService.stderrTruncationMarker.utf8.count
            )
            let scanError = ScanError.from(error, chinese: false)
            XCTAssertTrue(scanError.technicalDetails?.hasSuffix(TokscaleService.stderrTruncationMarker) == true)
            XCTAssertLessThanOrEqual(scanError.technicalDetails?.utf8.count ?? 0, 600)
        }
    }

    func testTokscaleServiceDoesNotRetryOnOutputLimitExceeded() throws {
        let tempDir = try makeTempDir()
        let fakeBin = try makeExecutableScript(
            in: tempDir,
            name: "fake-omp",
            contents: "#!/bin/sh\nexit 0\n"
        ).path(percentEncoded: false)
        let defaults = try makeIsolatedUserDefaults()
        var invocations = 0
        let service = TokscaleService(
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [fakeBin],
            agyCandidatePaths: [],
            shellWhichProvider: { _ in nil },
            commandRunner: { _, _, _, toolLabel in
                invocations += 1
                throw TokscaleError.outputLimitExceeded(tool: toolLabel, limitBytes: 1024)
            }
        )

        let done = expectation(description: "fetchQuota finishes")
        service.fetchQuota { _ in done.fulfill() }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(invocations, 1)
    }

    @MainActor
    func testTokscaleErrorOutputLimitExceededLocalizationAndCategory() {
        let error = TokscaleError.outputLimitExceeded(tool: "tokscale", limitBytes: 16 * 1024 * 1024)
        XCTAssertEqual(error.localizedDescription(chinese: false), "tokscale output exceeded 16 MiB limit")
        XCTAssertEqual(error.localizedDescription(chinese: true), "tokscale 输出超过 16 MiB 上限")

        let scanEN = ScanError.from(error, chinese: false)
        XCTAssertEqual(scanEN.kind, .invalidOutput)
        XCTAssertEqual(scanEN.summary, "tokscale output exceeded the 16 MiB safety limit.")
        XCTAssertEqual(scanEN.technicalDetails, "tokscale output exceeded 16 MiB limit")

        let scanZH = ScanError.from(error, chinese: true)
        XCTAssertEqual(scanZH.kind, .invalidOutput)
        XCTAssertEqual(scanZH.summary, "tokscale 输出超过了 16 MiB 安全上限。")

        let categorized = QuotaErrorCategory.categorize(error)
        XCTAssertEqual(categorized.category, .invalidOutput)
        XCTAssertEqual(
            Store.conciseQuotaErrorMessage(from: error, apiKeySource: .none, chinese: false),
            "Quota check output exceeded safety limit"
        )
        XCTAssertEqual(
            Store.conciseQuotaErrorMessage(from: error, apiKeySource: .none, chinese: true),
            "配额查询输出超过安全上限"
        )
    }
}
