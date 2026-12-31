import Foundation

/// Zero-PII folded state for a session's finalized turns.
struct T3SessionFoldSnapshot: Codable, Equatable {
    var opaqueID: String
    var agentID: String
    var startedAt: Date
    var endedAt: Date
    var tokensByModel: [String: Int]
    var modelsOrder: [String]
    var modelSwitches: [SessionModelSwitch]
    var previousCanonical: String?
    var inputTokens: Int
    var outputTokens: Int
    var cacheReadTokens: Int
    var cacheWriteTokens: Int
    var reasoningTokens: Int
    var estimatedCostUSD: Double
    var estimatedCacheSavingsUSD: Double
    var turnCount: Int
    var turns: [SessionTurnRecord]

    static func build(
        opaqueID: String,
        agentID: String,
        sortedTurns: [T3SessionRawTurn],
        pricingResolver: LocalPricingResolver,
        maxTurnsPerSession: Int
    ) -> T3SessionFoldSnapshot? {
        guard let first = sortedTurns.first, let last = sortedTurns.last else { return nil }
        let boundedLimit = max(1, maxTurnsPerSession)
        var snapshot = T3SessionFoldSnapshot(
            opaqueID: opaqueID,
            agentID: agentID,
            startedAt: first.timestamp,
            endedAt: last.timestamp,
            tokensByModel: [:],
            modelsOrder: [],
            modelSwitches: [],
            previousCanonical: nil,
            inputTokens: 0,
            outputTokens: 0,
            cacheReadTokens: 0,
            cacheWriteTokens: 0,
            reasoningTokens: 0,
            estimatedCostUSD: 0,
            estimatedCacheSavingsUSD: 0,
            turnCount: 0,
            turns: []
        )
        let firstRecordedIndex = max(1, sortedTurns.count - boundedLimit + 1)
        snapshot.turns.reserveCapacity(min(sortedTurns.count, boundedLimit))
        var seenModels = Set<String>()
        for (index, raw) in sortedTurns.enumerated() {
            let turnIndex = index + 1
            snapshot.foldSingleTurn(
                raw,
                turnIndex: turnIndex,
                recordTurn: turnIndex >= firstRecordedIndex && snapshot.turns.count < boundedLimit,
                pricingResolver: pricingResolver,
                seenModels: &seenModels
            )
        }
        return snapshot
    }

    mutating func appendInOrder(
        _ sortedTurns: [T3SessionRawTurn],
        pricingResolver: LocalPricingResolver,
        maxTurnsPerSession: Int
    ) {
        let boundedLimit = max(1, maxTurnsPerSession)
        var seenModels = Set(modelsOrder)
        for raw in sortedTurns {
            let nextIndex = turnCount + 1
            foldSingleTurn(
                raw,
                turnIndex: nextIndex,
                recordTurn: true,
                pricingResolver: pricingResolver,
                seenModels: &seenModels
            )
        }
        if turns.count > boundedLimit {
            turns.removeFirst(turns.count - boundedLimit)
        }
    }

    func toIndexedSession(dates: ReaderDateParsers) -> IndexedSession {
        let primaryModel = tokensByModel.max(by: { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return lhs.key > rhs.key
        })?.key ?? modelsOrder.first ?? "unknown"

        return IndexedSession(
            id: opaqueID,
            agentID: agentID,
            dayKey: dates.dayKey(for: startedAt),
            startedAt: startedAt,
            endedAt: endedAt,
            primaryModel: primaryModel,
            modelsUsed: modelsOrder,
            modelSwitches: modelSwitches,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            cacheReadTokens: cacheReadTokens,
            cacheWriteTokens: cacheWriteTokens,
            reasoningTokens: reasoningTokens,
            estimatedCostUSD: estimatedCostUSD,
            estimatedCacheSavingsUSD: estimatedCacheSavingsUSD,
            turnCount: turnCount,
            turns: turns
        )
    }

    var rawTurnsForRefold: [T3SessionRawTurn] {
        turns.map { record in
            T3SessionRawTurn(
                rowID: Int64(record.turnIndex),
                timestamp: record.timestamp,
                model: record.model,
                input: record.inputTokens,
                output: record.outputTokens,
                cacheRead: record.cacheReadTokens,
                cacheWrite: record.cacheWriteTokens,
                reasoning: record.reasoningTokens,
                isCompleted: true
            )
        }
    }

    private mutating func foldSingleTurn(
        _ raw: T3SessionRawTurn,
        turnIndex: Int,
        recordTurn: Bool,
        pricingResolver: LocalPricingResolver,
        seenModels: inout Set<String>
    ) {
        let canonical = ModelName.canonical(raw.model)
        let economics = Self.resolveEconomics(raw, canonical: canonical, agentID: agentID, resolver: pricingResolver)
        turnCount = turnIndex
        if raw.timestamp < startedAt { startedAt = raw.timestamp }
        if raw.timestamp > endedAt { endedAt = raw.timestamp }

        inputTokens = inputTokens.addingSaturating(raw.input)
        outputTokens = outputTokens.addingSaturating(raw.output)
        cacheReadTokens = cacheReadTokens.addingSaturating(raw.cacheRead)
        cacheWriteTokens = cacheWriteTokens.addingSaturating(raw.cacheWrite)
        reasoningTokens = reasoningTokens.addingSaturating(raw.reasoning)
        estimatedCostUSD += economics.cost
        estimatedCacheSavingsUSD += economics.savings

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

        guard recordTurn else { return }
        turns.append(SessionTurnRecord(
            turnIndex: turnIndex,
            timestamp: raw.timestamp,
            model: raw.model,
            canonicalModel: canonical,
            inputTokens: raw.input,
            outputTokens: raw.output,
            cacheReadTokens: raw.cacheRead,
            cacheWriteTokens: raw.cacheWrite,
            reasoningTokens: raw.reasoning,
            estimatedCostUSD: economics.cost,
            isExplicitCost: false
        ))
    }

    private static func resolveEconomics(
        _ raw: T3SessionRawTurn,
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
}
