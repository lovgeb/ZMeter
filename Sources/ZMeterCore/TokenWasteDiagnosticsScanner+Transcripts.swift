import Foundation

private struct ToolUseExtraction {
    let name: String
    let targetPath: String?
    let signature: String
}

extension TokenWasteDiagnosticsScanner {
    private static let readToolNames: Set<String> = [
        "read", "read_file", "view_file", "file_read", "cat", "head", "tail"
    ]
    private static let searchToolNames: Set<String> = [
        "glob", "grep", "ls", "list_dir", "find_by_name", "grep_search", "search_files"
    ]
    private static let editToolNames: Set<String> = [
        "edit", "write", "multiedit", "notebookedit", "edit_file", "multi_edit_file",
        "write_file", "create_file", "apply_patch", "replace_file_content"
    ]
    private static let junkDirectoryMarkers: [(segment: String, label: String)] = [
        ("/node_modules/", "node_modules"),
        ("/.git/", ".git"),
        ("/dist/", "dist"),
        ("/build/", "build"),
        ("/.build/", ".build"),
        ("/target/", "target"),
        ("/__pycache__/", "__pycache__"),
        ("/.next/", ".next"),
        ("/deriveddata/", "DerivedData"),
        ("/pods/", "Pods")
    ]
    private static let transcriptLineNeedles: [Data] = [
        Data("\"usage\"".utf8),
        Data("token_usage".utf8),
        Data("\"tool_use\"".utf8),
        Data("\"tool_result\"".utf8),
        Data("\"function_call\"".utf8),
        Data("\"toolCall\"".utf8),
        Data("\"is_error\"".utf8),
        Data("\"model\"".utf8)
    ]

    func scanTranscripts(
        cutoffDate: Date?,
        timeZone: TimeZone,
        pricingResolver: LocalPricingResolver
    ) -> TranscriptWasteScanSummary {
        let files = SessionFileDiscovery.collectJSONLFiles(sources: [
            (SessionFileDiscovery.claudeRoots(custom: customClaudeRoots), JSONLSessionSourceKind.claude),
            (SessionFileDiscovery.ompRoots(custom: customOmpRoots), JSONLSessionSourceKind.omp),
            (SessionFileDiscovery.codexRoots(custom: customCodexRoots), JSONLSessionSourceKind.codex)
        ])
        let dates = ReaderDateParsers()
        dates.syncTimeZone(timeZone)

        var sessions: [SessionWasteSignals] = []
        var observedAgents = Set<JSONLSessionSourceKind>()
        var observedMCP = Set<String>()
        var observedExt = Set<String>()

        for file in files {
            if let cutoffDate, file.mtime < cutoffDate {
                continue
            }
            observedAgents.insert(file.kind)
            guard let signals = parseSessionSignals(
                file: file,
                dates: dates,
                pricingResolver: pricingResolver
            ) else {
                continue
            }
            if let cutoffDate, let lastTimestamp = signals.lastTimestamp, lastTimestamp < cutoffDate {
                continue
            }
            observedMCP.formUnion(signals.observedMCPServers)
            observedExt.formUnion(signals.observedExtensions)
            sessions.append(signals)
        }

        let totalTurns = sessions.reduce(0) { $0.addingSaturating($1.turnCount) }
        let totalSpend = sessions.reduce(0.0) { $0 + $1.totalSpendUSD }
        let totalTokens = sessions.reduce(0) { $0.addingSaturating($1.totalTokens) }
        let avgCostPerToken = (totalTokens > 0 && totalSpend > 0)
            ? (totalSpend / Double(totalTokens))
            : 0.000_003
        let findings = buildTranscriptFindings(from: sessions, avgCostPerToken: avgCostPerToken)

        return TranscriptWasteScanSummary(
            findings: findings,
            scannedSessionCount: sessions.count,
            totalTurnCount: totalTurns,
            totalSpendUSD: totalSpend,
            averageCostPerTokenUSD: avgCostPerToken,
            observedAgents: observedAgents,
            observedMCPServers: observedMCP,
            observedExtensions: observedExt
        )
    }

    private func parseSessionSignals(
        file: DiscoveredSessionFile<JSONLSessionSourceKind>,
        dates: ReaderDateParsers,
        pricingResolver: LocalPricingResolver
    ) -> SessionWasteSignals? {
        let sessionID = "\(file.kind.identifier)-\(String(file.cacheKey.prefix(12)))"
        var signals = SessionWasteSignals(sessionID: sessionID, agentKind: file.kind)

        do {
            _ = try JSONLStream.forEachLine(in: file.url, followSymlinks: false) { lineData in
                if !Self.mightContainDiagnosticSignal(lineData) { return true }
                guard let json = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any] else {
                    return true
                }
                consumeDiagnosticLine(
                    json: json,
                    kind: file.kind,
                    dates: dates,
                    pricingResolver: pricingResolver,
                    signals: &signals
                )
                return true
            }
        } catch {
            return nil
        }

        guard signals.turnCount > 0 || signals.readToolCount > 0 || signals.totalRetryTurns > 0 else {
            return nil
        }
        return signals
    }

    private static func mightContainDiagnosticSignal(_ lineData: Data) -> Bool {
        transcriptLineNeedles.contains { lineData.range(of: $0) != nil }
    }

    private func consumeDiagnosticLine(
        json: [String: Any],
        kind: JSONLSessionSourceKind,
        dates: ReaderDateParsers,
        pricingResolver: LocalPricingResolver,
        signals: inout SessionWasteSignals
    ) {
        if let model = JSONLUsageParsing.extractContextModel(from: json, kind: kind) {
            signals.activeModel = model
        }
        if let usage = extractDiagnosticUsage(
            json: json,
            kind: kind,
            dates: dates,
            fallbackModel: signals.activeModel
        ) {
            recordUsage(usage, pricingResolver: pricingResolver, signals: &signals)
        }
        let toolUses = extractToolUses(from: json)
        for tool in toolUses {
            recordToolUse(tool, signals: &signals)
        }
        if hasToolErrorResult(in: json) {
            signals.consecutiveToolErrors += 1
            if signals.consecutiveToolErrors >= 3 {
                signals.errorLoopTurns += 1
            }
        } else if !toolUses.isEmpty {
            signals.consecutiveToolErrors = 0
        }
    }

    private func extractDiagnosticUsage(
        json: [String: Any],
        kind: JSONLSessionSourceKind,
        dates: ReaderDateParsers,
        fallbackModel: String?
    ) -> ParsedJSONLUsage? {
        switch kind {
        case .claude:
            return JSONLUsageParsing.parseClaudeUsage(from: json, dates: dates)
        case .codex:
            return JSONLUsageParsing.parseCodexUsage(from: json, dates: dates, fallbackModel: fallbackModel)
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
        }
    }

    private func recordUsage(
        _ usage: ParsedJSONLUsage,
        pricingResolver: LocalPricingResolver,
        signals: inout SessionWasteSignals
    ) {
        signals.turnCount += 1
        signals.totalTokens = signals.totalTokens.addingSaturating(usage.totalTokens)
        let contextTokens = SafeNumerics.sumSaturating(
            usage.inputTokens,
            usage.cacheReadTokens,
            usage.cacheWriteTokens
        )
        signals.totalContextTokens = signals.totalContextTokens.addingSaturating(contextTokens)
        signals.peakTurnContextTokens = max(signals.peakTurnContextTokens, contextTokens)
        if let existing = signals.lastTimestamp {
            if usage.timestamp > existing { signals.lastTimestamp = usage.timestamp }
        } else {
            signals.lastTimestamp = usage.timestamp
        }

        let canonical = ModelName.canonical(usage.model)
        let breakdown = GraphJSON.TokenBreakdown(
            input: usage.inputTokens,
            output: usage.outputTokens,
            cacheRead: usage.cacheReadTokens,
            cacheWrite: usage.cacheWriteTokens,
            reasoning: usage.reasoningTokens
        )
        let row = GraphJSON.ClientRow(
            client: signals.agentKind.identifier,
            modelId: usage.model,
            providerId: nil,
            tokens: breakdown,
            cost: usage.explicitCostUSD > 0 ? usage.explicitCostUSD : nil
        )
        let cost = pricingResolver.resolveCostUSD(for: row, canonicalModel: canonical) ?? 0
        signals.totalSpendUSD += cost
    }

    private func extractToolUses(from json: [String: Any]) -> [ToolUseExtraction] {
        var results: [ToolUseExtraction] = []
        if let message = json["message"] as? [String: Any],
           let content = message["content"] as? [[String: Any]]
        {
            for item in content {
                if let extraction = parseToolUseBlock(item) {
                    results.append(extraction)
                }
            }
        }
        if let payload = json["payload"] as? [String: Any],
           let extraction = parseCodexFunctionCall(payload)
        {
            results.append(extraction)
        }
        return results
    }

    private func parseToolUseBlock(_ item: [String: Any]) -> ToolUseExtraction? {
        guard let blockType = item["type"] as? String, blockType == "tool_use" || blockType == "toolCall",
              let rawName = item["name"] as? String, !rawName.isEmpty else { return nil }
        let inputDict = (item["input"] as? [String: Any]) ?? (item["arguments"] as? [String: Any]) ?? [:]
        let targetPath = extractTargetPath(from: inputDict)
        let sigSeed = "\(rawName.lowercased())|\(targetPath ?? "")|\(inputDict.keys.sorted().joined(separator: ","))"
        return ToolUseExtraction(
            name: rawName,
            targetPath: targetPath,
            signature: Self.opaqueDigest(sigSeed)
        )
    }

    private func parseCodexFunctionCall(_ payload: [String: Any]) -> ToolUseExtraction? {
        guard let payloadType = payload["type"] as? String, payloadType == "function_call" || payloadType == "tool_use",
              let rawName = payload["name"] as? String, !rawName.isEmpty else { return nil }
        var inputDict: [String: Any] = [:]
        if let dict = payload["arguments"] as? [String: Any] {
            inputDict = dict
        } else if let argString = payload["arguments"] as? String,
                  let data = argString.data(using: .utf8),
                  let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        {
            inputDict = parsed
        }
        let targetPath = extractTargetPath(from: inputDict)
        let sigSeed = "\(rawName.lowercased())|\(targetPath ?? "")|\(inputDict.keys.sorted().joined(separator: ","))"
        return ToolUseExtraction(
            name: rawName,
            targetPath: targetPath,
            signature: Self.opaqueDigest(sigSeed)
        )
    }

    private func extractTargetPath(from input: [String: Any]) -> String? {
        for key in ["file_path", "path", "target_file", "AbsolutePath", "TargetFile", "directory", "pattern"] {
            if let value = input[key] as? String, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private func hasToolErrorResult(in json: [String: Any]) -> Bool {
        guard let message = json["message"] as? [String: Any],
              let content = message["content"] as? [[String: Any]] else { return false }
        return content.contains { item in
            (item["type"] as? String) == "tool_result" && (item["is_error"] as? Bool) == true
        }
    }

    private func recordToolUse(_ tool: ToolUseExtraction, signals: inout SessionWasteSignals) {
        let lowerName = tool.name.lowercased()
        recordToolIdentity(lowerName: lowerName, signals: &signals)
        recordToolCategory(lowerName: lowerName, targetPath: tool.targetPath, signals: &signals)
        recordDuplicateToolCall(signature: tool.signature, signals: &signals)
    }

    private func recordToolIdentity(lowerName: String, signals: inout SessionWasteSignals) {
        if lowerName.hasPrefix("mcp__") {
            let parts = lowerName.split(separator: "_", omittingEmptySubsequences: false)
            if parts.count >= 4 {
                let server = String(parts[2])
                if !server.isEmpty {
                    signals.observedMCPServers.insert(server)
                }
            }
        }
        if lowerName == "skill" || lowerName == "task" || lowerName == "slashcommand" {
            signals.observedExtensions.insert(lowerName)
        }
    }

    private func recordToolCategory(
        lowerName: String,
        targetPath: String?,
        signals: inout SessionWasteSignals
    ) {
        if Self.readToolNames.contains(lowerName) {
            signals.readToolCount += 1
            if let targetPath {
                let normalized = targetPath.replacingOccurrences(of: "\\", with: "/")
                signals.fileReadCounts[Self.opaqueDigest(normalized), default: 0] += 1
                recordJunkPathIfMatched(normalized, signals: &signals)
            }
        } else if Self.searchToolNames.contains(lowerName) {
            signals.readToolCount += 1
            if let targetPath {
                recordJunkPathIfMatched(targetPath.replacingOccurrences(of: "\\", with: "/"), signals: &signals)
            }
        } else if Self.editToolNames.contains(lowerName) {
            signals.editToolCount += 1
        }
    }

    private func recordDuplicateToolCall(signature: String, signals: inout SessionWasteSignals) {
        if signals.lastToolSignature == signature {
            signals.consecutiveDuplicateCalls += 1
            if signals.consecutiveDuplicateCalls >= 2 {
                signals.retryLoopTurns += 1
            }
        } else {
            signals.lastToolSignature = signature
            signals.consecutiveDuplicateCalls = 0
        }
    }

    private func recordJunkPathIfMatched(_ normalizedPath: String, signals: inout SessionWasteSignals) {
        let padded = "/\(normalizedPath.lowercased())/"
        for marker in Self.junkDirectoryMarkers where padded.contains(marker.segment) {
            signals.junkDirectoryHits += 1
            signals.junkDirectoryLabels.insert(marker.label)
            return
        }
    }
}
