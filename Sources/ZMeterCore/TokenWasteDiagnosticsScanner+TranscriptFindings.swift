import Foundation

struct TranscriptWasteScanSummary {
    let findings: [TokenWasteFinding]
    let scannedSessionCount: Int
    let totalTurnCount: Int
    let totalSpendUSD: Double
    let averageCostPerTokenUSD: Double
    let observedAgents: Set<JSONLSessionSourceKind>
    let observedMCPServers: Set<String>
    let observedExtensions: Set<String>
}

struct SessionWasteSignals {
    let sessionID: String
    let agentKind: JSONLSessionSourceKind
    var lastTimestamp: Date?
    var activeModel: String?
    var turnCount = 0
    var totalTokens = 0
    var totalSpendUSD = 0.0
    var totalContextTokens = 0
    var peakTurnContextTokens = 0
    var readToolCount = 0
    var editToolCount = 0
    var fileReadCounts: [String: Int] = [:]
    var junkDirectoryHits = 0
    var junkDirectoryLabels = Set<String>()
    var consecutiveDuplicateCalls = 0
    var lastToolSignature: String?
    var retryLoopTurns = 0
    var consecutiveToolErrors = 0
    var errorLoopTurns = 0
    var observedMCPServers = Set<String>()
    var observedExtensions = Set<String>()

    var redundantReadCount: Int {
        fileReadCounts.values.reduce(0) { partial, count in
            count >= 4 ? partial + (count - 1) : partial
        }
    }

    var totalRetryTurns: Int {
        retryLoopTurns + errorLoopTurns
    }

    var averageTurnContextTokens: Int {
        guard turnCount > 0 else { return 0 }
        return totalContextTokens / turnCount
    }

    var averageTokensPerTurn: Int {
        guard turnCount > 0 else { return 1800 }
        return max(1200, totalTokens / turnCount)
    }

    var averageCostPerTokenUSD: Double {
        guard totalTokens > 0, totalSpendUSD > 0 else { return 0.000_003 }
        return totalSpendUSD / Double(totalTokens)
    }
}

extension TokenWasteDiagnosticsScanner {
    func buildTranscriptFindings(
        from sessions: [SessionWasteSignals],
        avgCostPerToken: Double
    ) -> [TokenWasteFinding] {
        var findings: [TokenWasteFinding] = []
        if let finding = repeatedRereadsFinding(sessions: sessions) {
            findings.append(finding)
        }
        if let finding = junkDirectoryFinding(sessions: sessions) {
            findings.append(finding)
        }
        if let finding = retryLoopsFinding(sessions: sessions) {
            findings.append(finding)
        }
        if let finding = lowReadToEditFinding(sessions: sessions) {
            findings.append(finding)
        }
        if let finding = contextHeavyFinding(sessions: sessions) {
            findings.append(finding)
        }
        if let finding = costOutliersFinding(sessions: sessions, avgCostPerToken: avgCostPerToken) {
            findings.append(finding)
        }
        return findings
    }

    private func repeatedRereadsFinding(sessions: [SessionWasteSignals]) -> TokenWasteFinding? {
        let affected = sessions.filter { $0.redundantReadCount > 0 }
        guard !affected.isEmpty else { return nil }
        let totalRedundant = affected.reduce(0) { $0 + $1.redundantReadCount }
        let wastedTokens = affected.reduce(0) { partial, session in
            let perRead = min(6000, max(1500, session.averageTokensPerTurn / 4))
            return partial.addingSaturating(session.redundantReadCount * perRead)
        }
        let savingsUSD = affected.reduce(0.0) { partial, session in
            let perRead = min(6000, max(1500, session.averageTokensPerTurn / 4))
            return partial + Double(session.redundantReadCount * perRead) * session.averageCostPerTokenUSD
        }
        let count = affected.count
        let severity: TokenWasteSeverity = (count >= 3 || totalRedundant >= 12) ? .high : .medium
        let sessionLabel = count == 1 ? L("1 session") : String(format: L("%d sessions"), count)
        let summaryFormat = L(
            "Same files read 4+ times across %d runs (%d redundant reads), inflating context."
        )
        return TokenWasteFinding(
            id: TokenWasteFindingKind.repeatedFileRereads.rawValue,
            kind: .repeatedFileRereads,
            category: .transcriptWaste,
            severity: severity,
            title: L("Repeated File Re-reads"),
            summary: String(format: summaryFormat, count, totalRedundant),
            impactSubtitle: sessionLabel,
            remediationSteps: [
                L("Pin key files or summarize interfaces in CLAUDE.md instead of re-reading each turn."),
                L("Use targeted line-range reads (offset + limit) instead of repeated full-file reads.")
            ],
            affectedSessionIDs: affected.map(\.sessionID).sorted(),
            estimatedWastedTokens: wastedTokens,
            estimatedSavingsUSD: savingsUSD
        )
    }

    private func junkDirectoryFinding(sessions: [SessionWasteSignals]) -> TokenWasteFinding? {
        let affected = sessions.filter { $0.junkDirectoryHits > 0 }
        guard !affected.isEmpty else { return nil }
        let totalHits = affected.reduce(0) { $0 + $1.junkDirectoryHits }
        let labels = Array(affected.reduce(into: Set<String>()) { $0.formUnion($1.junkDirectoryLabels) }).sorted()
        let wastedTokens = affected.reduce(0) { $0.addingSaturating($1.junkDirectoryHits * 3500) }
        let savingsUSD = affected.reduce(0.0) {
            $0 + Double($1.junkDirectoryHits * 3500) * $1.averageCostPerTokenUSD
        }
        let count = affected.count
        let severity: TokenWasteSeverity = totalHits >= 5 ? .high : .medium
        let dirsText = labels.prefix(3).joined(separator: ", ")
        let sessionLabel = count == 1 ? L("1 session") : String(format: L("%d sessions"), count)
        let summaryFormat = L("Detected %d reads inside generated directories (%@) across %d sessions.")
        return TokenWasteFinding(
            id: TokenWasteFindingKind.junkDirectoryReads.rawValue,
            kind: .junkDirectoryReads,
            category: .transcriptWaste,
            severity: severity,
            title: L("Junk Directory Reads"),
            summary: String(format: summaryFormat, totalHits, dirsText, count),
            impactSubtitle: sessionLabel,
            remediationSteps: [
                L("Add generated folders (node_modules, .git, dist, build, .build) to .claudeignore."),
                L("Instruct agents in CLAUDE.md to skip dependency and build output directories.")
            ],
            affectedSessionIDs: affected.map(\.sessionID).sorted(),
            estimatedWastedTokens: wastedTokens,
            estimatedSavingsUSD: savingsUSD
        )
    }

    private func retryLoopsFinding(sessions: [SessionWasteSignals]) -> TokenWasteFinding? {
        let affected = sessions.filter { $0.totalRetryTurns > 0 }
        guard !affected.isEmpty else { return nil }
        let totalRetries = affected.reduce(0) { $0 + $1.totalRetryTurns }
        let wastedTokens = affected.reduce(0) { partial, session in
            partial.addingSaturating(session.totalRetryTurns * session.averageTokensPerTurn)
        }
        let savingsUSD = affected.reduce(0.0) { partial, session in
            partial + Double(session.totalRetryTurns * session.averageTokensPerTurn) * session.averageCostPerTokenUSD
        }
        let count = affected.count
        let severity: TokenWasteSeverity = (count >= 2 || totalRetries >= 4) ? .high : .medium
        let sessionLabel = count == 1 ? L("1 session") : String(format: L("%d sessions"), count)
        let summaryFormat = L("Detected %d repeated tool retries or error turns across %d sessions.")
        return TokenWasteFinding(
            id: TokenWasteFindingKind.turnRetryLoops.rawValue,
            kind: .turnRetryLoops,
            category: .transcriptWaste,
            severity: severity,
            title: L("Turn Retry Loops"),
            summary: String(format: summaryFormat, totalRetries, count),
            impactSubtitle: sessionLabel,
            remediationSteps: [
                L("Interrupt and redirect sessions when the same failing tool call repeats 3+ times."),
                L("Provide failing test output or exact reproduction commands up front.")
            ],
            affectedSessionIDs: affected.map(\.sessionID).sorted(),
            estimatedWastedTokens: wastedTokens,
            estimatedSavingsUSD: savingsUSD
        )
    }

    private func lowReadToEditFinding(sessions: [SessionWasteSignals]) -> TokenWasteFinding? {
        let affected = sessions.filter { session in
            session.readToolCount >= 12
                && (session.editToolCount == 0 || session.readToolCount >= session.editToolCount * 10)
        }
        guard !affected.isEmpty else { return nil }
        let wastedTokens = affected.reduce(0) { partial, session in
            partial.addingSaturating(max(0, session.readToolCount - 8) * 1500)
        }
        let savingsUSD = affected.reduce(0.0) { partial, session in
            partial + Double(max(0, session.readToolCount - 8) * 1500) * session.averageCostPerTokenUSD
        }
        let count = affected.count
        let sessionLabel = count == 1 ? L("1 session") : String(format: L("%d sessions"), count)
        let summaryFormat = L("%d sessions ran 12+ reads or searches with minimal edits (10:1+ ratio).")
        return TokenWasteFinding(
            id: TokenWasteFindingKind.lowReadToEditRatio.rawValue,
            kind: .lowReadToEditRatio,
            category: .transcriptWaste,
            severity: .medium,
            title: L("Low Read-to-Edit Ratio"),
            summary: String(format: summaryFormat, count),
            impactSubtitle: sessionLabel,
            remediationSteps: [
                L("Name target files or symbols in your initial prompt to reduce exploratory reads."),
                L("Use a lighter model or /compact between codebase exploration and implementation.")
            ],
            affectedSessionIDs: affected.map(\.sessionID).sorted(),
            estimatedWastedTokens: wastedTokens,
            estimatedSavingsUSD: savingsUSD
        )
    }

    private func contextHeavyFinding(sessions: [SessionWasteSignals]) -> TokenWasteFinding? {
        let affected = sessions.filter { session in
            session.turnCount >= 5
                && (session.averageTurnContextTokens >= 120_000 || session.peakTurnContextTokens >= 160_000)
        }
        guard !affected.isEmpty else { return nil }
        let wastedTokens = affected.reduce(0) { partial, session in
            let excessPerTurn = max(0, session.averageTurnContextTokens - 80000)
            return partial.addingSaturating((excessPerTurn / 2) * session.turnCount)
        }
        let savingsUSD = affected.reduce(0.0) { partial, session in
            let excessPerTurn = max(0, session.averageTurnContextTokens - 80000)
            return partial + Double((excessPerTurn / 2) * session.turnCount) * session.averageCostPerTokenUSD
        }
        let count = affected.count
        let sessionLabel = count == 1 ? L("1 session") : String(format: L("%d sessions"), count)
        let summaryFormat = L("%d long sessions exceeded 120K average context tokens per turn.")
        return TokenWasteFinding(
            id: TokenWasteFindingKind.contextHeavySessions.rawValue,
            kind: .contextHeavySessions,
            category: .transcriptWaste,
            severity: count >= 3 ? .high : .medium,
            title: L("Context-Heavy Sessions"),
            summary: String(format: summaryFormat, count),
            impactSubtitle: sessionLabel,
            remediationSteps: [
                L("Start a fresh session or run /compact after each subtask to trim stale history."),
                L("Keep terminal outputs and log dumps concise so large results do not linger.")
            ],
            affectedSessionIDs: affected.map(\.sessionID).sorted(),
            estimatedWastedTokens: wastedTokens,
            estimatedSavingsUSD: savingsUSD
        )
    }

    private func costOutliersFinding(
        sessions: [SessionWasteSignals],
        avgCostPerToken: Double
    ) -> TokenWasteFinding? {
        let priced = sessions.filter { $0.totalSpendUSD > 0 }
        guard priced.count >= 4 else { return nil }
        let sortedCosts = priced.map(\.totalSpendUSD).sorted()
        let median = sortedCosts[sortedCosts.count / 2]
        let threshold = max(1.0, median * 3.0)
        let affected = priced.filter { $0.totalSpendUSD >= threshold }
        guard !affected.isEmpty else { return nil }
        let excessUSD = affected.reduce(0.0) { $0 + max(0, ($1.totalSpendUSD - median) * 0.35) }
        let wastedTokens = avgCostPerToken > 0 ? Int(excessUSD / avgCostPerToken) : 0
        let count = affected.count
        let sessionLabel = count == 1 ? L("1 session") : String(format: L("%d sessions"), count)
        return TokenWasteFinding(
            id: TokenWasteFindingKind.costOutliers.rawValue,
            kind: .costOutliers,
            category: .transcriptWaste,
            severity: .medium,
            title: L("Cost Outliers"),
            summary: String(format: L("%d sessions cost at least 3x your median session spend."), count),
            impactSubtitle: sessionLabel,
            remediationSteps: [
                L("Inspect top outlier sessions in Sessions mode for runaway loops or huge context."),
                L("Switch routine refactoring or exploration steps to a lower-cost model tier.")
            ],
            affectedSessionIDs: affected.map(\.sessionID).sorted(),
            estimatedWastedTokens: wastedTokens,
            estimatedSavingsUSD: excessUSD
        )
    }
}
