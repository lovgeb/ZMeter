import Foundation

/// Diagnostics emitted for each T3 session index synchronization pass.
struct T3SessionScanMetrics: Equatable, Sendable {
    var cacheHitWithoutSQLite = false
    var watermarkChecked = false
    var turnRowsScanned = 0
    var didFullRebuild = false
    var coldWritten = false
    var hotWritten = false
}

/// Watermark snapshot of `orchestration_v2_projection_provider_turns`.
struct T3SessionWatermark: Equatable {
    var totalTurnCount = 0
    var maxRowID: Int64 = 0
    var supportsRowID = true
}

/// Raw turn decoded from SQLite for T3 session indexing.
struct T3SessionRawTurn: Equatable {
    let rowID: Int64
    let timestamp: Date
    let model: String
    let input: Int
    let output: Int
    let cacheRead: Int
    let cacheWrite: Int
    let reasoning: Int
    let isCompleted: Bool
}

/// Zero-PII persisted representation of an incomplete (in-progress) T3 turn.
struct T3CachedPendingTurn: Codable, Equatable {
    let rowID: Int64
    let timestamp: Date
    let model: String
    let input: Int
    let output: Int
    let cacheRead: Int
    let cacheWrite: Int
    let reasoning: Int

    init(from raw: T3SessionRawTurn) {
        rowID = raw.rowID
        timestamp = raw.timestamp
        model = raw.model
        input = raw.input
        output = raw.output
        cacheRead = raw.cacheRead
        cacheWrite = raw.cacheWrite
        reasoning = raw.reasoning
    }

    var rawTurn: T3SessionRawTurn {
        T3SessionRawTurn(
            rowID: rowID,
            timestamp: timestamp,
            model: model,
            input: input,
            output: output,
            cacheRead: cacheRead,
            cacheWrite: cacheWrite,
            reasoning: reasoning,
            isCompleted: false
        )
    }
}

/// Cached per-session entry separating finalized folded state from pending turns.
struct T3CachedSessionEntry: Codable, Equatable {
    var opaqueID: String
    var agentID: String
    var finalized: T3SessionFoldSnapshot?
    var pendingTurns: [T3CachedPendingTurn]

    var isEmpty: Bool {
        finalized == nil && pendingTurns.isEmpty
    }

    var latestActivity: Date {
        let pendingMax = pendingTurns.map(\.timestamp).max()
        switch (finalized?.endedAt, pendingMax) {
        case let (fin?, pend?):
            return max(fin, pend)
        case let (fin?, nil):
            return fin
        case let (nil, pend?):
            return pend
        case (nil, nil):
            return .distantPast
        }
    }

    func materialize(
        dates: ReaderDateParsers,
        pricingResolver: LocalPricingResolver,
        maxTurnsPerSession: Int
    ) -> IndexedSession? {
        if pendingTurns.isEmpty {
            return finalized?.toIndexedSession(dates: dates)
        }
        let sortedPending = Self.sortTurns(pendingTurns.map(\.rawTurn))
        guard var base = finalized else {
            return T3SessionFoldSnapshot.build(
                opaqueID: opaqueID,
                agentID: agentID,
                sortedTurns: sortedPending,
                pricingResolver: pricingResolver,
                maxTurnsPerSession: maxTurnsPerSession
            )?.toIndexedSession(dates: dates)
        }
        if let firstPending = sortedPending.first, firstPending.timestamp >= base.endedAt {
            base.appendInOrder(
                sortedPending,
                pricingResolver: pricingResolver,
                maxTurnsPerSession: maxTurnsPerSession
            )
            return base.toIndexedSession(dates: dates)
        }
        let combined = Self.sortCombined(existing: base.rawTurnsForRefold, incoming: sortedPending)
        return T3SessionFoldSnapshot.build(
            opaqueID: opaqueID,
            agentID: agentID,
            sortedTurns: combined,
            pricingResolver: pricingResolver,
            maxTurnsPerSession: maxTurnsPerSession
        )?.toIndexedSession(dates: dates)
    }

    mutating func foldFinalizedDelta(
        _ incoming: [T3SessionRawTurn],
        pricingResolver: LocalPricingResolver,
        maxTurnsPerSession: Int
    ) -> Bool {
        guard !incoming.isEmpty else { return true }
        let sortedIncoming = Self.sortTurns(incoming)
        guard var existing = finalized else {
            finalized = T3SessionFoldSnapshot.build(
                opaqueID: opaqueID,
                agentID: agentID,
                sortedTurns: sortedIncoming,
                pricingResolver: pricingResolver,
                maxTurnsPerSession: maxTurnsPerSession
            )
            return true
        }
        if let earliest = sortedIncoming.first, earliest.timestamp >= existing.endedAt {
            existing.appendInOrder(
                sortedIncoming,
                pricingResolver: pricingResolver,
                maxTurnsPerSession: maxTurnsPerSession
            )
            finalized = existing
            return true
        }
        if existing.turnCount >= maxTurnsPerSession || existing.turns.count < existing.turnCount {
            return false
        }
        let combined = Self.sortCombined(existing: existing.rawTurnsForRefold, incoming: sortedIncoming)
        finalized = T3SessionFoldSnapshot.build(
            opaqueID: opaqueID,
            agentID: agentID,
            sortedTurns: combined,
            pricingResolver: pricingResolver,
            maxTurnsPerSession: maxTurnsPerSession
        )
        return true
    }

    func hasOutOfOrderPendingOnCappedSession(maxTurnsPerSession: Int) -> Bool {
        guard let finalized, !pendingTurns.isEmpty else { return false }
        let isCapped = finalized.turnCount >= maxTurnsPerSession || finalized.turns.count < finalized.turnCount
        if !isCapped { return false }
        return pendingTurns.contains { $0.timestamp < finalized.endedAt }
    }

    static func sortTurns(_ turns: [T3SessionRawTurn]) -> [T3SessionRawTurn] {
        turns.sorted { lhs, rhs in
            if lhs.timestamp != rhs.timestamp { return lhs.timestamp < rhs.timestamp }
            return lhs.rowID < rhs.rowID
        }
    }

    static func sortCombined(
        existing: [T3SessionRawTurn],
        incoming: [T3SessionRawTurn]
    ) -> [T3SessionRawTurn] {
        let taggedExisting = existing.map { (turn: $0, group: 0) }
        let taggedIncoming = incoming.map { (turn: $0, group: 1) }
        return (taggedExisting + taggedIncoming)
            .sorted { lhs, rhs in
                if lhs.turn.timestamp != rhs.turn.timestamp { return lhs.turn.timestamp < rhs.turn.timestamp }
                if lhs.group != rhs.group { return lhs.group < rhs.group }
                return lhs.turn.rowID < rhs.turn.rowID
            }
            .map(\.turn)
    }
}

struct T3SessionColdCache: Codable, Equatable {
    var sessions: [String: T3CachedSessionEntry]
}

struct T3SessionHotCache: Codable, Equatable {
    var totalTurnCount: Int
    var finalizedUpToRowID: Int64
    var pendingRowIDs: [Int64]
    var supportsRowID: Bool
    var fileSignature: SQLiteFileSignature?
    var timeZoneID: String
    var maxTurnsPerSession: Int
    var pricingFingerprint: String
    var sessions: [String: T3CachedSessionEntry]
}
