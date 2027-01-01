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
        kind: JSONLSessionSourceKind,
        state: inout FileParseState
    ) -> Bool {
        guard JSONLUsageParsing.mightContainProjectOrUsage(lineData) else { return true }
        guard let json = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any] else {
            return false
        }
        if let extractedProject = JSONLUsageParsing.extractProjectIdentity(from: json) {
            state.activeProject = extractedProject
            state.identities[extractedProject.projectKey] = extractedProject
        }
        if let extractedBranch = JSONLUsageParsing.extractGitBranch(from: json) {
            state.activeBranch = extractedBranch
        }
        if let contextModel = JSONLUsageParsing.extractContextModel(from: json, kind: kind) {
            state.activeModel = contextModel
        }
        guard let project = state.activeProject, let record = extractUsageRecord(
            from: json,
            kind: kind,
            fallbackModel: state.activeModel
        ) else { return true }

        let dayKey = dates.dayKey(for: record.date)
        let modelKey = record.model.lowercased()
        let clientID = kind.identifier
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

    func extractUsageRecord(
        from json: [String: Any],
        kind: JSONLSessionSourceKind,
        fallbackModel: String? = nil
    ) -> ParsedUsageRecord? {
        let parsed: ParsedJSONLUsage? = switch kind {
        case .codex:
            JSONLUsageParsing.parseCodexUsage(from: json, dates: dates, fallbackModel: fallbackModel)
        case .claude:
            JSONLUsageParsing.parseClaudeUsage(from: json, dates: dates)
        case .omp:
            JSONLUsageParsing.parseMessageUsage(from: json, dates: dates, requireAssistantRole: false)
        }
        guard let parsed else { return nil }
        let usage = ProjectDayUsage(
            input: parsed.inputTokens,
            output: parsed.outputTokens,
            cacheRead: parsed.cacheReadTokens,
            cacheWrite: parsed.cacheWriteTokens,
            reasoning: parsed.reasoningTokens,
            explicitCostUSD: parsed.explicitCostUSD,
            explicitPricedTokens: parsed.explicitCostUSD > 0 ? parsed.totalTokens : 0
        )
        return ParsedUsageRecord(date: parsed.timestamp, model: parsed.model, usage: usage)
    }
}
