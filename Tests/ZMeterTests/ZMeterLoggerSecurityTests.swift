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
            .appendingPathComponent("ZMeterLoggerSecurityTests-\(UUID().uuidString)", isDirectory: true)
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
        let logDir = rootDir.appendingPathComponent("logs", isDirectory: true)
        let logURL = logDir.appendingPathComponent("zmeter.log", isDirectory: false)
        let logger = ZMeterLogger(
            logURL: logURL,
            maxFileSizeBytes: 1024,
            maxRotatedFiles: 3,
            homePath: rootDir.path
        )

        let padding = String(repeating: "a", count: 220)
        for index in 0 ..< 25 {
            logger.info("entry-\(index) \(padding)", category: "security")
        }

        XCTAssertEqual(try posixMode(atPath: logDir.path), 0o700)
        XCTAssertEqual(try posixMode(atPath: logURL.path), 0o600)
        for index in 1 ... 3 {
            let rotated = logger.rotatedURL(index: index)
            XCTAssertTrue(FileManager.default.fileExists(atPath: rotated.path))
            XCTAssertEqual(try posixMode(atPath: rotated.path), 0o600)
        }
        XCTAssertFalse(logger.recentLines(maxLines: 5).isEmpty)
    }

    func testZMeterLoggerTightensPreexistingPermissiveDirectoryAndLogFile() throws {
        let rootDir = try makeTempDir()
        let logDir = rootDir.appendingPathComponent("existing-logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        XCTAssertEqual(chmod(logDir.path, 0o755), 0)

        let logURL = logDir.appendingPathComponent("zmeter.log", isDirectory: false)
        let preexistingLine = Data("{\"message\":\"legacy\"}\n".utf8)
        XCTAssertTrue(FileManager.default.createFile(atPath: logURL.path, contents: preexistingLine))
        XCTAssertEqual(chmod(logURL.path, 0o644), 0)

        let logger = ZMeterLogger(logURL: logURL, maxFileSizeBytes: 1024, maxRotatedFiles: 3)
        logger.warning("migrated entry", category: "security")

        XCTAssertEqual(try posixMode(atPath: logDir.path), 0o700)
        XCTAssertEqual(try posixMode(atPath: logURL.path), 0o600)
        let lines = logger.recentLines(maxLines: 10)
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[1].contains("migrated entry"))
    }

    func testZMeterLoggerRefusesSymlinkLogFileForWritesAndRecentLines() throws {
        let rootDir = try makeTempDir()
        let logDir = rootDir.appendingPathComponent("logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)

        let targetURL = rootDir.appendingPathComponent("target-secret.txt")
        let sentinel = "DO-NOT-READ-OR-MODIFY\n"
        try sentinel.write(to: targetURL, atomically: true, encoding: .utf8)

        let logURL = logDir.appendingPathComponent("zmeter.log")
        try FileManager.default.createSymbolicLink(at: logURL, withDestinationURL: targetURL)

        let logger = ZMeterLogger(logURL: logURL, maxFileSizeBytes: 1024, maxRotatedFiles: 3)
        logger.error("attempted symlink overwrite", category: "security")

        XCTAssertTrue(isSymbolicLink(atPath: logURL.path))
        XCTAssertEqual(try String(contentsOf: targetURL, encoding: .utf8), sentinel)
        XCTAssertEqual(logger.recentLines(maxLines: 10), [])
    }

    func testZMeterLoggerRefusesBrokenSymlinkLogFile() throws {
        let rootDir = try makeTempDir()
        let logDir = rootDir.appendingPathComponent("logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)

        let nonExistentTarget = rootDir.appendingPathComponent("should-not-be-created.txt")
        let logURL = logDir.appendingPathComponent("zmeter.log")
        try FileManager.default.createSymbolicLink(at: logURL, withDestinationURL: nonExistentTarget)

        let logger = ZMeterLogger(logURL: logURL, maxFileSizeBytes: 1024, maxRotatedFiles: 3)
        logger.error("attempted broken symlink create", category: "security")

        XCTAssertTrue(isSymbolicLink(atPath: logURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: nonExistentTarget.path))
        XCTAssertEqual(logger.recentLines(maxLines: 10), [])
    }

    func testZMeterLoggerRefusesSymlinkLogDirectory() throws {
        let rootDir = try makeTempDir()
        let targetDir = rootDir.appendingPathComponent("real-target-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let targetLog = targetDir.appendingPathComponent("zmeter.log")
        try "secret-target-line\n".write(to: targetLog, atomically: true, encoding: .utf8)

        let symlinkDir = rootDir.appendingPathComponent("symlink-logs", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: targetDir)

        let logURL = symlinkDir.appendingPathComponent("zmeter.log")
        let logger = ZMeterLogger(logURL: logURL, maxFileSizeBytes: 1024, maxRotatedFiles: 3)
        logger.error("attempted write via symlink dir", category: "security")

        XCTAssertEqual(try String(contentsOf: targetLog, encoding: .utf8), "secret-target-line\n")
        XCTAssertEqual(logger.recentLines(maxLines: 10), [])
    }

    func testZMeterLoggerRefusesSymlinkAtRotatedDestination() throws {
        let rootDir = try makeTempDir()
        let logDir = rootDir.appendingPathComponent("logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)

        let sentinelURL = rootDir.appendingPathComponent("rotated-target.txt")
        let sentinel = "ROTATED-SENTINEL\n"
        try sentinel.write(to: sentinelURL, atomically: true, encoding: .utf8)

        let logURL = logDir.appendingPathComponent("zmeter.log")
        let logger = ZMeterLogger(logURL: logURL, maxFileSizeBytes: 1024, maxRotatedFiles: 3)
        let rotatedFirst = logger.rotatedURL(index: 1)
        try FileManager.default.createSymbolicLink(at: rotatedFirst, withDestinationURL: sentinelURL)

        let padding = String(repeating: "z", count: 300)
        for index in 0 ..< 10 {
            logger.info("rotation-test-\(index) \(padding)", category: "security")
        }

        XCTAssertTrue(isSymbolicLink(atPath: rotatedFirst.path))
        XCTAssertEqual(try String(contentsOf: sentinelURL, encoding: .utf8), sentinel)
    }
}
