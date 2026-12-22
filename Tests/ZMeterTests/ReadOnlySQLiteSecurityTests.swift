#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif
import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore

final class ReadOnlySQLiteSecurityTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ReadOnlySQLiteSecurityTests-\(UUID().uuidString)", directoryHint: .isDirectory)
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

    private func scratchDirectories(matchingPrefix tempPrefix: String) throws -> [URL] {
        let expectedPrefix = "zmeter-\(tempPrefix)-"
        let tempContents = try FileManager.default.contentsOfDirectory(
            at: FileManager.default.temporaryDirectory,
            includingPropertiesForKeys: nil
        )
        return tempContents.filter { $0.lastPathComponent.hasPrefix(expectedPrefix) }
    }

    private func createSQLiteDatabase(at dbURL: URL, walMode: Bool) throws -> OpaquePointer? {
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path(percentEncoded: false), &database), SQLITE_OK)
        if walMode {
            XCTAssertEqual(sqlite3_exec(database, "PRAGMA journal_mode=WAL;", nil, nil, nil), SQLITE_OK)
        }
        XCTAssertEqual(sqlite3_exec(database, "CREATE TABLE items (id INTEGER, name TEXT);", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(database, "INSERT INTO items VALUES (1, 'alpha');", nil, nil, nil), SQLITE_OK)
        return database
    }

    func testReadOnlySQLiteScratchCopyEnforcesOwnerOnlyPermissions() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "wal-perms.db")
        let database = try createSQLiteDatabase(at: dbURL, walMode: true)
        defer { sqlite3_close(database) }

        let dbPath = dbURL.path(percentEncoded: false)
        let walPath = dbPath + "-wal"
        let shmPath = dbPath + "-shm"
        XCTAssertTrue(FileManager.default.fileExists(atPath: walPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: shmPath))
        XCTAssertEqual(chmod(dbPath, 0o644), 0)
        XCTAssertEqual(chmod(walPath, 0o644), 0)
        XCTAssertEqual(chmod(shmPath, 0o644), 0)

        let tempPrefix = "sec-perms-\(UUID().uuidString)"
        var attempts = 0
        var inspectedDirMode: mode_t?
        var inspectedFileModes: [String: mode_t] = [:]
        var queriedName: String?

        let succeeded = try ReadOnlySQLite.withDatabase(at: dbPath, tempPrefix: tempPrefix) { reader -> Bool in
            attempts += 1
            if attempts == 1 {
                throw ReadOnlySQLite.SQLiteError.stepFailed(code: SQLITE_BUSY)
            }
            let matchingDirs = try scratchDirectories(matchingPrefix: tempPrefix)
            XCTAssertEqual(matchingDirs.count, 1)
            if let scratchDir = matchingDirs.first {
                inspectedDirMode = try posixMode(atPath: scratchDir.path(percentEncoded: false))
                for suffix in ["", "-wal", "-shm"] {
                    let copiedFile = scratchDir.appending(component: "wal-perms.db" + suffix)
                    inspectedFileModes[suffix] = try posixMode(atPath: copiedFile.path(percentEncoded: false))
                }
            }
            try reader.query("SELECT name FROM items WHERE id = 1") { stmt in
                queriedName = ReadOnlySQLite.text(stmt, 0)
            }
            return true
        }

        XCTAssertTrue(succeeded)
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(queriedName, "alpha")
        XCTAssertEqual(inspectedDirMode, 0o700)
        XCTAssertEqual(inspectedFileModes[""], 0o600)
        XCTAssertEqual(inspectedFileModes["-wal"], 0o600)
        XCTAssertEqual(inspectedFileModes["-shm"], 0o600)
        XCTAssertTrue(try scratchDirectories(matchingPrefix: tempPrefix).isEmpty)
    }

    func testReadOnlySQLiteScratchCopySucceedsWithoutWALSidecars() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "no-wal.db")
        let database = try createSQLiteDatabase(at: dbURL, walMode: false)
        sqlite3_close(database)

        let dbPath = dbURL.path(percentEncoded: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dbPath + "-wal"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dbPath + "-shm"))

        let tempPrefix = "sec-nowal-\(UUID().uuidString)"
        var attempts = 0
        var inspectedDirMode: mode_t?
        var inspectedDBMode: mode_t?
        var queriedName: String?

        let succeeded = try ReadOnlySQLite.withDatabase(at: dbPath, tempPrefix: tempPrefix) { reader -> Bool in
            attempts += 1
            if attempts == 1 {
                throw ReadOnlySQLite.SQLiteError.stepFailed(code: SQLITE_BUSY)
            }
            let matchingDirs = try scratchDirectories(matchingPrefix: tempPrefix)
            XCTAssertEqual(matchingDirs.count, 1)
            if let scratchDir = matchingDirs.first {
                inspectedDirMode = try posixMode(atPath: scratchDir.path(percentEncoded: false))
                let copiedDB = scratchDir.appending(component: "no-wal.db")
                inspectedDBMode = try posixMode(atPath: copiedDB.path(percentEncoded: false))
            }
            try reader.query("SELECT name FROM items WHERE id = 1") { stmt in
                queriedName = ReadOnlySQLite.text(stmt, 0)
            }
            return true
        }

        XCTAssertTrue(succeeded)
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(queriedName, "alpha")
        XCTAssertEqual(inspectedDirMode, 0o700)
        XCTAssertEqual(inspectedDBMode, 0o600)
        XCTAssertTrue(try scratchDirectories(matchingPrefix: tempPrefix).isEmpty)
    }

    func testReadOnlySQLiteScratchCopyRejectsSymlinkedDatabase() throws {
        let dir = try makeTempDir()
        let realDBURL = dir.appending(component: "real.db")
        let database = try createSQLiteDatabase(at: realDBURL, walMode: false)
        sqlite3_close(database)

        let symlinkDBURL = dir.appending(component: "symlink.db")
        try FileManager.default.createSymbolicLink(at: symlinkDBURL, withDestinationURL: realDBURL)

        let tempPrefix = "sec-symlink-db-\(UUID().uuidString)"
        XCTAssertThrowsError(
            try ReadOnlySQLite.withDatabase(
                at: symlinkDBURL.path(percentEncoded: false),
                tempPrefix: tempPrefix
            ) { _ -> Bool in
                throw ReadOnlySQLite.SQLiteError.stepFailed(code: SQLITE_BUSY)
            }
        ) { error in
            XCTAssertEqual(error as? ReadOnlySQLite.SQLiteError, .copyFailed)
        }
        XCTAssertTrue(try scratchDirectories(matchingPrefix: tempPrefix).isEmpty)
    }

    func testReadOnlySQLiteScratchCopyRejectsSymlinkedWALSidecar() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "wal-symlink.db")
        let database = try createSQLiteDatabase(at: dbURL, walMode: false)
        sqlite3_close(database)

        let secretURL = dir.appending(component: "secret.txt")
        try "sensitive-data".write(to: secretURL, atomically: true, encoding: .utf8)

        let walSymlinkURL = URL(filePath: dbURL.path(percentEncoded: false) + "-wal")
        try FileManager.default.createSymbolicLink(at: walSymlinkURL, withDestinationURL: secretURL)

        let tempPrefix = "sec-symlink-wal-\(UUID().uuidString)"
        XCTAssertThrowsError(
            try ReadOnlySQLite.withDatabase(
                at: dbURL.path(percentEncoded: false),
                tempPrefix: tempPrefix
            ) { _ -> Bool in
                throw ReadOnlySQLite.SQLiteError.stepFailed(code: SQLITE_BUSY)
            }
        ) { error in
            XCTAssertEqual(error as? ReadOnlySQLite.SQLiteError, .copyFailed)
        }
        XCTAssertTrue(try scratchDirectories(matchingPrefix: tempPrefix).isEmpty)
    }

    func testReadOnlySQLiteScratchCopyRejectsBrokenSymlinkedSHMSidecar() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "shm-symlink.db")
        let database = try createSQLiteDatabase(at: dbURL, walMode: false)
        sqlite3_close(database)

        let missingTargetURL = dir.appending(component: "missing-target.bin")
        let shmSymlinkURL = URL(filePath: dbURL.path(percentEncoded: false) + "-shm")
        try FileManager.default.createSymbolicLink(at: shmSymlinkURL, withDestinationURL: missingTargetURL)

        let tempPrefix = "sec-symlink-shm-\(UUID().uuidString)"
        XCTAssertThrowsError(
            try ReadOnlySQLite.withDatabase(
                at: dbURL.path(percentEncoded: false),
                tempPrefix: tempPrefix
            ) { _ -> Bool in
                throw ReadOnlySQLite.SQLiteError.stepFailed(code: SQLITE_BUSY)
            }
        ) { error in
            XCTAssertEqual(error as? ReadOnlySQLite.SQLiteError, .copyFailed)
        }
        XCTAssertTrue(try scratchDirectories(matchingPrefix: tempPrefix).isEmpty)
    }

    func testReadOnlySQLiteScratchCopyRejectsNonRegularSidecar() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "dir-sidecar.db")
        let database = try createSQLiteDatabase(at: dbURL, walMode: false)
        sqlite3_close(database)

        let walDirURL = URL(filePath: dbURL.path(percentEncoded: false) + "-wal", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: walDirURL, withIntermediateDirectories: true)

        let tempPrefix = "sec-nonreg-wal-\(UUID().uuidString)"
        XCTAssertThrowsError(
            try ReadOnlySQLite.withDatabase(
                at: dbURL.path(percentEncoded: false),
                tempPrefix: tempPrefix
            ) { _ -> Bool in
                throw ReadOnlySQLite.SQLiteError.stepFailed(code: SQLITE_BUSY)
            }
        ) { error in
            XCTAssertEqual(error as? ReadOnlySQLite.SQLiteError, .copyFailed)
        }
        XCTAssertTrue(try scratchDirectories(matchingPrefix: tempPrefix).isEmpty)
    }
}
