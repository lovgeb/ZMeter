import Foundation
import SQLite3

/// The DevEco agent (华为 DevEco Studio / deveco CLI 搭载的鸿蒙开发智能体) is
/// an OpenCode-family agent: per-message token totals live in the `data` JSON
/// of the `message` table in `~/.local/share/deveco/deveco.db`. tokscale does
/// not know this format, so ZMeter reads it directly and merges the result
/// into the snapshot as the separate "deveco" client.
///
/// Refreshes are gated by file metadata (`deveco.db` + `-wal` mtime/size) so
/// idle cycles skip SQLite entirely. Active cycles check global row count and
/// `MAX(time_updated)`, query only sessions changed at or after the global
/// watermark, and incrementally fold rows keyed by SQLite `rowid`.
public struct DevecoSummary: Sendable {
    /// day key ("yyyy-MM-dd", local) → model id (lowercased) → usage
    public var daily: DailyUsageTable = [:]
    public var lastActivity: Date?
}

public final class DevecoReader {
    public static let shared = DevecoReader()
    public static let clientID = "deveco"
    /// Activity within this window counts the agent as "working now".
    public static let activeWindow: TimeInterval = 15 * 60

    private let queue = DispatchQueue(label: "zmeter.deveco", qos: .utility)
    private let customDBURL: URL?
    private let cacheName: String?
    private let cacheDir: URL
    /// Partitioned incremental cache persisted to `<base>-cold.json` and `<base>-hot.json`.
    private var store: DevecoCacheStore
    private var cacheLoaded = false
    private let dates = ReaderDateParsers()

    /// Counters for unit tests verifying idle skips and incremental scans.
    private(set) var databaseOpenCount = 0
    private(set) var fullRescanCount = 0
    private(set) var scannedRowCount = 0

    public init(
        dbURL: URL? = nil,
        cacheName: String? = "deveco-v2.json",
        cacheDir: URL = ReaderDiskCache.cacheDir,
        coldThrottleInterval: TimeInterval = ReaderDiskCache.defaultColdThrottleInterval
    ) {
        customDBURL = dbURL
        self.cacheName = cacheName
        self.cacheDir = cacheDir
        store = DevecoCacheStore(coldThrottleInterval: coldThrottleInterval)
    }

    private var dbURL: URL {
        customDBURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".local/share/deveco/deveco.db")
    }

    public func summary(completion: @escaping (DevecoSummary) -> Void) {
        queue.async {
            completion(self.summarySync())
        }
    }

    public func summarySync() -> DevecoSummary {
        let now = Date()
        loadCacheIfNeeded(now: now)

        let path = dbURL.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else {
            clearStateIfNeeded(now: now)
            return merged()
        }

        let currentSignature = fileSignature(at: path)
        if let currentSignature, store.fileSignature == currentSignature {
            if store.hasPendingLegacyMigration, let cacheName {
                store.persistIfNeeded(name: cacheName, in: cacheDir, now: now)
            }
            return merged()
        }

        let dbShrank = if let currentSignature, let previousSignature = store.fileSignature {
            currentSignature.dbSize < previousSignature.dbSize
        } else {
            false
        }

        dates.syncTimeZone(Calendar.current.timeZone)
        databaseOpenCount += 1
        _ = try? ReadOnlySQLite.withDatabase(at: path, tempPrefix: "deveco") { database in
            try syncWatermarks(using: database, fileSignature: currentSignature, dbShrank: dbShrank, now: now)
        }
        return merged()
    }

    private func loadCacheIfNeeded(now: Date) {
        guard !cacheLoaded else { return }
        cacheLoaded = true
        guard let cacheName else { return }
        store.load(name: cacheName, in: cacheDir, now: now)
    }

    private func clearStateIfNeeded(now: Date) {
        guard store.hasState else { return }
        store.clearAll()
        if let cacheName {
            store.persistIfNeeded(name: cacheName, in: cacheDir, now: now)
        }
    }

    // MARK: - File Metadata

    private func fileSignature(at dbPath: String) -> DevecoFileSignature? {
        guard let dbMeta = fileMetadata(at: dbPath) else { return nil }
        let walMeta = fileMetadata(at: dbPath + "-wal")
        return DevecoFileSignature(
            dbMtime: dbMeta.mtime,
            dbSize: dbMeta.size,
            walMtime: walMeta?.mtime,
            walSize: walMeta?.size
        )
    }

    private func fileMetadata(at path: String) -> (mtime: Double, size: Int64)? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let modified = attrs[.modificationDate] as? Date,
              let size = attrs[.size] as? NSNumber else { return nil }
        return (modified.timeIntervalSince1970, size.int64Value)
    }

    // MARK: - Queries

    /// Prefix filter skips multi-megabyte `"role":"user"` inline diff blobs
    /// before SQLite runs `json_extract` over them.
    private static let sessionSQL = """
    SELECT rowid, time_created, json_extract(data,
        '$.role', '$.modelID',
        '$.tokens.input', '$.tokens.output',
        '$.tokens.cache.read', '$.tokens.cache.write',
        '$.tokens.reasoning')
    FROM message
    WHERE session_id = ? AND time_updated >= ? AND substr(data, 1, 64) LIKE '%"role":"assistant"%'
    """

    private static let changedSessionsSQL = """
    SELECT session_id, MAX(time_updated)
    FROM message
    WHERE time_updated >= ?
    GROUP BY session_id
    """

    /// Compares global row count and watermark with the cache, incrementally
    /// folds only changed sessions at or after `globalWatermark`, and falls
    /// back to pruning + full session rescans on deletion, regression, or shrink.
    private func syncWatermarks(
        using database: ReadOnlySQLite,
        fileSignature: DevecoFileSignature?,
        dbShrank: Bool,
        now: Date
    ) throws {
        var totalRows: Int64 = 0
        var maxUpdated: Int64 = 0
        try database.query("SELECT COUNT(*), MAX(time_updated) FROM message") { stmt in
            totalRows = ReadOnlySQLite.int64(stmt, 0)
            maxUpdated = ReadOnlySQLite.int64(stmt, 1)
        }

        let hasBaseline = store.hasBaseline
        if hasBaseline, !dbShrank, totalRows == store.totalRows, maxUpdated == store.globalWatermark {
            if store.fileSignature != fileSignature || store.hasPendingLegacyMigration {
                store.updateFileSignature(fileSignature)
                if let cacheName {
                    store.persistIfNeeded(name: cacheName, in: cacheDir, now: now)
                }
            }
            return
        }

        var nextStore = store
        if totalRows == 0 {
            nextStore.clearAll()
            commitStore(&nextStore, globalWatermark: 0, totalRows: 0, fileSignature: fileSignature, now: now)
            return
        }

        let needsFullRebuild = dbShrank || totalRows < nextStore.totalRows || maxUpdated < nextStore.globalWatermark
        let rowsScannedThisPass: Int
        if needsFullRebuild {
            rowsScannedThisPass = try rebuildAllSessions(
                into: &nextStore,
                maxUpdated: maxUpdated,
                using: database,
                now: now
            )
            fullRescanCount += 1
        } else {
            let lowerBound = hasBaseline ? nextStore.globalWatermark : Int64.min
            rowsScannedThisPass = try syncChangedSessions(
                into: &nextStore,
                since: lowerBound,
                using: database,
                now: now
            )
        }

        scannedRowCount += rowsScannedThisPass
        commitStore(
            &nextStore,
            globalWatermark: maxUpdated,
            totalRows: totalRows,
            fileSignature: fileSignature,
            now: now
        )
    }

    private func commitStore(
        _ nextStore: inout DevecoCacheStore,
        globalWatermark: Int64,
        totalRows: Int64,
        fileSignature: DevecoFileSignature?,
        now: Date
    ) {
        nextStore.commitMetadata(
            globalWatermark: globalWatermark,
            totalRows: totalRows,
            fileSignature: fileSignature
        )
        if let cacheName {
            nextStore.persistIfNeeded(name: cacheName, in: cacheDir, now: now)
        }
        store = nextStore
    }

    private func merged() -> DevecoSummary {
        var daily: DailyUsageTable = [:]
        var last: Date?
        store.forEachSession { _, entry in
            DayModelUsage.merge(entry.daily, into: &daily)
            if let entryLastSec = entry.last {
                let entryLast = Date(timeIntervalSince1970: entryLastSec)
                if entryLast > (last ?? .distantPast) { last = entryLast }
            }
        }
        return DevecoSummary(daily: daily, lastActivity: last)
    }

    /// JSON null / missing / non-numeric / negative all read as 0.
    private func number(_ value: Any?) -> Int {
        SafeNumerics.clampNonNegative((value as? NSNumber)?.intValue ?? 0)
    }
}

private extension DevecoReader {
    func rebuildAllSessions(
        into nextStore: inout DevecoCacheStore,
        maxUpdated: Int64,
        using database: ReadOnlySQLite,
        now: Date
    ) throws -> Int {
        var activeSessions = Set<String>()
        try database.query("SELECT DISTINCT session_id FROM message") { stmt in
            if let sessionID = ReadOnlySQLite.text(stmt, 0) { activeSessions.insert(sessionID) }
        }

        var rebuiltSessions: [String: DevecoCachedSession] = [:]
        var scannedTotal = 0
        for sessionID in activeSessions {
            var rebuilt = DevecoCachedSession(watermark: maxUpdated, daily: [:], last: nil, messages: [:])
            scannedTotal += try autoreleasepool {
                try applyDelta(to: &rebuilt, sessionID: sessionID, since: Int64.min, using: database)
            }
            rebuiltSessions[sessionID] = rebuilt
        }
        nextStore.replaceAllSessions(rebuiltSessions, now: now)
        return scannedTotal
    }

    func syncChangedSessions(
        into nextStore: inout DevecoCacheStore,
        since lowerBound: Int64,
        using database: ReadOnlySQLite,
        now: Date
    ) throws -> Int {
        var changedSessions: [(id: String, watermark: Int64)] = []
        try database.query(
            Self.changedSessionsSQL,
            bind: { sqlite3_bind_int64($0, 1, lowerBound) },
            row: { stmt in
                if let sessionID = ReadOnlySQLite.text(stmt, 0) {
                    changedSessions.append((sessionID, ReadOnlySQLite.int64(stmt, 1)))
                }
            }
        )

        var scannedTotal = 0
        var updatedIDs = Set<String>()
        for (sessionID, sessionWatermark) in changedSessions {
            let existing = nextStore[sessionID]
            var session = existing
                ?? DevecoCachedSession(watermark: sessionWatermark, daily: [:], last: nil, messages: [:])
            let since = existing != nil ? session.watermark : Int64.min
            scannedTotal += try autoreleasepool {
                try applyDelta(to: &session, sessionID: sessionID, since: since, using: database)
            }
            session.watermark = max(session.watermark, sessionWatermark)
            nextStore.setSession(session, forKey: sessionID, wasCached: existing != nil, now: now)
            updatedIDs.insert(sessionID)
        }
        nextStore.compactStaleHot(now: now, recentlyUpdated: updatedIDs)
        return scannedTotal
    }

    func applyDelta(
        to session: inout DevecoCachedSession,
        sessionID: String,
        since: Int64,
        using database: ReadOnlySQLite
    ) throws -> Int {
        var scanned = 0
        try database.query(
            Self.sessionSQL,
            bind: { stmt in
                sqlite3_bind_text(stmt, 1, sessionID, -1, ReadOnlySQLite.transient)
                sqlite3_bind_int64(stmt, 2, since)
            },
            row: { stmt in
                scanned += 1
                self.foldRow(stmt, into: &session)
            }
        )
        return scanned
    }

    func foldRow(_ stmt: OpaquePointer, into session: inout DevecoCachedSession) {
        let rowID = ReadOnlySQLite.int64(stmt, 0)
        let createdSec = Double(ReadOnlySQLite.int64(stmt, 1)) / 1000
        let created = Date(timeIntervalSince1970: createdSec)
        guard let payload = ReadOnlySQLite.text(stmt, 2),
              let raw = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [Any],
              raw.count >= 7, raw[0] as? String == "assistant" else { return }

        // role, modelID, input, output, cacheRead, cacheWrite, reasoning
        let usage = DayModelUsage(
            messages: 1,
            input: number(raw[2]),
            output: number(raw[3]),
            cacheRead: number(raw[4]),
            cacheWrite: number(raw[5]),
            reasoning: number(raw[6])
        )
        let model = (raw[1] as? String)?.lowercased() ?? "unknown"
        let day = dates.dayKey(for: created)

        if let previous = session.messages[rowID] {
            subtract(previous, from: &session.daily)
        }

        var models = session.daily[day] ?? [:]
        models[model, default: DayModelUsage()].add(usage)
        session.daily[day] = models
        session.messages[rowID] = DevecoCachedMessage(day: day, model: model, usage: usage)

        if createdSec > (session.last ?? -.infinity) {
            session.last = createdSec
        }
    }

    func subtract(_ previous: DevecoCachedMessage, from daily: inout DailyUsageTable) {
        guard var prevModels = daily[previous.day],
              var existing = prevModels[previous.model] else { return }
        existing.subtract(previous.usage)
        if existing.messages <= 0, existing.tokens <= 0 {
            prevModels.removeValue(forKey: previous.model)
        } else {
            prevModels[previous.model] = existing
        }
        if prevModels.isEmpty {
            daily.removeValue(forKey: previous.day)
        } else {
            daily[previous.day] = prevModels
        }
    }
}

extension DayModelUsage {
    mutating func subtract(_ other: DayModelUsage) {
        messages = messages.subtractingClampedToZero(other.messages)
        input = input.subtractingClampedToZero(other.input)
        output = output.subtractingClampedToZero(other.output)
        cacheRead = cacheRead.subtractingClampedToZero(other.cacheRead)
        cacheWrite = cacheWrite.subtractingClampedToZero(other.cacheWrite)
        reasoning = reasoning.subtractingClampedToZero(other.reasoning)
    }
}
