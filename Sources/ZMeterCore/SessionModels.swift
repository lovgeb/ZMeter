import Foundation

/// Per-turn metadata extracted from local coding-agent logs.
/// Strictly zero-PII: stores only timestamps, model identifiers, token counts, and estimated cost.
public struct SessionTurnRecord: Codable, Equatable, Sendable, Identifiable {
    public let turnIndex: Int
    public let timestamp: Date
    public let model: String
    public let canonicalModel: String
    public let inputTokens: Int
    public let outputTokens: Int
    public let cacheReadTokens: Int
    public let cacheWriteTokens: Int
    public let reasoningTokens: Int
    public let estimatedCostUSD: Double
    public let isExplicitCost: Bool

    public var id: Int { turnIndex }

    public var totalTokens: Int {
        SafeNumerics.sumSaturating(
            inputTokens,
            outputTokens,
            cacheReadTokens,
            cacheWriteTokens,
            reasoningTokens
        )
    }

    public init(
        turnIndex: Int,
        timestamp: Date,
        model: String,
        canonicalModel: String? = nil,
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cacheReadTokens: Int = 0,
        cacheWriteTokens: Int = 0,
        reasoningTokens: Int = 0,
        estimatedCostUSD: Double = 0,
        isExplicitCost: Bool = false
    ) {
        self.turnIndex = max(1, turnIndex)
        self.timestamp = timestamp
        self.model = model
        self.canonicalModel = canonicalModel ?? ModelName.canonical(model)
        self.inputTokens = SafeNumerics.clampNonNegative(inputTokens)
        self.outputTokens = SafeNumerics.clampNonNegative(outputTokens)
        self.cacheReadTokens = SafeNumerics.clampNonNegative(cacheReadTokens)
        self.cacheWriteTokens = SafeNumerics.clampNonNegative(cacheWriteTokens)
        self.reasoningTokens = SafeNumerics.clampNonNegative(reasoningTokens)
        self.estimatedCostUSD = (estimatedCostUSD.isFinite && estimatedCostUSD > 0) ? estimatedCostUSD : 0
        self.isExplicitCost = isExplicitCost
    }
}

/// Records a mid-session model transition between consecutive turns.
public struct SessionModelSwitch: Codable, Equatable, Sendable, Identifiable {
    public let turnIndex: Int
    public let timestamp: Date
    public let fromModel: String
    public let toModel: String

    public var id: String { "\(turnIndex)-\(fromModel)-\(toModel)" }

    public init(turnIndex: Int, timestamp: Date, fromModel: String, toModel: String) {
        self.turnIndex = turnIndex
        self.timestamp = timestamp
        self.fromModel = fromModel
        self.toModel = toModel
    }
}

/// Indexed summary of a single local coding session with optional per-turn breakdown.
/// Strictly zero-PII: contains no prompt text, message content, or raw filesystem paths.
public struct IndexedSession: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let agentID: String
    public let dayKey: String
    public let startedAt: Date
    public let endedAt: Date
    public let primaryModel: String
    public let modelsUsed: [String]
    public let modelSwitches: [SessionModelSwitch]
    public let inputTokens: Int
    public let outputTokens: Int
    public let cacheReadTokens: Int
    public let cacheWriteTokens: Int
    public let reasoningTokens: Int
    public let estimatedCostUSD: Double
    public let estimatedCacheSavingsUSD: Double
    public let turnCount: Int
    public let turns: [SessionTurnRecord]
    public let projectKey: String?
    public let projectName: String?
    public let gitBranch: String?
    public let searchableText: String

    public var totalTokens: Int {
        SafeNumerics.sumSaturating(
            inputTokens,
            outputTokens,
            cacheReadTokens,
            cacheWriteTokens,
            reasoningTokens
        )
    }

    public var cacheShare: Double? {
        PromptCacheMetrics.hitRate(
            input: inputTokens,
            cacheRead: cacheReadTokens,
            cacheWrite: cacheWriteTokens
        )
    }

    public var agentDisplayName: String {
        AgentNaming.displayName(for: agentID)
    }

    /// Number of earlier turns omitted when `turns` retains only the latest bounded window.
    public var omittedTurnCount: Int {
        guard !turns.isEmpty else { return 0 }
        return max(0, turnCount - turns.count)
    }

    /// True when `turns` holds a truncated trailing window of `turnCount`.
    public var hasTruncatedTurns: Bool {
        omittedTurnCount > 0
    }

    public init(
        id: String,
        agentID: String,
        dayKey: String,
        startedAt: Date,
        endedAt: Date,
        primaryModel: String,
        modelsUsed: [String],
        modelSwitches: [SessionModelSwitch] = [],
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cacheReadTokens: Int = 0,
        cacheWriteTokens: Int = 0,
        reasoningTokens: Int = 0,
        estimatedCostUSD: Double = 0,
        estimatedCacheSavingsUSD: Double = 0,
        turnCount: Int = 0,
        turns: [SessionTurnRecord] = [],
        projectKey: String? = nil,
        projectName: String? = nil,
        gitBranch: String? = nil
    ) {
        self.id = id
        self.agentID = agentID
        self.dayKey = dayKey
        self.startedAt = startedAt
        self.endedAt = max(startedAt, endedAt)
        self.primaryModel = primaryModel
        self.modelsUsed = modelsUsed
        self.modelSwitches = modelSwitches
        self.inputTokens = SafeNumerics.clampNonNegative(inputTokens)
        self.outputTokens = SafeNumerics.clampNonNegative(outputTokens)
        self.cacheReadTokens = SafeNumerics.clampNonNegative(cacheReadTokens)
        self.cacheWriteTokens = SafeNumerics.clampNonNegative(cacheWriteTokens)
        self.reasoningTokens = SafeNumerics.clampNonNegative(reasoningTokens)
        self.estimatedCostUSD = (estimatedCostUSD.isFinite && estimatedCostUSD > 0) ? estimatedCostUSD : 0
        self.estimatedCacheSavingsUSD = (estimatedCacheSavingsUSD.isFinite && estimatedCacheSavingsUSD > 0)
            ? estimatedCacheSavingsUSD
            : 0
        self.turnCount = max(turnCount, turns.count)
        self.turns = turns
        self.projectKey = projectKey
        self.projectName = projectName
        self.gitBranch = gitBranch
        searchableText = Self.buildSearchableText(
            id: id,
            agentID: agentID,
            dayKey: dayKey,
            primaryModel: primaryModel,
            modelsUsed: modelsUsed,
            projectName: projectName,
            gitBranch: gitBranch
        )
    }

    static func buildSearchableText(
        id: String,
        agentID: String,
        dayKey: String,
        primaryModel: String,
        modelsUsed: [String],
        projectName: String? = nil,
        gitBranch: String? = nil
    ) -> String {
        let agentName = AgentNaming.displayName(for: agentID)
        var parts = [id, agentID, agentName, dayKey, primaryModel] + modelsUsed
        if let projectName, !projectName.isEmpty {
            parts.append(projectName)
        }
        if let gitBranch, !gitBranch.isEmpty {
            parts.append(gitBranch)
        }
        return parts.joined(separator: " ").lowercased()
    }
}

/// Telemetry counters exposed by `SessionIndexScanner` for tests and diagnostics.
public struct SessionIndexScanStats: Equatable, Sendable {
    public var filesStatted = 0
    public var filesParsed = 0
    public var cacheHits = 0
    public var tailAppends = 0
    public var sqliteOpened = 0
    public var sessionCount = 0
    public var directoriesVisited = 0
    public var hotPathsRestatted = 0
    public var coldReconciliationSweeps = 0
    public var indexRebuilds = 0

    public init(
        filesStatted: Int = 0,
        filesParsed: Int = 0,
        cacheHits: Int = 0,
        tailAppends: Int = 0,
        sqliteOpened: Int = 0,
        sessionCount: Int = 0,
        directoriesVisited: Int = 0,
        hotPathsRestatted: Int = 0,
        coldReconciliationSweeps: Int = 0,
        indexRebuilds: Int = 0
    ) {
        self.filesStatted = filesStatted
        self.filesParsed = filesParsed
        self.cacheHits = cacheHits
        self.tailAppends = tailAppends
        self.sqliteOpened = sqliteOpened
        self.sessionCount = sessionCount
        self.directoriesVisited = directoriesVisited
        self.hotPathsRestatted = hotPathsRestatted
        self.coldReconciliationSweeps = coldReconciliationSweeps
        self.indexRebuilds = indexRebuilds
    }
}

/// Sort columns supported by the Session Explorer table and `GET /v1/sessions`.
public enum SessionSortField: String, CaseIterable, Codable, Equatable, Sendable {
    case cost
    case startTime
    case tokens
    case cacheShare
    case turns
    case agent
    case model

    private static let queryMap: [String: (field: SessionSortField, ascending: Bool)] = [
        "cost": (.cost, false),
        "cost_desc": (.cost, false),
        "cost_asc": (.cost, true),
        "time": (.startTime, false),
        "date": (.startTime, false),
        "time_desc": (.startTime, false),
        "date_desc": (.startTime, false),
        "time_asc": (.startTime, true),
        "date_asc": (.startTime, true),
        "tokens": (.tokens, false),
        "tokens_desc": (.tokens, false),
        "tokens_asc": (.tokens, true),
        "cache": (.cacheShare, false),
        "cache_desc": (.cacheShare, false),
        "cache_asc": (.cacheShare, true),
        "turns": (.turns, false),
        "turns_desc": (.turns, false),
        "turns_asc": (.turns, true),
        "agent": (.agent, true),
        "agent_asc": (.agent, true),
        "agent_desc": (.agent, false),
        "model": (.model, true),
        "model_asc": (.model, true),
        "model_desc": (.model, false)
    ]

    public static func parse(queryValue: String?) -> (field: SessionSortField, ascending: Bool) {
        let raw = (queryValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return queryMap[raw] ?? (.startTime, false)
    }
}

/// Date filtering options for the Session Explorer and `GET /v1/sessions`.
public enum SessionDateFilter: Equatable, Sendable {
    case all
    case day(String)
    case range(startDayKey: String, endDayKey: String)

    public func matches(dayKey: String) -> Bool {
        switch self {
        case .all:
            true
        case let .day(target):
            dayKey == target
        case let .range(start, end):
            dayKey >= start && dayKey <= end
        }
    }
}

/// Filter and sort parameters evaluated by `SessionQueryEngine`.
public struct SessionQuery: Equatable, Sendable {
    public var dateFilter: SessionDateFilter
    public var agentFilter: String?
    public var modelFilter: String?
    public var projectFilter: String?
    public var sessionIDsFilter: Set<String>?
    public var searchText: String
    public var sortField: SessionSortField
    public var sortAscending: Bool

    public init(
        dateFilter: SessionDateFilter = .all,
        agentFilter: String? = nil,
        modelFilter: String? = nil,
        projectFilter: String? = nil,
        sessionIDsFilter: Set<String>? = nil,
        searchText: String = "",
        sortField: SessionSortField = .startTime,
        sortAscending: Bool = false
    ) {
        self.dateFilter = dateFilter
        self.agentFilter = agentFilter
        self.modelFilter = modelFilter
        self.projectFilter = projectFilter
        self.sessionIDsFilter = sessionIDsFilter
        self.searchText = searchText
        self.sortField = sortField
        self.sortAscending = sortAscending
    }
}
