import Foundation

extension SessionIndexScanner {
    func parseSessionFile(
        _ file: DiscoveredFile,
        existing: CachedSessionFile?,
        pricingResolver: LocalPricingResolver,
        maxTurns: Int
    ) -> CachedSessionFile? {
        var accumulator = SessionFileAccumulator(
            existing: existing?.session,
            fallbackID: "\(file.kind.identifier)-\(String(file.cacheKey.prefix(12)))",
            agentID: file.kind.identifier,
            activeModel: existing?.activeModel,
            activeProject: existing?.activeProject,
            activeBranch: existing?.activeBranch,
            maxTurns: maxTurns
        )
        let newOffset: UInt64
        do {
            newOffset = try JSONLStream.forEachLine(
                in: file.url,
                fromOffset: existing?.offset ?? 0,
                followSymlinks: false
            ) { lineData in
                consumeSessionLine(
                    lineData,
                    kind: file.kind,
                    pricingResolver: pricingResolver,
                    accumulator: &accumulator
                )
            }
        } catch {
            return nil
        }

        let session = accumulator.buildSession(dates: dates)
        return CachedSessionFile(
            mtime: file.mtime.timeIntervalSince1970,
            size: file.size,
            offset: newOffset,
            lastActivitySec: session?.endedAt.timeIntervalSince1970,
            activeModel: accumulator.activeModel,
            activeProject: accumulator.activeProject,
            activeBranch: accumulator.activeBranch,
            pricingFingerprint: pricingResolver.pricingFingerprint,
            session: session
        )
    }

    private func consumeSessionLine(
        _ lineData: Data,
        kind: JSONLSessionSourceKind,
        pricingResolver: LocalPricingResolver,
        accumulator: inout SessionFileAccumulator
    ) -> Bool {
        guard JSONLUsageParsing.mightContainProjectOrUsage(lineData) else { return true }
        guard let json = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any] else { return false }
        if let project = JSONLUsageParsing.extractProjectIdentity(from: json) {
            accumulator.activeProject = project
        }
        if let branch = JSONLUsageParsing.extractGitBranch(from: json) {
            accumulator.activeBranch = branch
        }
        if let model = JSONLUsageParsing.extractContextModel(from: json, kind: kind) {
            accumulator.activeModel = model
        }
        if let turn = extractTurn(from: json, kind: kind, fallbackModel: accumulator.activeModel) {
            accumulator.append(turn: turn, pricingResolver: pricingResolver)
        }
        return true
    }

    private func extractTurn(
        from json: [String: Any],
        kind: JSONLSessionSourceKind,
        fallbackModel: String?
    ) -> ParsedJSONLUsage? {
        switch kind {
        case .omp:
            guard let ompTurn = OmpReader.parseSessionTurn(from: json, dates: dates) else { return nil }
            return ParsedJSONLUsage(
                timestamp: ompTurn.timestamp,
                model: ompTurn.model,
                inputTokens: ompTurn.inputTokens,
                outputTokens: ompTurn.outputTokens,
                cacheReadTokens: ompTurn.cacheReadTokens,
                cacheWriteTokens: ompTurn.cacheWriteTokens,
                reasoningTokens: ompTurn.reasoningTokens,
                explicitCostUSD: ompTurn.explicitCostUSD
            )
        case .claude:
            return JSONLUsageParsing.parseClaudeUsage(from: json, dates: dates)
        case .codex:
            return JSONLUsageParsing.parseCodexUsage(from: json, dates: dates, fallbackModel: fallbackModel)
        }
    }
}

private struct SessionFileAccumulator {
    let sessionID: String
    let agentID: String
    let maxTurns: Int
    var activeModel: String?
    var activeProject: ProjectIdentity?
    var activeBranch: String?
    var startedAt: Date?
    var endedAt: Date?
    var inputTokens = 0
    var outputTokens = 0
    var cacheReadTokens = 0
    var cacheWriteTokens = 0
    var reasoningTokens = 0
    var estimatedCostUSD = 0.0
    var estimatedCacheSavingsUSD = 0.0
    var turnCount = 0
    var turns: [SessionTurnRecord] = []
    var modelsOrder: [String] = []
    var seenModels = Set<String>()
    var tokensByModel: [String: Int] = [:]
    var modelSwitches: [SessionModelSwitch] = []
    var lastCanonicalModel: String?

    init(
        existing: IndexedSession?,
        fallbackID: String,
        agentID: String,
        activeModel: String?,
        activeProject: ProjectIdentity?,
        activeBranch: String?,
        maxTurns: Int
    ) {
        sessionID = existing?.id ?? fallbackID
        self.agentID = agentID
        self.maxTurns = maxTurns
        self.activeModel = activeModel
        if let activeProject {
            self.activeProject = activeProject
        } else if let key = existing?.projectKey, let name = existing?.projectName {
            let shortHash = key.split(separator: "#", maxSplits: 1).dropFirst().first.map { String($0.prefix(4)) }
                ?? ""
            self.activeProject = ProjectIdentity(projectKey: key, leafName: name, shortHash: shortHash)
        }
        self.activeBranch = activeBranch ?? existing?.gitBranch
        guard let existing else { return }
        startedAt = existing.startedAt
        endedAt = existing.endedAt
        inputTokens = existing.inputTokens
        outputTokens = existing.outputTokens
        cacheReadTokens = existing.cacheReadTokens
        cacheWriteTokens = existing.cacheWriteTokens
        reasoningTokens = existing.reasoningTokens
        estimatedCostUSD = existing.estimatedCostUSD
        estimatedCacheSavingsUSD = existing.estimatedCacheSavingsUSD
        turnCount = existing.turnCount
        turns = existing.turns
        modelsOrder = existing.modelsUsed
        seenModels = Set(existing.modelsUsed)
        modelSwitches = existing.modelSwitches
        lastCanonicalModel = existing.turns.last?.canonicalModel ?? existing.primaryModel
        tokensByModel[existing.primaryModel] = existing.totalTokens
    }

    mutating func append(
        turn: ParsedJSONLUsage,
        pricingResolver: LocalPricingResolver
    ) {
        turnCount += 1
        let canonical = ModelName.canonical(turn.model)
        let breakdown = GraphJSON.TokenBreakdown(
            input: turn.inputTokens,
            output: turn.outputTokens,
            cacheRead: turn.cacheReadTokens,
            cacheWrite: turn.cacheWriteTokens,
            reasoning: turn.reasoningTokens
        )
        let clientRow = GraphJSON.ClientRow(
            client: agentID,
            modelId: turn.model,
            providerId: nil,
            tokens: breakdown,
            cost: turn.explicitCostUSD > 0 ? turn.explicitCostUSD : nil
        )
        let resolvedCost = pricingResolver.resolveCostUSD(for: clientRow, canonicalModel: canonical) ?? 0
        let savings = PromptCacheMetrics.estimateSavings(
            canonicalModel: canonical,
            tokens: breakdown,
            costUSD: resolvedCost > 0 ? resolvedCost : nil
        )?.savingsUSD ?? 0

        updateTimestamps(turn.timestamp)
        accumulateTokens(turn, cost: resolvedCost, savings: savings, canonical: canonical)
        recordModelTransition(canonical: canonical, timestamp: turn.timestamp)

        turns.append(SessionTurnRecord(
            turnIndex: turnCount,
            timestamp: turn.timestamp,
            model: turn.model,
            canonicalModel: canonical,
            inputTokens: turn.inputTokens,
            outputTokens: turn.outputTokens,
            cacheReadTokens: turn.cacheReadTokens,
            cacheWriteTokens: turn.cacheWriteTokens,
            reasoningTokens: turn.reasoningTokens,
            estimatedCostUSD: resolvedCost,
            isExplicitCost: turn.explicitCostUSD > 0
        ))
        if turns.count >= maxTurns * 2 {
            turns.removeFirst(turns.count - maxTurns)
        }
    }

    private mutating func updateTimestamps(_ timestamp: Date) {
        if let currentStart = startedAt {
            if timestamp < currentStart { startedAt = timestamp }
        } else {
            startedAt = timestamp
        }
        if let currentEnd = endedAt {
            if timestamp > currentEnd { endedAt = timestamp }
        } else {
            endedAt = timestamp
        }
    }

    private mutating func accumulateTokens(
        _ turn: ParsedJSONLUsage,
        cost: Double,
        savings: Double,
        canonical: String
    ) {
        inputTokens = inputTokens.addingSaturating(turn.inputTokens)
        outputTokens = outputTokens.addingSaturating(turn.outputTokens)
        cacheReadTokens = cacheReadTokens.addingSaturating(turn.cacheReadTokens)
        cacheWriteTokens = cacheWriteTokens.addingSaturating(turn.cacheWriteTokens)
        reasoningTokens = reasoningTokens.addingSaturating(turn.reasoningTokens)
        estimatedCostUSD += cost
        estimatedCacheSavingsUSD += savings

        tokensByModel[canonical, default: 0] = tokensByModel[canonical, default: 0].addingSaturating(turn.totalTokens)
    }

    private mutating func recordModelTransition(canonical: String, timestamp: Date) {
        if seenModels.insert(canonical).inserted {
            modelsOrder.append(canonical)
        }
        if let previous = lastCanonicalModel, previous != canonical {
            modelSwitches.append(SessionModelSwitch(
                turnIndex: turnCount,
                timestamp: timestamp,
                fromModel: previous,
                toModel: canonical
            ))
        }
        lastCanonicalModel = canonical
    }

    func buildSession(dates: ReaderDateParsers) -> IndexedSession? {
        guard turnCount > 0, let startedAt, let endedAt else { return nil }
        let primaryModel = tokensByModel.max(by: { $0.value < $1.value })?.key ?? modelsOrder.first ?? "unknown"
        let boundedTurns = turns.count > maxTurns ? Array(turns.suffix(maxTurns)) : turns
        return IndexedSession(
            id: sessionID,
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
            turns: boundedTurns,
            projectKey: activeProject?.projectKey,
            projectName: activeProject?.leafName,
            gitBranch: activeBranch
        )
    }
}
