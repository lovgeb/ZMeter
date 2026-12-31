#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif
import Foundation
import XCTest
@testable import ZMeterCore

final class ZMeterLoggerAsyncOffloadTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterLoggerAsyncOffloadTests-\(UUID().uuidString)", directoryHint: .isDirectory)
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

    func testLogBurstReturnsWithoutBlockingCallerOrPerformingDiskIO() async throws {
        let rootDir = try makeTempDir()
        let logURL = rootDir.appending(component: "burst.log", directoryHint: .notDirectory)
        let logger = ZMeterLogger(
            logURL: logURL,
            maxFileSizeBytes: 2 * 1024 * 1024,
            maxRotatedFiles: 3,
            homePath: "/Users/alice"
        )

        let queueStarted = DispatchSemaphore(value: 0)
        let releaseQueue = DispatchSemaphore(value: 0)
        logger.enqueueBlockForTesting {
            queueStarted.signal()
            _ = releaseQueue.wait(timeout: .now() + 10)
        }
        XCTAssertEqual(queueStarted.wait(timeout: .now() + 5), .success)

        // While the serial utility queue is blocked, 200 log calls on @MainActor must return
        // immediately without touching the filesystem or blocking on the serial queue.
        let callerElapsed: TimeInterval = await MainActor.run {
            let start = Date()
            for idx in 0 ..< 200 {
                logger.warning(
                    "burst-\(idx) Authorization: Bearer secret-token-\(idx) /Users/alice/work",
                    category: "quota",
                    stage: "refresh",
                    metadata: ["path": "/Users/alice/file-\(idx)", "token": "sk-test1234567890abcdef"]
                )
            }
            return Date().timeIntervalSince(start)
        }

        // If synchronous disk I/O returned to the caller thread, the file would exist here.
        XCTAssertFalse(FileManager.default.fileExists(atPath: logURL.path(percentEncoded: false)))
        XCTAssertLessThan(callerElapsed, 0.5, "200 enqueued log calls took \(callerElapsed)s on @MainActor")

        releaseQueue.signal()
        logger.flush()

        let lines = logger.recentLines(maxLines: 250)
        XCTAssertEqual(lines.count, 200)
        XCTAssertEqual(logger.droppedEntryCountForTesting, 0)
        let joined = lines.joined(separator: "\n")
        XCTAssertFalse(joined.contains("secret-token-"))
        XCTAssertFalse(joined.contains("sk-test1234567890abcdef"))
        XCTAssertFalse(joined.contains("/Users/alice"))
        XCTAssertTrue(joined.contains("~/work"))
    }

    func testSteadyStateLoggingReusesPersistentFileDescriptor() throws {
        let rootDir = try makeTempDir()
        let logURL = rootDir.appending(component: "steady.log", directoryHint: .notDirectory)
        let logger = ZMeterLogger(
            logURL: logURL,
            maxFileSizeBytes: 2 * 1024 * 1024,
            maxRotatedFiles: 3,
            homePath: rootDir.path(percentEncoded: false)
        )

        for idx in 0 ..< 50 {
            logger.info("steady-entry-\(idx)", category: "steady")
        }

        // Steady-state writes below validation interval and rotation threshold open the descriptor once.
        XCTAssertEqual(logger.descriptorOpenCountForTesting, 1)

        logger.flush()
        let lines = logger.recentLines(maxLines: 60)
        XCTAssertEqual(lines.count, 50)
        XCTAssertEqual(try posixMode(atPath: logURL.path(percentEncoded: false)), 0o600)
    }

    func testPeriodicValidationDetectsExternalDeletionAndSymlinkReplacement() throws {
        let rootDir = try makeTempDir()
        let logDir = rootDir.appending(component: "logs", directoryHint: .isDirectory)
        let logURL = logDir.appending(component: "zmeter.log", directoryHint: .notDirectory)
        let logger = ZMeterLogger(
            configuration: ZMeterLogger.Configuration(
                logURL: logURL,
                maxFileSizeBytes: 2 * 1024 * 1024,
                maxRotatedFiles: 3,
                homePath: rootDir.path(percentEncoded: false),
                maxPendingEntries: ZMeterLogger.defaultMaxPendingEntries,
                validationInterval: 3
            )
        )

        for idx in 0 ..< 3 {
            logger.info("initial-\(idx)", category: "validation")
        }
        XCTAssertEqual(logger.descriptorOpenCountForTesting, 1)

        // Externally unlink the active log file while descriptor is still cached.
        try FileManager.default.removeItem(at: logURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: logURL.path(percentEncoded: false)))

        // The 4th write triggers periodic validation, detects deletion, and reopens securely.
        logger.info("after-unlink", category: "validation")
        XCTAssertEqual(logger.descriptorOpenCountForTesting, 2)
        logger.flush()

        XCTAssertTrue(FileManager.default.fileExists(atPath: logURL.path(percentEncoded: false)))
        XCTAssertEqual(try posixMode(atPath: logURL.path(percentEncoded: false)), 0o600)
        let lines = logger.recentLines(maxLines: 10)
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].contains("after-unlink"))

        // Write 3 more lines so the cached descriptor is open and due for validation on the next write.
        for idx in 0 ..< 3 {
            logger.info("before-symlink-\(idx)", category: "validation")
        }
        XCTAssertEqual(logger.descriptorOpenCountForTesting, 3)

        // Replace logURL with a symlink to a protected target.
        let targetURL = rootDir.appending(component: "protected.txt", directoryHint: .notDirectory)
        let sentinel = "PROTECTED-SENTINEL\n"
        try sentinel.write(to: targetURL, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: logURL)
        try FileManager.default.createSymbolicLink(at: logURL, withDestinationURL: targetURL)

        // Next write triggers validation, detects symlink, closes cached fd, and refuses O_NOFOLLOW reopen.
        logger.error("must-not-write-to-symlink", category: "validation")
        logger.flush()
        XCTAssertEqual(try String(contentsOf: targetURL, encoding: .utf8), sentinel)
    }

    func testBoundedBacklogDropsExcessEntriesDuringErrorStorm() throws {
        let rootDir = try makeTempDir()
        let logURL = rootDir.appending(component: "bounded.log", directoryHint: .notDirectory)
        let logger = ZMeterLogger(
            configuration: ZMeterLogger.Configuration(
                logURL: logURL,
                maxFileSizeBytes: 2 * 1024 * 1024,
                maxRotatedFiles: 2,
                homePath: rootDir.path(percentEncoded: false),
                maxPendingEntries: 8,
                validationInterval: 64
            )
        )

        let queueStarted = DispatchSemaphore(value: 0)
        let releaseQueue = DispatchSemaphore(value: 0)
        logger.enqueueBlockForTesting {
            queueStarted.signal()
            _ = releaseQueue.wait(timeout: .now() + 10)
        }
        XCTAssertEqual(queueStarted.wait(timeout: .now() + 5), .success)

        for idx in 0 ..< 20 {
            logger.error("storm-\(idx)", category: "storm")
        }

        releaseQueue.signal()
        logger.flush()

        XCTAssertEqual(logger.droppedEntryCountForTesting, 12)
        let lines = logger.recentLines(maxLines: 50)
        XCTAssertEqual(lines.count, 8)
    }

    func testEnsureLogFileExistsAndRecentLinesDrainQueuedWork() throws {
        let rootDir = try makeTempDir()
        let logURL = rootDir.appending(component: "drain.log", directoryHint: .notDirectory)
        let logger = ZMeterLogger(logURL: logURL, homePath: rootDir.path(percentEncoded: false))

        logger.ensureLogFileExists()
        XCTAssertTrue(FileManager.default.fileExists(atPath: logURL.path(percentEncoded: false)))
        let initialLines = logger.recentLines(maxLines: 10)
        XCTAssertEqual(initialLines.count, 1)
        XCTAssertTrue(initialLines[0].contains("ZMeter log initialized"))

        logger.info("follow-up entry", category: "diagnostics")
        let updatedLines = logger.recentLines(maxLines: 10)
        XCTAssertEqual(updatedLines.count, 2)
        XCTAssertTrue(updatedLines[1].contains("follow-up entry"))
    }

    func testCachedSecretRegistrationUpdatesRedactionOutput() {
        let key = "ZMeterLoggerAsyncOffloadTests.secret"
        defer { ZMeterLogger.registerSensitiveValue(nil, forKey: key) }

        ZMeterLogger.registerSensitiveValue("first-secret-1234", forKey: key)
        XCTAssertEqual(
            ZMeterLogger.redact("value=first-secret-1234", homePath: ""),
            "value=[REDACTED]"
        )

        // Updating the same key replaces the old cached secret with the new one.
        ZMeterLogger.registerSensitiveValue("second-secret-5678", forKey: key)
        XCTAssertEqual(
            ZMeterLogger.redact("value=second-secret-5678", homePath: ""),
            "value=[REDACTED]"
        )
        XCTAssertEqual(
            ZMeterLogger.redact("old=first-secret-1234", homePath: ""),
            "old=first-secret-1234"
        )

        // Clearing removes it from the cached sorted array.
        ZMeterLogger.registerSensitiveValue(nil, forKey: key)
        XCTAssertEqual(
            ZMeterLogger.redact("value=second-secret-5678", homePath: ""),
            "value=second-secret-5678"
        )
    }
}
