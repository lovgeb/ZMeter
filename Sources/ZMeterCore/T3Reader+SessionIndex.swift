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

        let grouped: [String: T3SessionAccumulator]? = try? ReadOnlySQLite.withDatabase(
            at: path,
            tempPrefix: "t3-sessions"
        ) { database in
            try querySessionTurns(using: database, dates: dates)
        }
        guard let grouped else { return [] }

        return grouped.values.compactMap { acc in
            acc.finalize(
                dates: dates,
                pricingResolver: pricingResolver,
                maxTurnsPerSession: maxTurnsPerSession
            )
        }
    }

    private func querySessionTurns(
        using database: ReadOnlySQLite,
        dates: ReaderDateParsers
    ) throws -> [String: T3SessionAccumulator] {
        var sessions: [String: T3SessionAccumulator] = [:]
        try database.query(Self.sessionTurnsSQL) { stmt in
            guard let row = decodeTurnRow(from: stmt, dates: dates) else { return }
            let key = "\(row.agentID):\(row.rawSessionID)"
            var acc = sessions[key] ?? T3SessionAccumulator(
                opaqueID: Self.opaqueSessionID(agentID: row.agentID, rawSessionID: row.rawSessionID),
                agentID: row.agentID
            )
            acc.append(row.turn)
            sessions[key] = acc
        }
        return sessions
    }

    private func decodeTurnRow(
        from stmt: OpaquePointer,
        dates: ReaderDateParsers
    ) -> T3DecodedTurnRow? {
        guard let rawSessionID = ReadOnlySQLite.text(stmt, 0), !rawSessionID.isEmpty,
              let provider = ReadOnlySQLite.text(stmt, 1), !provider.isEmpty else { return nil }
        let completedStr = ReadOnlySQLite.text(stmt, 3)
        let startedStr = ReadOnlySQLite.text(stmt, 4)
        guard let timestamp = completedStr.flatMap(dates.parseISO8601)
            ?? startedStr.flatMap(dates.parseISO8601) else { return nil }

        let input = SafeNumerics.clampNonNegative(Int(ReadOnlySQLite.int64(stmt, 5)))
        let output = SafeNumerics.clampNonNegative(Int(ReadOnlySQLite.int64(stmt, 6)))
        let cacheRead = SafeNumerics.clampNonNegative(Int(ReadOnlySQLite.int64(stmt, 7)))
        let cacheWrite = SafeNumerics.clampNonNegative(Int(ReadOnlySQLite.int64(stmt, 8)))
        let reasoning = SafeNumerics.clampNonNegative(Int(ReadOnlySQLite.int64(stmt, 9)))
        guard SafeNumerics.sumSaturating(input, output, cacheRead, cacheWrite, reasoning) > 0 else {
            return nil
        }

        let turn = T3RawTurn(
            timestamp: timestamp,
            model: ReadOnlySQLite.text(stmt, 2) ?? "unknown",
            input: input,
            output: output,
            cacheRead: cacheRead,
            cacheWrite: cacheWrite,
            reasoning: reasoning
        )
        return T3DecodedTurnRow(rawSessionID: rawSessionID, agentID: agentID(for: provider), turn: turn)
    }

    private static let sessionTurnsSQL = """
    SELECT COALESCE(NULLIF(pth.provider_session_id, ''), pth.provider_thread_id),
           pth.provider,
           json_extract(ps.payload_json, '$.model'),
           COALESCE(NULLIF(t.completed_at, ''), t.started_at),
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
      ON pth.provider_session_id = ps.provider_session_id
    ORDER BY COALESCE(NULLIF(t.started_at, ''), t.completed_at) ASC
    """

    private static func opaqueSessionID(agentID: String, rawSessionID: String) -> String {
        let digest = SHA256.hash(data: Data("\(agentID):\(rawSessionID)".utf8))
        let hex = digest.prefix(6).map { String(format: "%02x", $0) }.joined()
        return "t3-\(hex)"
    }
}

private struct T3DecodedTurnRow {
    let rawSessionID: String
    let agentID: String
    let turn: T3RawTurn
}

private struct T3RawTurn {
    let timestamp: Date
    let model: String
    let input: Int
    let output: Int
    let cacheRead: Int
    let cacheWrite: Int
    let reasoning: Int
}

private struct T3TurnFoldState {
    var tokensByModel: [String: Int] = [:]
    var modelsOrder: [String] = []
    var seenModels = Set<String>()
    var modelSwitches: [SessionModelSwitch] = []
    var previousCanonical: String?
    var totalInput = 0
    var totalOutput = 0
    var totalCacheRead = 0
    var totalCacheWrite = 0
    var totalReasoning = 0
    var totalCost = 0.0
    var totalSavings = 0.0
    var firstRecordedTurnIndex = 1
    var turnRecords: [SessionTurnRecord] = []

    mutating func fold(
        _ raw: T3RawTurn,
        turnIndex: Int,
        agentID: String,
        pricingResolver: LocalPricingResolver,
        maxTurnsPerSession: Int
    ) {
        let canonical = ModelName.canonical(raw.model)
        let (cost, savings) = resolveEconomics(raw, canonical: canonical, agentID: agentID, resolver: pricingResolver)
        accumulateTotals(raw, cost: cost, savings: savings)
        recordModelUsage(raw, canonical: canonical, turnIndex: turnIndex)

        guard turnIndex >= firstRecordedTurnIndex, turnRecords.count < maxTurnsPerSession else { return }
        turnRecords.append(SessionTurnRecord(
            turnIndex: turnIndex,
            timestamp: raw.timestamp,
            model: raw.model,
            canonicalModel: canonical,
            inputTokens: raw.input,
            outputTokens: raw.output,
            cacheReadTokens: raw.cacheRead,
            cacheWriteTokens: raw.cacheWrite,
            reasoningTokens: raw.reasoning,
            estimatedCostUSD: cost,
            isExplicitCost: false
        ))
    }

    private func resolveEconomics(
        _ raw: T3RawTurn,
        canonical: String,
        agentID: String,
        resolver: LocalPricingResolver
    ) -> (cost: Double, savings: Double) {
        let breakdown = GraphJSON.TokenBreakdown(
            input: raw.input,
            output: raw.output,
            cacheRead: raw.cacheRead,
            cacheWrite: raw.cacheWrite,
            reasoning: raw.reasoning
        )
        let row = GraphJSON.ClientRow(
            client: agentID,
            modelId: raw.model,
            providerId: nil,
            tokens: breakdown,
            cost: nil
        )
        let cost = resolver.resolveCostUSD(for: row, canonicalModel: canonical) ?? 0
        let savings = PromptCacheMetrics.estimateSavings(
            canonicalModel: canonical,
            tokens: breakdown,
            costUSD: cost > 0 ? cost : nil
        )?.savingsUSD ?? 0
        return (cost, savings)
    }

    private mutating func accumulateTotals(_ raw: T3RawTurn, cost: Double, savings: Double) {
        totalInput = totalInput.addingSaturating(raw.input)
        totalOutput = totalOutput.addingSaturating(raw.output)
        totalCacheRead = totalCacheRead.addingSaturating(raw.cacheRead)
        totalCacheWrite = totalCacheWrite.addingSaturating(raw.cacheWrite)
        totalReasoning = totalReasoning.addingSaturating(raw.reasoning)
        totalCost += cost
        totalSavings += savings
    }

    private mutating func recordModelUsage(_ raw: T3RawTurn, canonical: String, turnIndex: Int) {
        let turnTokens = SafeNumerics.sumSaturating(
            raw.input, raw.output, raw.cacheRead, raw.cacheWrite, raw.reasoning
        )
        tokensByModel[canonical, default: 0] = tokensByModel[canonical, default: 0].addingSaturating(turnTokens)
        if seenModels.insert(canonical).inserted {
            modelsOrder.append(canonical)
        }
        if let prev = previousCanonical, prev != canonical {
            modelSwitches.append(SessionModelSwitch(
                turnIndex: turnIndex,
                timestamp: raw.timestamp,
                fromModel: prev,
                toModel: canonical
            ))
        }
        previousCanonical = canonical
    }
}

private struct T3SessionAccumulator {
    let opaqueID: String
    let agentID: String
    var rawTurns: [T3RawTurn] = []

    mutating func append(_ turn: T3RawTurn) {
        rawTurns.append(turn)
    }

    func finalize(
        dates: ReaderDateParsers,
        pricingResolver: LocalPricingResolver,
        maxTurnsPerSession: Int
    ) -> IndexedSession? {
        guard !rawTurns.isEmpty else { return nil }
        let sortedTurns = rawTurns.sorted { $0.timestamp < $1.timestamp }
        guard let first = sortedTurns.first, let last = sortedTurns.last else { return nil }

        let boundedLimit = max(1, maxTurnsPerSession)
        var state = T3TurnFoldState()
        state.firstRecordedTurnIndex = max(1, sortedTurns.count - boundedLimit + 1)
        state.turnRecords.reserveCapacity(min(sortedTurns.count, boundedLimit))
        for (index, raw) in sortedTurns.enumerated() {
            state.fold(
                raw,
                turnIndex: index + 1,
                agentID: agentID,
                pricingResolver: pricingResolver,
                maxTurnsPerSession: boundedLimit
            )
        }

        let primaryModel = state.tokensByModel.max(by: { $0.value < $1.value })?.key
            ?? state.modelsOrder.first
            ?? "unknown"

        return IndexedSession(
            id: opaqueID,
            agentID: agentID,
            dayKey: dates.dayKey(for: first.timestamp),
            startedAt: first.timestamp,
            endedAt: last.timestamp,
            primaryModel: primaryModel,
            modelsUsed: state.modelsOrder,
            modelSwitches: state.modelSwitches,
            inputTokens: state.totalInput,
            outputTokens: state.totalOutput,
            cacheReadTokens: state.totalCacheRead,
            cacheWriteTokens: state.totalCacheWrite,
            reasoningTokens: state.totalReasoning,
            estimatedCostUSD: state.totalCost,
            estimatedCacheSavingsUSD: state.totalSavings,
            turnCount: sortedTurns.count,
            turns: state.turnRecords
        )
    }
}
