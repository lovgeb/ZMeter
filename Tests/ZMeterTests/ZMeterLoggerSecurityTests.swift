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

        XCTAssertTrue(isSymbolicLink(atPath: rotatedFirst.path(percentEncoded: false)))
        XCTAssertEqual(try String(contentsOf: sentinelURL, encoding: .utf8), sentinel)
    }
}
