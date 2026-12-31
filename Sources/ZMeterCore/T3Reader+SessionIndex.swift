import CryptoKit
import Foundation
import SQLite3

/// Extends `T3Reader` to project per-session summaries and per-turn token breakdowns
/// from `~/.t3/userdata/statev2.sqlite` for the Session Explorer index.
public extension T3Reader {
    /// Reads zero-PII per-session summaries from the T3 SQLite projection database.
    /// Returns an empty array when the database does not exist or cannot be read.
    func indexedSessionsSync(
        pricingResolver: LocalPricingResolver = LocalPricingResolver(),
        timeZone: TimeZone = Calendar.current.timeZone,
        maxTurnsPerSession: Int = 250
    ) -> [IndexedSession] {
        let path = dbURL.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else { return [] }

        let dates = ReaderDateParsers()
        dates.syncTimeZone(timeZone)

        let batch: T3SessionDeltaBatch? = try? ReadOnlySQLite.withDatabase(
            at: path,
            tempPrefix: "t3-sessions"
        ) { database in
            try querySessionTurns(
                using: database,
                includeRowID: false,
                rowFilter: nil,
                bind: nil,
                dates: dates
            )
        }
        guard let batch else { return [] }

        let boundedLimit = max(1, maxTurnsPerSession)
        return batch.finalizedBySession.compactMap { opaqueID, bucket in
            let sortedTurns = T3CachedSessionEntry.sortTurns(bucket.turns)
            return T3SessionFoldSnapshot.build(
                opaqueID: opaqueID,
                agentID: bucket.agentID,
                sortedTurns: sortedTurns,
                pricingResolver: pricingResolver,
                maxTurnsPerSession: boundedLimit
            )?.toIndexedSession(dates: dates)
        }
    }
}

extension T3Reader {
    /// Synchronizes T3 sessions using the partitioned disk cache and incremental `rowid` cursor.
    func syncSessionIndex(
        store: inout T3SessionIndexStore,
        request: T3SessionSyncRequest,
        dates: ReaderDateParsers,
        stats: inout SessionIndexScanStats
    ) -> (sessions: [IndexedSession], metrics: T3SessionScanMetrics) {
        store.loadIfNeeded()
        var metrics = T3SessionScanMetrics()

        let path = dbURL.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else {
            store.clearIfNeeded()
            return ([], metrics)
        }

        let signature = ReadOnlySQLite.fileSignature(at: path)
        if let cached = store.cachedSessionsIfIdle(signature: signature, request: request, dates: dates) {
            stats.cacheHits += 1
            metrics.cacheHitWithoutSQLite = true
            return (cached, metrics)
        }

        stats.sqliteOpened += 1
        let context = T3SessionSyncContext(signature: signature, request: request, dates: dates)
        let synced: [IndexedSession]? = try? ReadOnlySQLite.withDatabase(
            at: path,
            tempPrefix: "t3-sessions"
        ) { database in
            try runSessionSyncQuery(
                using: database,
                store: &store,
                context: context,
                metrics: &metrics
            )
        }

        guard let synced else { return ([], metrics) }
        return (synced, metrics)
    }

    private func runSessionSyncQuery(
        using database: ReadOnlySQLite,
        store: inout T3SessionIndexStore,
        context: T3SessionSyncContext,
        metrics: inout T3SessionScanMetrics
    ) throws -> [IndexedSession] {
        let watermark = try querySessionWatermark(using: database)
        metrics.watermarkChecked = true

        if store.isWatermarkUnchanged(watermark, request: context.request) {
            let persisted = store.updateSignatureOnly(context.signature, now: context.request.now)
            metrics.coldWritten = persisted.coldWritten
            metrics.hotWritten = persisted.hotWritten
            return store.materializeAll(dates: context.dates, pricingResolver: context.request.pricingResolver)
        }

        if let cursor = store.incrementalCursor(watermark: watermark, request: context.request) {
            let deltaBatch = try queryIncrementalTurns(
                using: database,
                lastRowID: cursor.lastRowID,
                pendingRowIDs: cursor.pendingRowIDs,
                dates: context.dates
            )
            metrics.turnRowsScanned += deltaBatch.rowsScanned
            if store.applyIncrementalDelta(
                deltaBatch,
                watermark: watermark,
                signature: context.signature,
                request: context.request
            ) {
                let persisted = store.persistIfNeeded(now: context.request.now)
                metrics.coldWritten = persisted.coldWritten
                metrics.hotWritten = persisted.hotWritten
                return store.materializeAll(dates: context.dates, pricingResolver: context.request.pricingResolver)
            }
        }

        let fullBatch = try querySessionTurns(
            using: database,
            includeRowID: watermark.supportsRowID,
            rowFilter: nil,
            bind: nil,
            dates: context.dates
        )
        metrics.turnRowsScanned += fullBatch.rowsScanned
        metrics.didFullRebuild = true
        let sessions = store.replaceAll(
            from: fullBatch,
            watermark: watermark,
            signature: context.signature,
            request: context.request,
            dates: context.dates
        )
        let persisted = store.persistIfNeeded(now: context.request.now)
        metrics.coldWritten = persisted.coldWritten
        metrics.hotWritten = persisted.hotWritten
        return sessions
    }

    private func querySessionWatermark(using database: ReadOnlySQLite) throws -> T3SessionWatermark {
        var watermark = T3SessionWatermark()
        do {
            try database.query("""
            SELECT COUNT(*), COALESCE(MAX(rowid), 0)
            FROM orchestration_v2_projection_provider_turns
            """) { stmt in
                watermark = T3SessionWatermark(
                    totalTurnCount: Int(sqlite3_column_int64(stmt, 0)),
                    maxRowID: ReadOnlySQLite.int64(stmt, 1),
                    supportsRowID: true
                )
            }
            return watermark
        } catch ReadOnlySQLite.SQLiteError.prepareFailed {
            try database.query("""
            SELECT COUNT(*)
            FROM orchestration_v2_projection_provider_turns
            """) { stmt in
                watermark = T3SessionWatermark(
                    totalTurnCount: Int(sqlite3_column_int64(stmt, 0)),
                    maxRowID: 0,
                    supportsRowID: false
                )
            }
            return watermark
        }
    }

    private func queryIncrementalTurns(
        using database: ReadOnlySQLite,
        lastRowID: Int64,
        pendingRowIDs: [Int64],
        dates: ReaderDateParsers
    ) throws -> T3SessionDeltaBatch {
        let rowFilter: String
        if pendingRowIDs.isEmpty {
            rowFilter = "t.rowid > ?1"
        } else {
            let placeholders = (0 ..< pendingRowIDs.count).map { "?\($0 + 2)" }.joined(separator: ", ")
            rowFilter = "t.rowid > ?1 OR t.rowid IN (\(placeholders))"
        }
        return try querySessionTurns(
            using: database,
            includeRowID: true,
            rowFilter: rowFilter,
            bind: { stmt in
                sqlite3_bind_int64(stmt, 1, lastRowID)
                for (index, rowID) in pendingRowIDs.enumerated() {
                    sqlite3_bind_int64(stmt, Int32(index + 2), rowID)
                }
            },
            dates: dates
        )
    }

    private func querySessionTurns(
        using database: ReadOnlySQLite,
        includeRowID: Bool,
        rowFilter: String?,
        bind: ((OpaquePointer) -> Void)?,
        dates: ReaderDateParsers
    ) throws -> T3SessionDeltaBatch {
        var batch = T3SessionDeltaBatch()
        let sql = Self.sessionTurnsSQL(includeRowID: includeRowID, rowFilter: rowFilter)
        try database.query(sql, bind: bind) { stmt in
            batch.rowsScanned += 1
            let rowID = ReadOnlySQLite.int64(stmt, 0)
            let completedStr = ReadOnlySQLite.text(stmt, 4)
            let isCompleted = completedStr.map { !$0.isEmpty } ?? false
            if includeRowID, !isCompleted {
                batch.nextPendingRowIDs.insert(rowID)
            }
            guard let decoded = decodeTurnRow(
                from: stmt,
                rowID: rowID,
                completedStr: completedStr,
                isCompleted: isCompleted,
                dates: dates
            ) else { return }
            let opaqueID = Self.opaqueSessionID(agentID: decoded.agentID, rawSessionID: decoded.rawSessionID)
            batch.record(opaqueID: opaqueID, agentID: decoded.agentID, turn: decoded.turn, supportsRowID: includeRowID)
        }
        return batch
    }

    private func decodeTurnRow(
        from stmt: OpaquePointer,
        rowID: Int64,
        completedStr: String?,
        isCompleted: Bool,
        dates: ReaderDateParsers
    ) -> T3DecodedTurnRow? {
        guard let rawSessionID = ReadOnlySQLite.text(stmt, 1), !rawSessionID.isEmpty,
              let provider = ReadOnlySQLite.text(stmt, 2), !provider.isEmpty else { return nil }
        let startedStr = ReadOnlySQLite.text(stmt, 5)
        let parsedCompleted = completedStr.flatMap { $0.isEmpty ? nil : dates.parseISO8601($0) }
        guard let timestamp = parsedCompleted ?? startedStr.flatMap(dates.parseISO8601) else { return nil }

        let input = SafeNumerics.clampNonNegative(Int(ReadOnlySQLite.int64(stmt, 6)))
        let output = SafeNumerics.clampNonNegative(Int(ReadOnlySQLite.int64(stmt, 7)))
        let cacheRead = SafeNumerics.clampNonNegative(Int(ReadOnlySQLite.int64(stmt, 8)))
        let cacheWrite = SafeNumerics.clampNonNegative(Int(ReadOnlySQLite.int64(stmt, 9)))
        let reasoning = SafeNumerics.clampNonNegative(Int(ReadOnlySQLite.int64(stmt, 10)))
        guard SafeNumerics.sumSaturating(input, output, cacheRead, cacheWrite, reasoning) > 0 else {
            return nil
        }

        let turn = T3SessionRawTurn(
            rowID: rowID,
            timestamp: timestamp,
            model: ReadOnlySQLite.text(stmt, 3) ?? "unknown",
            input: input,
            output: output,
            cacheRead: cacheRead,
            cacheWrite: cacheWrite,
            reasoning: reasoning,
            isCompleted: isCompleted
        )
        return T3DecodedTurnRow(rawSessionID: rawSessionID, agentID: agentID(for: provider), turn: turn)
    }

    private static func sessionTurnsSQL(includeRowID: Bool, rowFilter: String?) -> String {
        let rowIDExpr = includeRowID ? "t.rowid" : "0"
        let whereClause = rowFilter.map { "\nWHERE \($0)" } ?? ""
        return """
        SELECT \(rowIDExpr),
               COALESCE(NULLIF(pth.provider_session_id, ''), pth.provider_thread_id),
               pth.provider,
               json_extract(ps.payload_json, '$.model'),
               t.completed_at,
               t.started_at,
               json_extract(t.payload_json, '$.turnTokenUsage.inputTokens'),
               json_extract(t.payload_json, '$.turnTokenUsage.outputTokens'),
               json_extract(t.payload_json, '$.turnTokenUsage.cachedInputTokens'),
               json_extract(t.payload_json, '$.turnTokenUsage.cacheCreationTokens'),
               json_extract(t.payload_json, '$.turnTokenUsage.reasoningTokens')
        FROM orchestration_v2_projection_provider_turns t
        JOIN orchestration_v2_projection_provider_threads pth
          ON t.provider_thread_id = pth.provider_thread_id
        LEFT JOIN orchestration_v2_projection_provider_sessions ps
          ON pth.provider_session_id = ps.provider_session_id\(whereClause)
        """
    }

    private static func opaqueSessionID(agentID: String, rawSessionID: String) -> String {
        let digest = SHA256.hash(data: Data("\(agentID):\(rawSessionID)".utf8))
        let hex = digest.prefix(6).map { String(format: "%02x", $0) }.joined()
        return "t3-\(hex)"
    }
}

private struct T3SessionSyncContext {
    let signature: SQLiteFileSignature?
    let request: T3SessionSyncRequest
    let dates: ReaderDateParsers
}

private struct T3DecodedTurnRow {
    let rawSessionID: String
    let agentID: String
    let turn: T3SessionRawTurn
}
