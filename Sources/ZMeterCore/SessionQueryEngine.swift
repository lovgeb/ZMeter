import Foundation

/// Pure, allocation-light query engine for filtering and sorting indexed sessions.
/// Designed to filter and sort 10,000 indexed sessions well under 100ms.
public enum SessionQueryEngine {
    public static func filterAndSort(
        sessions: [IndexedSession],
        query: SessionQuery
    ) -> [IndexedSession] {
        let normalizedAgent = normalizeOptional(query.agentFilter)
        let normalizedModel = normalizeOptional(query.modelFilter)
        let normalizedProject = normalizeOptional(query.projectFilter)
        let searchTokens = query.searchText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)

        var filtered: [IndexedSession] = []
        filtered.reserveCapacity(min(sessions.count, 256))

        for session in sessions {
            guard query.dateFilter.matches(dayKey: session.dayKey) else { continue }
            if let normalizedAgent, !matchesAgent(session, target: normalizedAgent) { continue }
            if let normalizedModel, !matchesModel(session, target: normalizedModel) { continue }
            if let normalizedProject, !matchesProject(session, target: normalizedProject) { continue }
            if !searchTokens.isEmpty, !matchesSearch(session, tokens: searchTokens) { continue }
            filtered.append(session)
        }

        sort(&filtered, field: query.sortField, ascending: query.sortAscending)
        return filtered
    }

    private static func normalizeOptional(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func matchesProject(_ session: IndexedSession, target: String) -> Bool {
        session.projectKey?.lowercased() == target
    }

    private static func matchesAgent(_ session: IndexedSession, target: String) -> Bool {
        session.agentID.lowercased() == target
            || session.agentDisplayName.lowercased() == target
    }

    private static func matchesModel(_ session: IndexedSession, target: String) -> Bool {
        let canonicalTarget = ModelName.canonical(target).lowercased()
        if session.primaryModel.lowercased() == target || session.primaryModel.lowercased() == canonicalTarget {
            return true
        }
        return session.modelsUsed.contains { model in
            let lowered = model.lowercased()
            return lowered == target || lowered == canonicalTarget
        }
    }

    private static func matchesSearch(_ session: IndexedSession, tokens: [String]) -> Bool {
        for token in tokens where !session.searchableText.contains(token) {
            return false
        }
        return true
    }

    private static func sort(
        _ sessions: inout [IndexedSession],
        field: SessionSortField,
        ascending: Bool
    ) {
        sessions.sort { lhs, rhs in
            let primaryOrder = compare(lhs, rhs, by: field)
            if primaryOrder != 0 {
                return ascending ? primaryOrder < 0 : primaryOrder > 0
            }
            if lhs.startedAt != rhs.startedAt {
                return lhs.startedAt > rhs.startedAt
            }
            return lhs.id < rhs.id
        }
    }

    private static func compare(_ lhs: IndexedSession, _ rhs: IndexedSession, by field: SessionSortField) -> Int {
        switch field {
        case .cost:
            compareDouble(lhs.estimatedCostUSD, rhs.estimatedCostUSD)
        case .startTime:
            compareDouble(lhs.startedAt.timeIntervalSince1970, rhs.startedAt.timeIntervalSince1970)
        case .tokens:
            compareInt(lhs.totalTokens, rhs.totalTokens)
        case .cacheShare:
            compareDouble(lhs.cacheShare ?? -1, rhs.cacheShare ?? -1)
        case .turns:
            compareInt(lhs.turnCount, rhs.turnCount)
        case .agent:
            compareString(lhs.agentDisplayName, rhs.agentDisplayName)
        case .model:
            compareString(lhs.primaryModel, rhs.primaryModel)
        }
    }

    private static func compareDouble(_ lhs: Double, _ rhs: Double) -> Int {
        if lhs < rhs { return -1 }
        if lhs > rhs { return 1 }
        return 0
    }

    private static func compareInt(_ lhs: Int, _ rhs: Int) -> Int {
        if lhs < rhs { return -1 }
        if lhs > rhs { return 1 }
        return 0
    }

    private static func compareString(_ lhs: String, _ rhs: String) -> Int {
        switch lhs.localizedCaseInsensitiveCompare(rhs) {
        case .orderedAscending: -1
        case .orderedDescending: 1
        case .orderedSame: 0
        }
    }
}
