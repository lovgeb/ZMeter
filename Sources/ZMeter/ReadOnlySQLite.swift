import Foundation
import SQLite3

/// Lightweight read-only SQLite wrapper with busy-timeout handling and an
/// automatic WAL-safe scratch-copy fallback when live read-only access fails.
final class ReadOnlySQLite {
    enum Stage: String {
        case open
        case copy
        case prepare
        case step
    }

    static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    static var onCopy: ((String) -> Void)?

    private var db: OpaquePointer?
    private let dbPath: String
    private let logger: ZMeterLogger

    private init(_ db: OpaquePointer, path: String, logger: ZMeterLogger) {
        self.db = db
        self.dbPath = path
        self.logger = logger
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
        logger: ZMeterLogger = .shared,
        _ body: (ReadOnlySQLite) -> T?
    ) -> T? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }

        if let handle = openReadOnly(at: path, tempPrefix: tempPrefix, logger: logger) {
            let db = ReadOnlySQLite(handle, path: path, logger: logger)
            let result = body(db)
            db.close()
            if let result {
                return result
            }
        }

        guard let copied = makeCopy(of: path, tempPrefix: tempPrefix, logger: logger) else { return nil }
        defer { try? FileManager.default.removeItem(at: copied.dir) }

        guard let handle = openReadOnly(at: copied.dbURL.path(percentEncoded: false), tempPrefix: tempPrefix, logger: logger) else { return nil }
        let db = ReadOnlySQLite(handle, path: copied.dbURL.path(percentEncoded: false), logger: logger)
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
        let prepareRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepareRC == SQLITE_OK, let prepared = stmt else {
            let errMsg = Self.sqliteErrorMessage(db)
            logger.error(
                "SQLite prepare failed: \(errMsg)",
                category: "sqlite",
                stage: Stage.prepare.rawValue,
                code: prepareRC,
                metadata: ["path": dbPath]
            )
            if let stmt { sqlite3_finalize(stmt) }
            return false
        }
        defer { sqlite3_finalize(prepared) }
        bind?(prepared)
        while true {
            let stepRC = sqlite3_step(prepared)
            switch stepRC {
            case SQLITE_ROW:
                row(prepared)
            case SQLITE_DONE:
                return true
            default:
                let errMsg = Self.sqliteErrorMessage(db)
                logger.error(
                    "SQLite step failed: \(errMsg)",
                    category: "sqlite",
                    stage: Stage.step.rawValue,
                    code: stepRC,
                    metadata: ["path": dbPath]
                )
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

    private static func sqliteErrorMessage(_ db: OpaquePointer?) -> String {
        guard let db, let cStr = sqlite3_errmsg(db) else {
            return "unknown sqlite error"
        }
        return String(cString: cStr)
    }

    private static func openReadOnly(
        at path: String,
        tempPrefix: String,
        logger: ZMeterLogger
    ) -> OpaquePointer? {
        var handle: OpaquePointer?
        let openRC = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil)
        guard openRC == SQLITE_OK, let opened = handle else {
            let errMsg = sqliteErrorMessage(handle)
            logger.error(
                "SQLite open failed: \(errMsg)",
                category: "sqlite",
                stage: Stage.open.rawValue,
                code: openRC,
                metadata: ["path": path, "reader": tempPrefix]
            )
            if let handle { sqlite3_close(handle) }
            return nil
        }
        sqlite3_busy_timeout(opened, 1000)
        return opened
    }

    private static func makeCopy(
        of path: String,
        tempPrefix: String,
        logger: ZMeterLogger
    ) -> (dir: URL, dbURL: URL)? {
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
            logger.error(
                "SQLite scratch copy failed: \(error.localizedDescription)",
                category: "sqlite",
                stage: Stage.copy.rawValue,
                code: Int32((error as NSError).code),
                metadata: ["path": path, "reader": tempPrefix]
            )
            try? FileManager.default.removeItem(at: dir)
            return nil
        }
    }
}
