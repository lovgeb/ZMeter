import Foundation

extension ProjectSessionScanner {
    struct ParsedUsageRecord {
        let date: Date
        let model: String
        let usage: ProjectDayUsage
    }

    private struct FileParseState {
        var daily: ProjectDailyUsageTable
        var dailyByBranch: ProjectDailyBranchUsageTable
        var identities: [String: ProjectIdentity]
        var activeProject: ProjectIdentity?
        var activeModel: String?
        var activeBranch: String?
        var lastSec: Double?

        init(existing: CachedSessionFile?) {
            daily = existing?.daily ?? [:]
            dailyByBranch = existing?.dailyByBranch ?? [:]
            identities = existing?.identities ?? [:]
            activeProject = existing?.lastProject
            activeModel = existing?.lastModel
            activeBranch = existing?.lastBranch
            lastSec = existing?.last
        }
    }

    func parseSessionFile(
        _ file: DiscoveredFile,
        existing: CachedSessionFile?
    ) -> CachedSessionFile? {
        var state = FileParseState(existing: existing)
        let newOffset: UInt64
        do {
            newOffset = try JSONLStream.forEachLine(
                in: file.url,
                fromOffset: existing?.offset ?? 0,
                followSymlinks: false
            ) { lineData in
                consumeProjectLine(lineData, kind: file.kind, state: &state)
            }
        } catch {
            return nil
        }

        return CachedSessionFile(
            mtime: file.mtime.timeIntervalSince1970,
            size: file.size,
            offset: newOffset,
            last: state.lastSec,
            lastProject: state.activeProject,
            lastModel: state.activeModel,
            lastBranch: state.activeBranch,
            identities: state.identities,
            daily: state.daily,
            dailyByBranch: state.dailyByBranch
        )
    }

    private func consumeProjectLine(
        _ lineData: Data,
        kind: SourceKind,
        state: inout FileParseState
    ) -> Bool {
        guard Self.mightContainProjectOrUsage(lineData) else { return true }
        guard let json = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any] else {
            return false
        }
        if let extractedProject = Self.extractProjectIdentity(from: json) {
            state.activeProject = extractedProject
            state.identities[extractedProject.projectKey] = extractedProject
        }
        if let extractedBranch = Self.extractGitBranch(from: json) {
            state.activeBranch = extractedBranch
        }
        if let contextModel = Self.extractContextModel(from: json, kind: kind) {
            state.activeModel = contextModel
        }
        guard let project = state.activeProject, let record = extractUsageRecord(
            from: json,
            kind: kind,
            fallbackModel: state.activeModel
        ) else { return true }

        let dayKey = dates.dayKey(for: record.date)
        let modelKey = record.model.lowercased()
        let clientID = kind.clientID
        state.daily[dayKey, default: [:]][project.projectKey, default: [:]][clientID, default: [:]][
            modelKey,
            default: ProjectDayUsage()
        ].add(record.usage)
        if let branch = state.activeBranch {
            state.dailyByBranch[dayKey, default: [:]][project.projectKey, default: [:]][
                branch,
                default: [:]
            ][clientID, default: [:]][modelKey, default: ProjectDayUsage()].add(record.usage)
        }
        state.identities[project.projectKey] = project
        let tsSec = record.date.timeIntervalSince1970
        if tsSec > (state.lastSec ?? -Double.infinity) {
            state.lastSec = tsSec
        }
        return true
    }

    static func mightContainProjectOrUsage(_ lineData: Data) -> Bool {
        lineData.range(of: usageNeedle) != nil
            || lineData.range(of: tokenUsageNeedle) != nil
            || lineData.range(of: modelNeedle) != nil
            || lineData.range(of: cwdNeedle) != nil
            || lineData.range(of: workingDirNeedle) != nil
            || lineData.range(of: projectDirNeedle) != nil
            || lineData.range(of: workspaceNeedle) != nil
            || lineData.range(of: gitBranchNeedle) != nil
            || lineData.range(of: gitBranchSnakeNeedle) != nil
            || lineData.range(of: branchNeedle) != nil
    }

    static func extractProjectIdentity(from json: [String: Any]) -> ProjectIdentity? {
        if let direct = extractProjectIdentityFromDictionary(json) {
            return direct
        }
        if let meta = json["session"] as? [String: Any],
           let nested = extractProjectIdentityFromDictionary(meta)
        {
            return nested
        }
        if let payload = json["payload"] as? [String: Any] {
            if let nested = extractProjectIdentityFromDictionary(payload) {
                return nested
            }
            if let payloadSession = payload["session"] as? [String: Any],
               let nested = extractProjectIdentityFromDictionary(payloadSession)
            {
                return nested
            }
        }
        return nil
    }

    static func extractGitBranch(from json: [String: Any]) -> String? {
        if let direct = extractGitBranchFromDictionary(json) {
            return direct
        }
        if let meta = json["session"] as? [String: Any],
           let nested = extractGitBranchFromDictionary(meta)
        {
            return nested
        }
        if let payload = json["payload"] as? [String: Any] {
            if let nested = extractGitBranchFromDictionary(payload) {
                return nested
            }
            if let payloadSession = payload["session"] as? [String: Any],
               let nested = extractGitBranchFromDictionary(payloadSession)
            {
                return nested
            }
        }
        return nil
    }

    static func extractContextModel(from json: [String: Any], kind: SourceKind) -> String? {
        guard kind == .codex else { return nil }
        if let payload = json["payload"] as? [String: Any],
           let model = payload["model"] as? String,
           !model.isEmpty
        {
            return model
        }
        if let model = json["model"] as? String, !model.isEmpty {
            return model
        }
        return nil
    }

    func extractUsageRecord(
        from json: [String: Any],
        kind: SourceKind,
        fallbackModel: String? = nil
    ) -> ParsedUsageRecord? {
        guard let stamp = json["timestamp"] as? String, let date = dates.parseISO8601(stamp) else { return nil }
        if kind == .codex {
            return extractCodexUsageRecord(from: json, date: date, fallbackModel: fallbackModel)
        }
        let message = json["message"] as? [String: Any]
        guard let usageDict = (message?["usage"] as? [String: Any]) ?? (json["usage"] as? [String: Any]) else {
            return nil
        }

        if kind == .claude {
            let role = (message?["role"] as? String) ?? (json["type"] as? String)
            if let role, role != "assistant" {
                return nil
            }
        }

        let rawModel = (message?["model"] as? String) ?? (json["model"] as? String)
        guard let model = rawModel, !model.isEmpty else { return nil }

        let input = Self.intValue(usageDict, keys: ["input_tokens", "inputTokens", "input"])
        let output = Self.intValue(usageDict, keys: ["output_tokens", "outputTokens", "output"])
        let cacheRead = Self.intValue(usageDict, keys: ["cache_read_input_tokens", "cacheReadInputTokens", "cacheRead"])
        let cacheWrite = Self.intValue(
            usageDict,
            keys: ["cache_creation_input_tokens", "cacheCreationInputTokens", "cacheWrite"]
        )
        let reasoning = Self.intValue(usageDict, keys: ["reasoning_tokens", "reasoningTokens", "reasoning"])

        let nestedCost = (usageDict["cost"] as? [String: Any])?["total"] as? Double
        let rawCost = (json["costUSD"] as? Double) ?? (usageDict["costUSD"] as? Double) ?? nestedCost ?? 0
        return buildUsageRecord(
            date: date,
            model: model,
            tokens: ParsedTokenCounts(
                input: input,
                output: output,
                cacheRead: cacheRead,
                cacheWrite: cacheWrite,
                reasoning: reasoning
            ),
            rawCost: rawCost
        )
    }

    private func extractCodexUsageRecord(
        from json: [String: Any],
        date: Date,
        fallbackModel: String?
    ) -> ParsedUsageRecord? {
        let payload = json["payload"] as? [String: Any]
        let info = payload?["info"] as? [String: Any]
        let usageDict = (info?["last_token_usage"] as? [String: Any])
            ?? (payload?["usage"] as? [String: Any])
            ?? (json["usage"] as? [String: Any])
        guard let usageDict else { return nil }

        let model = (payload?["model"] as? String)
            ?? (json["model"] as? String)
            ?? fallbackModel
            ?? "gpt-5-codex"
        let input = Self.intValue(usageDict, keys: ["input_tokens", "inputTokens", "input"])
        let output = Self.intValue(usageDict, keys: ["output_tokens", "outputTokens", "output"])
        let cacheRead = Self.intValue(
            usageDict,
            keys: ["cached_input_tokens", "cache_read_input_tokens", "cacheReadInputTokens", "cacheRead"]
        )
        let cacheWrite = Self.intValue(
            usageDict,
            keys: ["cache_creation_input_tokens", "cacheCreationInputTokens", "cacheWrite"]
        )
        let reasoning = Self.intValue(
            usageDict,
            keys: ["reasoning_output_tokens", "reasoning_tokens", "reasoningTokens", "reasoning"]
        )

        let nestedCost = (usageDict["cost"] as? [String: Any])?["total"] as? Double
        let rawCost = (json["costUSD"] as? Double) ?? (usageDict["costUSD"] as? Double) ?? nestedCost ?? 0
        return buildUsageRecord(
            date: date,
            model: model,
            tokens: ParsedTokenCounts(
                input: input,
                output: output,
                cacheRead: cacheRead,
                cacheWrite: cacheWrite,
                reasoning: reasoning
            ),
            rawCost: rawCost
        )
    }

    private struct ParsedTokenCounts {
        let input: Int
        let output: Int
        let cacheRead: Int
        let cacheWrite: Int
        let reasoning: Int
    }

    private func buildUsageRecord(
        date: Date,
        model: String,
        tokens: ParsedTokenCounts,
        rawCost: Double
    ) -> ParsedUsageRecord? {
        let validCost = (rawCost.isFinite && rawCost > 0) ? rawCost : 0
        let total = SafeNumerics.sumSaturating(
            tokens.input,
            tokens.output,
            tokens.cacheRead,
            tokens.cacheWrite,
            tokens.reasoning
        )
        guard total > 0 else { return nil }
        let usage = ProjectDayUsage(
            input: tokens.input,
            output: tokens.output,
            cacheRead: tokens.cacheRead,
            cacheWrite: tokens.cacheWrite,
            reasoning: tokens.reasoning,
            explicitCostUSD: validCost,
            explicitPricedTokens: validCost > 0 ? total : 0
        )
        return ParsedUsageRecord(date: date, model: model, usage: usage)
    }

    private static func extractProjectIdentityFromDictionary(_ dict: [String: Any]) -> ProjectIdentity? {
        for key in ["cwd", "workingDirectory", "projectDir", "workspace"] {
            if let raw = dict[key] as? String, let sanitized = ProjectPathSanitizer.sanitize(raw) {
                return sanitized
            }
        }
        return nil
    }

    private static func extractGitBranchFromDictionary(_ dict: [String: Any]) -> String? {
        for key in ["gitBranch", "git_branch", "branch"] {
            if let raw = dict[key] as? String, let sanitized = ProjectPathSanitizer.sanitizeBranch(raw) {
                return sanitized
            }
        }
        if let git = dict["git"] as? [String: Any],
           let raw = git["branch"] as? String,
           let sanitized = ProjectPathSanitizer.sanitizeBranch(raw)
        {
            return sanitized
        }
        return nil
    }

    private static func intValue(_ dict: [String: Any], keys: [String]) -> Int {
        for key in keys {
            if let intVal = dict[key] as? Int {
                return SafeNumerics.clampNonNegative(intVal)
            }
            if let num = dict[key] as? NSNumber {
                return SafeNumerics.clampNonNegative(num.intValue)
            }
        }
        return 0
    }
}
