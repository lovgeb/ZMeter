import Foundation
import SQLite3

/// File-metadata fingerprint for a SQLite database and its optional `-wal`
/// sidecar, used to skip SQLite opens on idle refreshes without missing
/// WAL-only writes.
public struct SQLiteFileSignature: Codable, Equatable {
    public var dbMtime: Double
    public var dbSize: Int64
    public var walMtime: Double?
    public var walSize: Int64?

    public init(
        dbMtime: Double,
        dbSize: Int64,
        walMtime: Double? = nil,
        walSize: Int64? = nil
    ) {
        self.dbMtime = dbMtime
        self.dbSize = dbSize
        self.walMtime = walMtime
        self.walSize = walSize
    }
}

/// Lightweight read-only SQLite wrapper with busy-timeout handling and an
/// automatic WAL-safe scratch-copy fallback when live read-only access fails.
public final class ReadOnlySQLite {
    public enum Stage: String {
        case open
        case copy
        case prepare
        case step
    }

    public enum SQLiteError: Error, Equatable {
        case notFound
        case closed
        case openFailed(code: Int32)
        case prepareFailed(code: Int32)
        case stepFailed(code: Int32)
        case copyFailed

        /// Returns `true` only for lock, contention, and WAL-access SQLite
        /// result codes where retrying on a scratch copy can resolve the
        /// failure. Deterministic errors (`SQLITE_ERROR`, `SQLITE_CORRUPT`,
        /// `SQLITE_NOTADB`, `SQLITE_PERM`, `.notFound`, `.closed`,
        /// `.copyFailed`) return `false`.
        public var shouldRetryWithScratchCopy: Bool {
            switch self {
            case let .openFailed(code), let .prepareFailed(code), let .stepFailed(code):
                switch code & 0xFF {
                case SQLITE_BUSY, SQLITE_LOCKED, SQLITE_PROTOCOL, SQLITE_IOERR, SQLITE_READONLY, SQLITE_CANTOPEN:
                    true
                default:
                    false
                }
            case .notFound, .closed, .copyFailed:
                false
            }
        }
    }

    public static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    public static var onCopy: ((String) -> Void)?
    /// Test hook invoked whenever `makeCopy` creates a WAL-safe scratch copy.
    public static var onCopyAttempt: ((String) -> Void)?

    private var db: OpaquePointer?
    private let dbPath: String
    private let logger: ZMeterLogger

    private init(_ db: OpaquePointer, path: String, logger: ZMeterLogger) {
        self.db = db
        dbPath = path
        self.logger = logger
    }

    deinit {
        close()
    }

    public func close() {
        if let db {
            sqlite3_close_v2(db)
            self.db = nil
        }
    }

    /// Captures modification time and byte size for `dbPath` and its optional
    /// `-wal` sidecar so readers can skip SQLite opens when both are unchanged.
    public static func fileSignature(at dbPath: String) -> SQLiteFileSignature? {
        guard let dbMeta = fileMetadata(at: dbPath) else { return nil }
        let walMeta = fileMetadata(at: dbPath + "-wal")
        return SQLiteFileSignature(
            dbMtime: dbMeta.mtime,
            dbSize: dbMeta.size,
            walMtime: walMeta?.mtime,
            walSize: walMeta?.size
        )
    }

    private static func fileMetadata(at path: String) -> (mtime: Double, size: Int64)? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let modified = attrs[.modificationDate] as? Date,
              let size = attrs[.size] as? NSNumber else { return nil }
        return (modified.timeIntervalSince1970, size.int64Value)
    }

    /// Opens `path` read-only directly first; if opening fails or `body` throws
    /// a retryable `SQLiteError` (lock, contention, or WAL-access errors),
    /// copies the database plus `-wal` / `-shm` sidecars to a temporary
    /// directory and retries once. Valid empty query results and deterministic
    /// SQLite errors return or throw immediately without copying.
    public static func withDatabase<T>(
        at path: String,
        tempPrefix: String,
        logger: ZMeterLogger = .shared,
        _ body: (ReadOnlySQLite) throws -> T
    ) throws -> T {
        guard FileManager.default.fileExists(atPath: path) else {
            throw SQLiteError.notFound
        }

        do {
            let handle = try openReadOnly(at: path, tempPrefix: tempPrefix, logger: logger)
            let db = ReadOnlySQLite(handle, path: path, logger: logger)
            defer { db.close() }
            return try body(db)
        } catch let error as SQLiteError where error.shouldRetryWithScratchCopy {
            // Fall through to WAL-safe scratch copy retry.
        }

        guard let copied = makeCopy(of: path, tempPrefix: tempPrefix, logger: logger) else {
            throw SQLiteError.copyFailed
        }
        defer { try? FileManager.default.removeItem(at: copied.dir) }

        let copyPath = copied.dbURL.path(percentEncoded: false)
        let handle = try openReadOnly(at: copyPath, tempPrefix: tempPrefix, logger: logger)
        let db = ReadOnlySQLite(handle, path: copyPath, logger: logger)
        defer { db.close() }
        return try body(db)
    }

    public func query(
        _ sql: String,
        bind: ((OpaquePointer) -> Void)? = nil,
        row: (OpaquePointer) -> Void
    ) throws {
        guard let db else { throw SQLiteError.closed }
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
                let errMsg = Self.sqliteErrorMessage(db)
                logger.error(
                    "SQLite step failed: \(errMsg)",
                    category: "sqlite",
                    stage: Stage.step.rawValue,
                    code: stepRC,
                    metadata: ["path": dbPath]
                )
                throw SQLiteError.stepFailed(code: stepRC)
            }
        }
    }

    public func exists(_ sql: String) throws -> Bool {
        var found = false
        try query(sql) { _ in
            found = true
        }
        return found
    }

    public static func text(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard let cString = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cString)
    }

    public static func int(_ stmt: OpaquePointer, _ index: Int32) -> Int {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return 0 }
        return Int(sqlite3_column_int64(stmt, index))
    }

    public static func int64(_ stmt: OpaquePointer, _ index: Int32) -> Int64 {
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
    ) throws -> OpaquePointer {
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
            throw SQLiteError.openFailed(code: openRC)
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
        onCopyAttempt?(tempPrefix)
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-\(tempPrefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        let dbFileName = URL(filePath: path).lastPathComponent
        do {
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try ReadOnlySQLiteFileSecurity.verifyAndTightenDirectory(at: dir)
            for suffix in ["", "-wal", "-shm"] {
                let source = URL(filePath: path + suffix)
                let destination = dir.appending(component: dbFileName + suffix)
                try ReadOnlySQLiteFileSecurity.copyRegularFile(
                    from: source,
                    to: destination,
                    ignoreMissingSource: !suffix.isEmpty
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
