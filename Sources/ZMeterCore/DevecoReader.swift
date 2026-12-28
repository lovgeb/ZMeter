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
    private var cachedSummary: DevecoSummary?
    private let dates = ReaderDateParsers()

    /// Counters for unit tests verifying idle skips, incremental scans, and query batching.
    private(set) var databaseOpenCount = 0
    private(set) var fullRescanCount = 0
    private(set) var scannedRowCount = 0
    private(set) var queryCount = 0
    private(set) var mergeCount = 0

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
            return cachedOrMerged()
        }

        let currentSignature = ReadOnlySQLite.fileSignature(at: path)
        if let currentSignature, store.fileSignature == currentSignature {
            if store.hasPendingLegacyMigration, let cacheName {
                store.persistIfNeeded(name: cacheName, in: cacheDir, now: now)
            }
            return cachedOrMerged()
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
        return cachedOrMerged()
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
        cachedSummary = nil
        if let cacheName {
            store.persistIfNeeded(name: cacheName, in: cacheDir, now: now)
        }
    }

    // MARK: - Queries

    /// Prefix filter skips multi-megabyte `"role":"user"` inline diff blobs
    /// before SQLite runs `json_extract` over them.
    private static let batchedMessagesSQL = """
    SELECT session_id, rowid, time_created, time_updated, json_extract(data,
        '$.role', '$.modelID',
        '$.tokens.input', '$.tokens.output',
        '$.tokens.cache.read', '$.tokens.cache.write',
        '$.tokens.reasoning')
    FROM message
    WHERE time_updated >= ? AND substr(data, 1, 64) LIKE '%"role":"assistant"%'
    """

    /// Compares global row count and watermark with the cache, incrementally
    /// folds changed messages at or after `globalWatermark` in a single batched
    /// SQLite scan, and falls back to a single-scan full rebuild on deletion,
    /// regression, or shrink.
    private func syncWatermarks(
        using database: ReadOnlySQLite,
        fileSignature: SQLiteFileSignature?,
        dbShrank: Bool,
        now: Date
    ) throws {
        let (totalRows, maxUpdated) = try fetchGlobalProbe(using: database)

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

        let needsFullRebuild = shouldFullRebuild(
            dbShrank: dbShrank,
            totalRows: totalRows,
            maxUpdated: maxUpdated,
            store: nextStore
        )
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

    private func fetchGlobalProbe(using database: ReadOnlySQLite) throws -> (totalRows: Int64, maxUpdated: Int64) {
        var totalRows: Int64 = 0
        var maxUpdated: Int64 = 0
        queryCount += 1
        try database.query("SELECT COUNT(*), MAX(time_updated) FROM message") { stmt in
            totalRows = ReadOnlySQLite.int64(stmt, 0)
            maxUpdated = ReadOnlySQLite.int64(stmt, 1)
        }
        return (totalRows, maxUpdated)
    }

    private func shouldFullRebuild(
        dbShrank: Bool,
        totalRows: Int64,
        maxUpdated: Int64,
        store: DevecoCacheStore
    ) -> Bool {
        dbShrank || totalRows < store.totalRows || maxUpdated < store.globalWatermark || store.needsLegacyV1Rebuild
    }

    private func commitStore(
        _ nextStore: inout DevecoCacheStore,
        globalWatermark: Int64,
        totalRows: Int64,
        fileSignature: SQLiteFileSignature?,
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
        cachedSummary = nil
    }

    private func cachedOrMerged() -> DevecoSummary {
        if let cachedSummary {
            return cachedSummary
        }
        let summary = merged()
        cachedSummary = summary
        return summary
    }

    private func merged() -> DevecoSummary {
        mergeCount += 1
        var daily: DailyUsageTable = [:]
        var last: Date?
        store.forEachSession { _, entry in
            DayModelUsage.merge(entry.daily, into: &daily)
            if let entryLastSec = entry.last {
                let entryLast = Date(timeIntervalSince1970: entryLastSec)
                if entryLast > (last ?? .distantPast) { last = entryLast }
            }
        }
        return DevecoSummary(daily: daily, lastActivity: last, revision: UUID())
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
        var rebuiltSessions: [String: DevecoCachedSession] = [:]
        let scannedTotal = try scanMessages(since: Int64.min, using: database) { sessionID, rowUpdated, stmt in
            self.foldRow(
                stmt,
                rowUpdated: rowUpdated,
                into: &rebuiltSessions[
                    sessionID,
                    default: DevecoCachedSession(watermark: maxUpdated, daily: [:], last: nil, messages: [:])
                ]
            )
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
        var sessions: [String: DevecoCachedSession] = [:]
        var cachedIDs = Set<String>()
        let scannedTotal = try scanMessages(since: lowerBound, using: database) { sessionID, rowUpdated, stmt in
            if sessions[sessionID] == nil, let existing = nextStore[sessionID] {
                sessions[sessionID] = existing
                cachedIDs.insert(sessionID)
            }
            self.foldRow(
                stmt,
                rowUpdated: rowUpdated,
                into: &sessions[
                    sessionID,
                    default: DevecoCachedSession(watermark: rowUpdated, daily: [:], last: nil, messages: [:])
                ]
            )
        }

        var updatedIDs = Set<String>()
        updatedIDs.reserveCapacity(sessions.count)
        for (sessionID, session) in sessions {
            nextStore.setSession(
                session,
                forKey: sessionID,
                wasCached: cachedIDs.contains(sessionID),
                now: now
            )
            updatedIDs.insert(sessionID)
        }
        nextStore.compactStaleHot(now: now, recentlyUpdated: updatedIDs)
        return scannedTotal
    }

    func scanMessages(
        since lowerBound: Int64,
        using database: ReadOnlySQLite,
        onRow: (String, Int64, OpaquePointer) -> Void
    ) throws -> Int {
        var scanned = 0
        queryCount += 1
        try database.query(
            Self.batchedMessagesSQL,
            bind: { sqlite3_bind_int64($0, 1, lowerBound) },
            row: { stmt in
                autoreleasepool {
                    guard let sessionID = ReadOnlySQLite.text(stmt, 0) else { return }
                    let rowUpdated = ReadOnlySQLite.int64(stmt, 3)
                    scanned += 1
                    onRow(sessionID, rowUpdated, stmt)
                }
            }
        )
        return scanned
    }

    func foldRow(_ stmt: OpaquePointer, rowUpdated: Int64, into session: inout DevecoCachedSession) {
        session.watermark = max(session.watermark, rowUpdated)
        let rowID = ReadOnlySQLite.int64(stmt, 1)
        let createdSec = Double(ReadOnlySQLite.int64(stmt, 2)) / 1000
        let created = Date(timeIntervalSince1970: createdSec)
        guard let payload = ReadOnlySQLite.text(stmt, 4),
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
