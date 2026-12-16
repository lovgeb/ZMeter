import Foundation
import SQLite3

/// Lightweight read-only SQLite wrapper with busy-timeout handling and an
/// automatic WAL-safe scratch-copy fallback when live read-only access fails.
final class ReadOnlySQLite {
    static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    static var onCopy: ((String) -> Void)?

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

    /// Opens `path` read-only directly first; if opening or `body` returns nil
    /// (for instance due to WAL shared-memory locking), copies the database plus
    /// `-wal` / `-shm` sidecars to a temporary directory and retries once.
    static func withDatabase<T>(
        at path: String,
        tempPrefix: String,
        _ body: (ReadOnlySQLite) -> T?
    ) -> T? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }

        if let handle = openReadOnly(at: path) {
            let db = ReadOnlySQLite(handle)
            let result = body(db)
            db.close()
            if let result {
                return result
            }
        }

        guard let copied = makeCopy(of: path, tempPrefix: tempPrefix) else { return nil }
        defer { try? FileManager.default.removeItem(at: copied.dir) }

        guard let handle = openReadOnly(at: copied.dbURL.path(percentEncoded: false)) else { return nil }
        let db = ReadOnlySQLite(handle)
        let result = body(db)
        db.close()
        return result
    }

    func query(
        _ sql: String,
        bind: ((OpaquePointer) -> Void)? = nil,
        row: (OpaquePointer) -> Void
    ) -> Bool {
        guard let db else { return false }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
              let prepared = stmt else {
            if let stmt { sqlite3_finalize(stmt) }
            return false
        }
        defer { sqlite3_finalize(prepared) }
        bind?(prepared)
        while true {
            switch sqlite3_step(prepared) {
            case SQLITE_ROW:
                row(prepared)
            case SQLITE_DONE:
                return true
            default:
                return false
            }
        }
    }

    func exists(_ sql: String) -> Bool? {
        var found = false
        let ok = query(sql) { _ in
            found = true
        }
        return ok ? found : nil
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

    private static func openReadOnly(at path: String) -> OpaquePointer? {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let opened = handle else {
            if let handle { sqlite3_close(handle) }
            return nil
        }
        sqlite3_busy_timeout(opened, 1000)
        return opened
    }

    private static func makeCopy(of path: String, tempPrefix: String) -> (dir: URL, dbURL: URL)? {
        onCopy?(tempPrefix)
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-\(tempPrefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        let dbFileName = URL(filePath: path).lastPathComponent
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for suffix in ["", "-wal", "-shm"] {
                let source = URL(filePath: path + suffix)
                guard FileManager.default.fileExists(atPath: source.path(percentEncoded: false)) else { continue }
                try FileManager.default.copyItem(
                    at: source,
                    to: dir.appending(component: dbFileName + suffix)
                )
            }
            return (dir, dir.appending(component: dbFileName))
        } catch {
            try? FileManager.default.removeItem(at: dir)
            return nil
        }
    }
}
