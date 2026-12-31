#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif
import Foundation
import XCTest
@testable import ZMeterCore

final class ZMeterLoggerSecurityTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterLoggerSecurityTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func posixMode(atPath path: String) throws -> mode_t {
        var fileStat = stat()
        let result = lstat(path, &fileStat)
        XCTAssertEqual(result, 0, "lstat failed for \(path) with errno \(errno)")
        return fileStat.st_mode & 0o777
    }

    private func isSymbolicLink(atPath path: String) -> Bool {
        var fileStat = stat()
        guard lstat(path, &fileStat) == 0 else { return false }
        return (fileStat.st_mode & S_IFMT) == S_IFLNK
    }

    func testZMeterLoggerEnforcesOwnerOnlyPermissionsOnDirectoryAndFiles() throws {
        let rootDir = try makeTempDir()
        let logDir = rootDir.appending(component: "logs", directoryHint: .isDirectory)
        let logURL = logDir.appending(component: "zmeter.log", directoryHint: .notDirectory)
        let logger = ZMeterLogger(
            logURL: logURL,
            maxFileSizeBytes: 1024,
            maxRotatedFiles: 3,
            homePath: rootDir.path(percentEncoded: false)
        )

        let padding = String(repeating: "a", count: 220)
        for index in 0 ..< 25 {
            logger.info("entry-\(index) \(padding)", category: "security")
        }
        logger.flush()

        XCTAssertEqual(try posixMode(atPath: logDir.path(percentEncoded: false)), 0o700)
        XCTAssertEqual(try posixMode(atPath: logURL.path(percentEncoded: false)), 0o600)
        for index in 1 ... 3 {
            let rotated = logger.rotatedURL(index: index)
            XCTAssertTrue(FileManager.default.fileExists(atPath: rotated.path(percentEncoded: false)))
            XCTAssertEqual(try posixMode(atPath: rotated.path(percentEncoded: false)), 0o600)
        }
        XCTAssertFalse(logger.recentLines(maxLines: 5).isEmpty)
    }

    func testZMeterLoggerTightensPreexistingPermissiveDirectoryAndLogFile() throws {
        let rootDir = try makeTempDir()
        let logDir = rootDir.appending(component: "existing-logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        XCTAssertEqual(chmod(logDir.path(percentEncoded: false), 0o755), 0)

        let logURL = logDir.appending(component: "zmeter.log", directoryHint: .notDirectory)
        let preexistingLine = Data("{\"message\":\"legacy\"}\n".utf8)
        XCTAssertTrue(
            FileManager.default.createFile(atPath: logURL.path(percentEncoded: false), contents: preexistingLine)
        )
        XCTAssertEqual(chmod(logURL.path(percentEncoded: false), 0o644), 0)

        let logger = ZMeterLogger(logURL: logURL, maxFileSizeBytes: 1024, maxRotatedFiles: 3)
        logger.warning("migrated entry", category: "security")
        logger.flush()

        XCTAssertEqual(try posixMode(atPath: logDir.path(percentEncoded: false)), 0o700)
        XCTAssertEqual(try posixMode(atPath: logURL.path(percentEncoded: false)), 0o600)
        let lines = logger.recentLines(maxLines: 10)
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[1].contains("migrated entry"))
    }

    func testZMeterLoggerRefusesSymlinkLogFileForWritesAndRecentLines() throws {
        let rootDir = try makeTempDir()
        let logDir = rootDir.appending(component: "logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)

        let targetURL = rootDir.appending(component: "target-secret.txt")
        let sentinel = "DO-NOT-READ-OR-MODIFY\n"
        try sentinel.write(to: targetURL, atomically: true, encoding: .utf8)

        let logURL = logDir.appending(component: "zmeter.log")
        try FileManager.default.createSymbolicLink(at: logURL, withDestinationURL: targetURL)

        let logger = ZMeterLogger(logURL: logURL, maxFileSizeBytes: 1024, maxRotatedFiles: 3)
        logger.error("attempted symlink overwrite", category: "security")
        logger.flush()

        XCTAssertTrue(isSymbolicLink(atPath: logURL.path(percentEncoded: false)))
        XCTAssertEqual(try String(contentsOf: targetURL, encoding: .utf8), sentinel)
        XCTAssertEqual(logger.recentLines(maxLines: 10), [])
    }

    func testZMeterLoggerRefusesBrokenSymlinkLogFile() throws {
        let rootDir = try makeTempDir()
        let logDir = rootDir.appending(component: "logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)

        let nonExistentTarget = rootDir.appending(component: "should-not-be-created.txt")
        let logURL = logDir.appending(component: "zmeter.log")
        try FileManager.default.createSymbolicLink(at: logURL, withDestinationURL: nonExistentTarget)

        let logger = ZMeterLogger(logURL: logURL, maxFileSizeBytes: 1024, maxRotatedFiles: 3)
        logger.error("attempted broken symlink create", category: "security")
        logger.flush()

        XCTAssertTrue(isSymbolicLink(atPath: logURL.path(percentEncoded: false)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: nonExistentTarget.path(percentEncoded: false)))
        XCTAssertEqual(logger.recentLines(maxLines: 10), [])
    }

    func testZMeterLoggerRefusesSymlinkLogDirectory() throws {
        let rootDir = try makeTempDir()
        let targetDir = rootDir.appending(component: "real-target-dir", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let targetLog = targetDir.appending(component: "zmeter.log")
        try "secret-target-line\n".write(to: targetLog, atomically: true, encoding: .utf8)

        let symlinkDir = rootDir.appending(component: "symlink-logs", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: targetDir)

        let logURL = symlinkDir.appending(component: "zmeter.log")
        let logger = ZMeterLogger(logURL: logURL, maxFileSizeBytes: 1024, maxRotatedFiles: 3)
        logger.error("attempted write via symlink dir", category: "security")
        logger.flush()

        XCTAssertEqual(try String(contentsOf: targetLog, encoding: .utf8), "secret-target-line\n")
        XCTAssertEqual(logger.recentLines(maxLines: 10), [])
    }

    func testZMeterLoggerRefusesSymlinkAtRotatedDestination() throws {
        let rootDir = try makeTempDir()
        let logDir = rootDir.appending(component: "logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)

        let sentinelURL = rootDir.appending(component: "rotated-target.txt")
        let sentinel = "ROTATED-SENTINEL\n"
        try sentinel.write(to: sentinelURL, atomically: true, encoding: .utf8)

        let logURL = logDir.appending(component: "zmeter.log")
        let logger = ZMeterLogger(logURL: logURL, maxFileSizeBytes: 1024, maxRotatedFiles: 3)
        let rotatedFirst = logger.rotatedURL(index: 1)
        try FileManager.default.createSymbolicLink(at: rotatedFirst, withDestinationURL: sentinelURL)

        let padding = String(repeating: "z", count: 300)
        for index in 0 ..< 10 {
            logger.info("rotation-test-\(index) \(padding)", category: "security")
        }
        logger.flush()

        XCTAssertTrue(isSymbolicLink(atPath: rotatedFirst.path(percentEncoded: false)))
        XCTAssertEqual(try String(contentsOf: sentinelURL, encoding: .utf8), sentinel)
    }
}

extension ZMeterLoggerSecurityTests {
    private func splitTailLines(from data: Data, maxLines: Int) -> [String] {
        guard let content = String(bytes: data, encoding: .utf8) else { return [] }
        return content.split(whereSeparator: \.isNewline).suffix(maxLines).map(String.init)
    }

    func testTailReadParityAcrossEdgeCases() throws {
        struct TailCase {
            let content: String
            let maxLines: Int
            let chunkSize: Int
        }

        let rootDir = try makeTempDir()
        let logURL = rootDir.appending(component: "edge-cases.log", directoryHint: .notDirectory)

        let cases: [TailCase] = [
            TailCase(content: "", maxLines: 10, chunkSize: 16),
            TailCase(content: "\n\n\r\n\n", maxLines: 5, chunkSize: 8),
            TailCase(content: "alpha\nbeta\ngamma", maxLines: 2, chunkSize: 7),
            TailCase(content: "one\n\n\ntwo\n\nthree\n\n", maxLines: 2, chunkSize: 6),
            TailCase(content: "short\n" + String(repeating: "x", count: 300) + "\nlast\n", maxLines: 2, chunkSize: 64),
            TailCase(
                content: (0 ..< 40).map { "line-\($0)-payload" }.joined(separator: "\n") + "\n",
                maxLines: 5,
                chunkSize: 48
            )
        ]

        for testCase in cases {
            try Data(testCase.content.utf8).write(to: logURL)
            let fullData = try XCTUnwrap(ZMeterLogFileSecurity.readSecureRegularFile(at: logURL))
            let tailData = try XCTUnwrap(
                ZMeterLogFileSecurity.readSecureTailOfRegularFile(
                    at: logURL,
                    maxLines: testCase.maxLines,
                    chunkSize: testCase.chunkSize
                )
            )
            XCTAssertEqual(
                splitTailLines(from: tailData, maxLines: testCase.maxLines),
                splitTailLines(from: fullData, maxLines: testCase.maxLines)
            )
        }
    }

    func testTailReadRejectsSymlinksAndBrokenSymlinks() throws {
        let rootDir = try makeTempDir()
        let logDir = rootDir.appending(component: "tail-sec", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)

        let targetURL = rootDir.appending(component: "secret.log")
        try "secret-line\n".write(to: targetURL, atomically: true, encoding: .utf8)

        let symlinkFile = logDir.appending(component: "zmeter.log")
        try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: targetURL)
        XCTAssertNil(ZMeterLogFileSecurity.readSecureTailOfRegularFile(at: symlinkFile, maxLines: 5))

        let brokenSymlink = logDir.appending(component: "broken.log")
        let missingTarget = rootDir.appending(component: "does-not-exist.log")
        try FileManager.default.createSymbolicLink(at: brokenSymlink, withDestinationURL: missingTarget)
        XCTAssertNil(ZMeterLogFileSecurity.readSecureTailOfRegularFile(at: brokenSymlink, maxLines: 5))

        let symlinkDir = rootDir.appending(component: "symlink-dir", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: rootDir)
        let logViaSymlinkDir = symlinkDir.appending(component: "secret.log")
        XCTAssertNil(ZMeterLogFileSecurity.readSecureTailOfRegularFile(at: logViaSymlinkDir, maxLines: 5))
    }

    func testTailReadHandlesMultibyteUTF8AcrossChunkBoundaries() throws {
        let rootDir = try makeTempDir()
        let logURL = rootDir.appending(component: "utf8.log", directoryHint: .notDirectory)
        let expectedAll = (0 ..< 25).map { idx in
            "entry-\(idx) 🚀 中文日志测试 🎉 café-\(idx)"
        }
        try (expectedAll.joined(separator: "\n") + "\n").write(to: logURL, atomically: true, encoding: .utf8)
        let expectedTail = Array(expectedAll.suffix(6))

        for chunkSize in 7 ... 31 {
            let tailData = try XCTUnwrap(
                ZMeterLogFileSecurity.readSecureTailOfRegularFile(
                    at: logURL,
                    maxLines: 6,
                    chunkSize: chunkSize
                )
            )
            XCTAssertNotNil(String(bytes: tailData, encoding: .utf8), "Invalid UTF-8 for chunkSize=\(chunkSize)")
            XCTAssertEqual(splitTailLines(from: tailData, maxLines: 6), expectedTail)
        }
    }

    func testRecentLinesBatchRedactionMatchesSingleLineRedact() throws {
        let rootDir = try makeTempDir()
        let logURL = rootDir.appending(component: "redact.log", directoryHint: .notDirectory)
        let homePath = "/Users/testuser"
        let secretKey = "ZMeterLoggerSecurityTests.batchSecret"
        let secretValue = "batch-secret-token-9876"
        ZMeterLogger.registerSensitiveValue(secretValue, forKey: secretKey)
        defer { ZMeterLogger.registerSensitiveValue(nil, forKey: secretKey) }

        var rawLines: [String] = []
        for idx in 0 ..< 95 {
            rawLines.append("line-\(idx) ok")
        }
        rawLines.append("secret=\(secretValue) path=\(homePath)/file")
        rawLines.append("Authorization: Bearer super-secret-bearer-token")
        rawLines.append("OPENAI_API_KEY=sk-1234567890abcdef123456")
        try (rawLines.joined(separator: "\n") + "\n").write(to: logURL, atomically: true, encoding: .utf8)

        let logger = ZMeterLogger(logURL: logURL, homePath: homePath)
        let actual = logger.recentLines(maxLines: 10)
        let expected = rawLines.suffix(10).map { ZMeterLogger.redact($0, homePath: homePath) }

        XCTAssertEqual(actual, expected)
        let joined = actual.joined(separator: "\n")
        XCTAssertFalse(joined.contains(secretValue))
        XCTAssertFalse(joined.contains("super-secret-bearer-token"))
        XCTAssertFalse(joined.contains("sk-1234567890abcdef123456"))
        XCTAssertFalse(joined.contains("/Users/testuser"))
    }

    func testConcurrentWriteJSONLAndRecentLines() throws {
        let rootDir = try makeTempDir()
        let logURL = rootDir.appending(component: "concurrent.log", directoryHint: .notDirectory)
        let logger = ZMeterLogger(logURL: logURL, maxFileSizeBytes: 2 * 1024 * 1024, maxRotatedFiles: 2)
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "ZMeterLoggerSecurityTests.concurrent", attributes: .concurrent)

        for worker in 0 ..< 4 {
            group.enter()
            queue.async {
                for step in 0 ..< 25 {
                    logger.info("worker-\(worker)-step-\(step)", category: "concurrency")
                }
                group.leave()
            }
        }
        for _ in 0 ..< 4 {
            group.enter()
            queue.async {
                for _ in 0 ..< 15 {
                    let lines = logger.recentLines(maxLines: 10)
                    XCTAssertLessThanOrEqual(lines.count, 10)
                }
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 10), .success)

        let finalLines = logger.recentLines(maxLines: 20)
        XCTAssertEqual(finalLines.count, 20)
        for line in finalLines {
            XCTAssertNotNil(try? JSONDecoder().decode(ZMeterLogger.LogEntry.self, from: Data(line.utf8)))
        }
    }

    @MainActor
    func testAsyncDiagnosticExportProducesRedactedBundle() async throws {
        let rootDir = try makeTempDir()
        let logURL = rootDir.appending(component: "async-export.log", directoryHint: .notDirectory)
        let logger = ZMeterLogger(logURL: logURL, homePath: "/Users/alice")
        logger.info("startup ok", category: "diagnostics")
        logger.error("Bearer secret-async-token-12345 at /Users/alice/app", category: "diagnostics")

        let health = QuotaHealthState(sources: [], isStale: false, isDismissed: false)
        let bundle = await Task.detached(priority: .userInitiated) {
            logger.exportDiagnosticBundle(
                quotaHealth: health,
                lastSuccessfulQuotaFetch: nil,
                errorMessage: "Failed at /Users/alice/.config",
                maxLogLines: 5
            )
        }.value

        XCTAssertTrue(bundle.contains("\"type\":\"diagnostics_header\""))
        XCTAssertTrue(bundle.contains("startup ok"))
        XCTAssertFalse(bundle.contains("secret-async-token-12345"))
        XCTAssertFalse(bundle.contains("/Users/alice"))
    }

    func testRecentLinesTwoMiBLogReadsBoundedTail() throws {
        let rootDir = try makeTempDir()
        let logURL = rootDir.appending(component: "two-mib.log", directoryHint: .notDirectory)
        let padding = String(repeating: "a", count: 160)
        let lineCount = 10000
        var content = ""
        content.reserveCapacity(lineCount * 210)
        for idx in 0 ..< lineCount {
            content.append("{\"index\":\(idx),\"msg\":\"\(padding)\"}\n")
        }
        let fileData = Data(content.utf8)
        XCTAssertGreaterThan(fileData.count, 1_800_000)
        try fileData.write(to: logURL)

        let tailData = try XCTUnwrap(ZMeterLogFileSecurity.readSecureTailOfRegularFile(at: logURL, maxLines: 80))
        XCTAssertLessThan(tailData.count, fileData.count / 10)

        let logger = ZMeterLogger(logURL: logURL)
        let recent = logger.recentLines(maxLines: 80)
        XCTAssertEqual(recent.count, 80)
        XCTAssertTrue(recent.first?.contains("\"index\":\(lineCount - 80)") == true)
        XCTAssertTrue(recent.last?.contains("\"index\":\(lineCount - 1)") == true)
    }
}
