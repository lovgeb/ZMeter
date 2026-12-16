import Foundation
import SQLite3

/// Lightweight read-only SQLite wrapper with busy-timeout handling and an
/// automatic WAL-safe scratch-copy fallback when live read-only access fails.
final class ReadOnlySQLite {
    enum SQLiteError: Error, Equatable {
        case notFound
        case closed
        case openFailed(code: Int32)
        case prepareFailed(code: Int32)
        case stepFailed(code: Int32)
        case copyFailed
    }

    static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    /// Test hook invoked whenever `makeCopy` creates a WAL-safe scratch copy.
    static var onCopyAttempt: ((String) -> Void)?

    private var db: OpaquePointer?

    private init(_ db: OpaquePointer) {
        self.db = db
    }

    deinit {
        close()
    }

    func close() {
        if let db {
            sqlite3_close_v2(db)
            self.db = nil
        }
    }

    /// Opens `path` read-only directly first; if opening fails or `body` throws
    /// a `SQLiteError` (for instance due to WAL shared-memory locking), copies
    /// the database plus `-wal` / `-shm` sidecars to a temporary directory and
    /// retries once. Valid empty query results return immediately without copying.
    static func withDatabase<T>(
        at path: String,
        tempPrefix: String,
        _ body: (ReadOnlySQLite) throws -> T
    ) throws -> T {
        guard FileManager.default.fileExists(atPath: path) else {
            throw SQLiteError.notFound
        }

        do {
            let handle = try openReadOnly(at: path)
            let db = ReadOnlySQLite(handle)
            defer { db.close() }
            return try body(db)
        } catch is SQLiteError {
            // Fall through to WAL-safe scratch copy retry.
        }

        guard let copied = makeCopy(of: path, tempPrefix: tempPrefix) else {
            throw SQLiteError.copyFailed
        }
        defer { try? FileManager.default.removeItem(at: copied.dir) }

        let handle = try openReadOnly(at: copied.dbURL.path)
        let db = ReadOnlySQLite(handle)
        defer { db.close() }
        return try body(db)
    }

    func query(
        _ sql: String,
        bind: ((OpaquePointer) -> Void)? = nil,
        row: (OpaquePointer) -> Void
    ) throws {
        guard let db else { throw SQLiteError.closed }
        var stmt: OpaquePointer?
        let prepareRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepareRC == SQLITE_OK, let prepared = stmt else {
            if let stmt { sqlite3_finalize(stmt) }
            throw SQLiteError.prepareFailed(code: prepareRC)
        }
        defer { sqlite3_finalize(prepared) }
        bind?(prepared)
        while true {
            let stepRC = sqlite3_step(prepared)
            switch stepRC {
            case SQLITE_ROW:
                row(prepared)
            case SQLITE_DONE:
                return
            default:
                throw SQLiteError.stepFailed(code: stepRC)
            }
        }
    }

    func exists(_ sql: String) throws -> Bool {
        var found = false
        try query(sql) { _ in
            found = true
        }
        return found
    }

    static func text(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard let cString = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cString)
    }

    static func int(_ stmt: OpaquePointer, _ index: Int32) -> Int {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return 0 }
        return Int(sqlite3_column_int64(stmt, index))
    }

    static func int64(_ stmt: OpaquePointer, _ index: Int32) -> Int64 {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return 0 }
        return sqlite3_column_int64(stmt, index)
    }

    private static func openReadOnly(at path: String) throws -> OpaquePointer {
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            if let handle { sqlite3_close(handle) }
            throw SQLiteError.openFailed(code: rc)
        }
        sqlite3_busy_timeout(opened, 1000)
        return opened
    }

    private static func makeCopy(of path: String, tempPrefix: String) -> (dir: URL, dbURL: URL)? {
        onCopyAttempt?(tempPrefix)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zmeter-\(tempPrefix)-\(UUID().uuidString)", isDirectory: true)
        let dbFileName = URL(fileURLWithPath: path).lastPathComponent
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for suffix in ["", "-wal", "-shm"] {
                let source = URL(fileURLWithPath: path + suffix)
                guard FileManager.default.fileExists(atPath: source.path) else { continue }
                try FileManager.default.copyItem(
                    at: source,
                    to: dir.appendingPathComponent(dbFileName + suffix)
                )
            }
            return (dir, dir.appendingPathComponent(dbFileName))
        } catch {
            try? FileManager.default.removeItem(at: dir)
            return nil
        }
    }
}
