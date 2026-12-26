import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore

final class ReadOnlySQLiteScratchCopyGatingTests: XCTestCase {
    func testSQLiteErrorRetryClassification() {
        let busyRecovery: Int32 = SQLITE_BUSY | (1 << 8)
        let busySnapshot: Int32 = SQLITE_BUSY | (2 << 8)
        let ioerrShmOpen: Int32 = SQLITE_IOERR | (18 << 8)
        let readonlyRecovery: Int32 = SQLITE_READONLY | (1 << 8)
        let lockedSharedCache: Int32 = SQLITE_LOCKED | (1 << 8)
        let cantOpenIsDir: Int32 = SQLITE_CANTOPEN | (2 << 8)
        let retryableCodes: [Int32] = [
            SQLITE_BUSY,
            SQLITE_LOCKED,
            SQLITE_PROTOCOL,
            SQLITE_IOERR,
            SQLITE_READONLY,
            SQLITE_CANTOPEN,
            busyRecovery,
            busySnapshot,
            ioerrShmOpen,
            readonlyRecovery,
            lockedSharedCache,
            cantOpenIsDir
        ]
        for code in retryableCodes {
            XCTAssertTrue(ReadOnlySQLite.SQLiteError.openFailed(code: code).shouldRetryWithScratchCopy)
            XCTAssertTrue(ReadOnlySQLite.SQLiteError.prepareFailed(code: code).shouldRetryWithScratchCopy)
            XCTAssertTrue(ReadOnlySQLite.SQLiteError.stepFailed(code: code).shouldRetryWithScratchCopy)
        }

        let nonRetryableCodes: [Int32] = [
            SQLITE_ERROR,
            SQLITE_CORRUPT,
            SQLITE_NOTADB,
            SQLITE_PERM
        ]
        for code in nonRetryableCodes {
            XCTAssertFalse(ReadOnlySQLite.SQLiteError.openFailed(code: code).shouldRetryWithScratchCopy)
            XCTAssertFalse(ReadOnlySQLite.SQLiteError.prepareFailed(code: code).shouldRetryWithScratchCopy)
            XCTAssertFalse(ReadOnlySQLite.SQLiteError.stepFailed(code: code).shouldRetryWithScratchCopy)
        }

        XCTAssertFalse(ReadOnlySQLite.SQLiteError.notFound.shouldRetryWithScratchCopy)
        XCTAssertFalse(ReadOnlySQLite.SQLiteError.closed.shouldRetryWithScratchCopy)
        XCTAssertFalse(ReadOnlySQLite.SQLiteError.copyFailed.shouldRetryWithScratchCopy)
    }

    func testDeterministicErrorsSkipScratchCopy() throws {
        let dir = try makeTempDir()
        let dbURL = try createSampleDB(in: dir, name: "gating-deterministic.db")

        var copyPrefixes: [String] = []
        ReadOnlySQLite.onCopyAttempt = { copyPrefixes.append($0) }
        defer { ReadOnlySQLite.onCopyAttempt = nil }

        let deterministicErrors: [ReadOnlySQLite.SQLiteError] = [
            .prepareFailed(code: SQLITE_ERROR),
            .stepFailed(code: SQLITE_CORRUPT),
            .openFailed(code: SQLITE_NOTADB),
            .openFailed(code: SQLITE_PERM),
            .closed
        ]
        for expectedError in deterministicErrors {
            var attempts = 0
            XCTAssertThrowsError(
                try ReadOnlySQLite.withDatabase(
                    at: dbURL.path(percentEncoded: false),
                    tempPrefix: "gating-noretry"
                ) { _ -> Bool in
                    attempts += 1
                    throw expectedError
                }
            ) { thrown in
                XCTAssertEqual(thrown as? ReadOnlySQLite.SQLiteError, expectedError)
            }
            XCTAssertEqual(attempts, 1)
        }
        XCTAssertTrue(copyPrefixes.isEmpty)

        // Corrupt non-SQLite file must also fail without triggering a scratch copy
        let corruptURL = dir.appending(component: "corrupt.db")
        try Data("not-a-sqlite-database".utf8).write(to: corruptURL, options: .atomic)
        XCTAssertThrowsError(
            try ReadOnlySQLite.withDatabase(
                at: corruptURL.path(percentEncoded: false),
                tempPrefix: "gating-corrupt"
            ) { reader in
                try reader.exists("SELECT 1 FROM items LIMIT 1")
            }
        )
        XCTAssertTrue(copyPrefixes.isEmpty)
    }

    func testLockAndWALErrorsRetryWithScratchCopy() throws {
        let dir = try makeTempDir()
        let dbURL = try createSampleDB(in: dir, name: "gating-retryable.db")

        var copyPrefixes: [String] = []
        ReadOnlySQLite.onCopyAttempt = { copyPrefixes.append($0) }
        defer { ReadOnlySQLite.onCopyAttempt = nil }

        let busyRecovery: Int32 = SQLITE_BUSY | (1 << 8)
        let ioerrShmOpen: Int32 = SQLITE_IOERR | (18 << 8)
        let readonlyRecovery: Int32 = SQLITE_READONLY | (1 << 8)
        let retryableErrors: [ReadOnlySQLite.SQLiteError] = [
            .stepFailed(code: SQLITE_BUSY),
            .stepFailed(code: SQLITE_LOCKED),
            .stepFailed(code: SQLITE_PROTOCOL),
            .stepFailed(code: SQLITE_IOERR),
            .openFailed(code: SQLITE_READONLY),
            .openFailed(code: SQLITE_CANTOPEN),
            .stepFailed(code: busyRecovery),
            .stepFailed(code: ioerrShmOpen),
            .openFailed(code: readonlyRecovery)
        ]
        for retryError in retryableErrors {
            copyPrefixes.removeAll()
            var attempts = 0
            let found = try ReadOnlySQLite.withDatabase(
                at: dbURL.path(percentEncoded: false),
                tempPrefix: "gating-retry"
            ) { reader -> Bool in
                attempts += 1
                if attempts == 1 {
                    throw retryError
                }
                return try reader.exists("SELECT 1 FROM items WHERE id = 1 LIMIT 1")
            }
            XCTAssertTrue(found)
            XCTAssertEqual(attempts, 2)
            XCTAssertEqual(copyPrefixes, ["gating-retry"])
        }
    }
}

private extension ReadOnlySQLiteScratchCopyGatingTests {
    func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ReadOnlySQLiteGating-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    func createSampleDB(in dir: URL, name: String) throws -> URL {
        let dbURL = dir.appending(component: name)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path(percentEncoded: false), &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        XCTAssertEqual(sqlite3_exec(handle, "CREATE TABLE items (id INTEGER);", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(handle, "INSERT INTO items VALUES (1);", nil, nil, nil), SQLITE_OK)
        return dbURL
    }
}
