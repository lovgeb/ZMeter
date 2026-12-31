import Foundation

/// Zero-PII per-turn row exposed inside `GET /v1/sessions`.
public struct LocalAPISessionTurnItem: Codable, Equatable, Sendable {
    public let turnIndex: Int
    public let timestamp: Date
    public let model: String
    public let inputTokens: Int
    public let outputTokens: Int
    public let cacheReadTokens: Int
    public let cacheWriteTokens: Int
    public let reasoningTokens: Int
    public let totalTokens: Int
    public let estimatedCostUSD: Double

    public init(from turn: SessionTurnRecord) {
        turnIndex = turn.turnIndex
        timestamp = turn.timestamp
        model = turn.canonicalModel
        inputTokens = turn.inputTokens
        outputTokens = turn.outputTokens
        cacheReadTokens = turn.cacheReadTokens
        cacheWriteTokens = turn.cacheWriteTokens
        reasoningTokens = turn.reasoningTokens
        totalTokens = turn.totalTokens
        estimatedCostUSD = turn.estimatedCostUSD
    }
}

/// Zero-PII session summary exposed inside `GET /v1/sessions`.
public struct LocalAPISessionItem: Codable, Equatable, Sendable {
    public let id: String
    public let agentID: String
    public let agentName: String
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
    public let totalTokens: Int
    public let cacheShare: Double?
    public let estimatedCostUSD: Double
    public let estimatedCacheSavingsUSD: Double
    public let turnCount: Int
    public let turnsTruncated: Bool?
    public let omittedTurnCount: Int?
    public let turns: [LocalAPISessionTurnItem]

    public init(from session: IndexedSession, includeTurns: Bool = true) {
        id = session.id
        agentID = session.agentID
        agentName = session.agentDisplayName
        dayKey = session.dayKey
        startedAt = session.startedAt
        endedAt = session.endedAt
        primaryModel = session.primaryModel
        modelsUsed = session.modelsUsed
        modelSwitches = session.modelSwitches
        inputTokens = session.inputTokens
        outputTokens = session.outputTokens
        cacheReadTokens = session.cacheReadTokens
        cacheWriteTokens = session.cacheWriteTokens
        reasoningTokens = session.reasoningTokens
        totalTokens = session.totalTokens
        cacheShare = session.cacheShare
        estimatedCostUSD = session.estimatedCostUSD
        estimatedCacheSavingsUSD = session.estimatedCacheSavingsUSD
        turnCount = session.turnCount
        let omitted = session.omittedTurnCount
        turnsTruncated = omitted > 0 ? true : nil
        omittedTurnCount = omitted > 0 ? omitted : nil
        turns = includeTurns ? session.turns.map(LocalAPISessionTurnItem.init(from:)) : []
    }
}

/// JSON payload returned by `GET /v1/sessions`.
/// Per-turn `turns` arrays are omitted by default (`[]`) unless `include_turns=true` is passed.
public struct LocalAPISessionsPayload: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let generatedAt: Date
    public let totalCount: Int
    public let filteredCount: Int
    public let returnedCount: Int
    public let sessions: [LocalAPISessionItem]

    public init(
        schemaVersion: Int = 1,
        generatedAt: Date,
        totalCount: Int,
        filteredCount: Int,
        sessions: [LocalAPISessionItem]
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.totalCount = totalCount
        self.filteredCount = filteredCount
        returnedCount = sessions.count
        self.sessions = sessions
    }
}

public extension LocalAPIRouter {
    static func buildSessionsPayload(
        state: LocalAPIStateSnapshot,
        queryItems: [String: String] = [:],
        now _: Date = Date()
    ) -> LocalAPISessionsPayload {
        let dateFilter = parseSessionDateFilter(queryItems: queryItems)
        let sortParam = queryItems["sort"]
        let parsedSort = sortParam != nil
            ? SessionSortField.parse(queryValue: sortParam)
            : (dateFilter == .all ? (.startTime, false) : (.cost, false))

        let query = SessionQuery(
            dateFilter: dateFilter,
            agentFilter: queryItems["agent"],
            modelFilter: queryItems["model"],
            projectFilter: queryItems["project"],
            searchText: queryItems["search"] ?? queryItems["q"] ?? "",
            sortField: parsedSort.field,
            sortAscending: parsedSort.ascending
        )
        let filtered = SessionQueryEngine.filterAndSort(sessions: state.sessions, query: query)
        let limit = parseSessionsLimit(queryItems["limit"])
        let includeTurns = parseBoolQueryParameter(queryItems["include_turns"], defaultValue: false)
        let bounded = filtered.prefix(limit).map {
            LocalAPISessionItem(from: $0, includeTurns: includeTurns)
        }
        return LocalAPISessionsPayload(
            schemaVersion: state.cachedSnapshot.schemaVersion,
            generatedAt: state.capturedAt,
            totalCount: state.sessions.count,
            filteredCount: filtered.count,
            sessions: Array(bounded)
        )
    }

    private static func parseBoolQueryParameter(_ raw: String?, defaultValue: Bool) -> Bool {
        guard let raw = trimmedNonEmpty(raw)?.lowercased() else {
            return defaultValue
        }
        switch raw {
        case "1", "true", "yes":
            return true
        case "0", "false", "no":
            return false
        default:
            return defaultValue
        }
    }

    private static func parseSessionDateFilter(queryItems: [String: String]) -> SessionDateFilter {
        if let date = trimmedNonEmpty(queryItems["date"]) {
            return .day(date)
        }
        if let fromDate = trimmedNonEmpty(queryItems["from"]),
           let toDate = trimmedNonEmpty(queryItems["to"])
        {
            return .range(startDayKey: min(fromDate, toDate), endDayKey: max(fromDate, toDate))
        }
        return .all
    }

    private static func parseSessionsLimit(_ raw: String?) -> Int {
        guard let raw = trimmedNonEmpty(raw), let parsed = Int(raw), parsed > 0 else {
            return 200
        }
        return min(parsed, 1000)
    }

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
