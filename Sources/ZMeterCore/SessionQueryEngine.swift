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
        let canonicalModel = normalizedModel.map { ModelName.canonical($0).lowercased() }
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
            if let normalizedModel,
               let canonicalModel,
               !matchesModel(session, target: normalizedModel, canonicalTarget: canonicalModel)
            {
                continue
            }
            if let normalizedProject, !matchesProject(session, target: normalizedProject) { continue }
            if let sessionIDsFilter = query.sessionIDsFilter, !sessionIDsFilter.contains(session.id) { continue }
            if !searchTokens.isEmpty, !matchesSearch(session, tokens: searchTokens) { continue }
            filtered.append(session)
        }

        guard filtered.count > 1 else { return filtered }
        return sortedSessions(filtered, field: query.sortField, ascending: query.sortAscending)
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

    private static func matchesModel(
        _ session: IndexedSession,
        target: String,
        canonicalTarget: String
    ) -> Bool {
        let loweredPrimary = session.primaryModel.lowercased()
        if loweredPrimary == target || loweredPrimary == canonicalTarget {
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

    private struct DoubleSortEntry {
        let key: Double
        let startedAt: Date
        let id: String
        let index: Int
    }

    private struct IntSortEntry {
        let key: Int
        let startedAt: Date
        let id: String
        let index: Int
    }

    private static func sortedSessions(
        _ sessions: [IndexedSession],
        field: SessionSortField,
        ascending: Bool
    ) -> [IndexedSession] {
        switch field {
        case .cost:
            sortByDoubleKey(sessions, ascending: ascending) { $0.estimatedCostUSD }
        case .startTime:
            sortByDoubleKey(sessions, ascending: ascending) { $0.startedAt.timeIntervalSince1970 }
        case .cacheShare:
            sortByDoubleKey(sessions, ascending: ascending) { $0.cacheShare ?? -1 }
        case .tokens:
            sortByIntKey(sessions, ascending: ascending) { $0.totalTokens }
        case .turns:
            sortByIntKey(sessions, ascending: ascending) { $0.turnCount }
        case .agent:
            sortByLocalizedStringKey(sessions, ascending: ascending) { $0.agentDisplayName }
        case .model:
            sortByLocalizedStringKey(sessions, ascending: ascending) { $0.primaryModel }
        }
    }

    private static func sortByDoubleKey(
        _ sessions: [IndexedSession],
        ascending: Bool,
        key: (IndexedSession) -> Double
    ) -> [IndexedSession] {
        var entries: [DoubleSortEntry] = []
        entries.reserveCapacity(sessions.count)
        for (index, session) in sessions.enumerated() {
            entries.append(DoubleSortEntry(
                key: key(session),
                startedAt: session.startedAt,
                id: session.id,
                index: index
            ))
        }
        entries.sort { lhs, rhs in
            if lhs.key < rhs.key { return ascending }
            if lhs.key > rhs.key { return !ascending }
            if lhs.startedAt != rhs.startedAt {
                return lhs.startedAt > rhs.startedAt
            }
            return lhs.id < rhs.id
        }
        return entries.map { sessions[$0.index] }
    }

    private static func sortByIntKey(
        _ sessions: [IndexedSession],
        ascending: Bool,
        key: (IndexedSession) -> Int
    ) -> [IndexedSession] {
        var entries: [IntSortEntry] = []
        entries.reserveCapacity(sessions.count)
        for (index, session) in sessions.enumerated() {
            entries.append(IntSortEntry(
                key: key(session),
                startedAt: session.startedAt,
                id: session.id,
                index: index
            ))
        }
        entries.sort { lhs, rhs in
            if lhs.key != rhs.key {
                return ascending ? lhs.key < rhs.key : lhs.key > rhs.key
            }
            if lhs.startedAt != rhs.startedAt {
                return lhs.startedAt > rhs.startedAt
            }
            return lhs.id < rhs.id
        }
        return entries.map { sessions[$0.index] }
    }

    private static func sortByLocalizedStringKey(
        _ sessions: [IndexedSession],
        ascending: Bool,
        key: (IndexedSession) -> String
    ) -> [IndexedSession] {
        var rawKeys: [String] = []
        rawKeys.reserveCapacity(sessions.count)
        var uniqueKeys = Set<String>()
        for session in sessions {
            let value = key(session)
            rawKeys.append(value)
            uniqueKeys.insert(value)
        }

        let sortedUnique = uniqueKeys.sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
        var rankByKey: [String: Int] = [:]
        rankByKey.reserveCapacity(sortedUnique.count)
        var currentRank = 0
        for (index, value) in sortedUnique.enumerated() {
            if index > 0,
               sortedUnique[index - 1].localizedCaseInsensitiveCompare(value) != .orderedSame
            {
                currentRank += 1
            }
            rankByKey[value] = currentRank
        }

        var entries: [IntSortEntry] = []
        entries.reserveCapacity(sessions.count)
        for (index, session) in sessions.enumerated() {
            entries.append(IntSortEntry(
                key: rankByKey[rawKeys[index]] ?? 0,
                startedAt: session.startedAt,
                id: session.id,
                index: index
            ))
        }
        entries.sort { lhs, rhs in
            if lhs.key != rhs.key {
                return ascending ? lhs.key < rhs.key : lhs.key > rhs.key
            }
            if lhs.startedAt != rhs.startedAt {
                return lhs.startedAt > rhs.startedAt
            }
            return lhs.id < rhs.id
        }
        return entries.map { sessions[$0.index] }
    }
}
