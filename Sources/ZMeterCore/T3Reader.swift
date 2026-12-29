import Foundation
import SQLite3

/// One agent running inside a host tool (T3 Code, OpenChamber).
public struct HostedAgent: Equatable, Sendable {
    public let agentID: String
    /// model id the agent runs now, where the host knows one
    public let model: String?
    public let lastActivity: Date

    /// working-card line: "Antigravity · gemini-4-hydrogen" (agent ·
    /// model), or just the agent when the host doesn't know a model
    public var label: String {
        let agent = AgentNaming.displayName(for: agentID)
        guard let model else { return agent }
        return agent + " · " + ModelName.canonical(model)
    }
}

/// T3 Code (t3.tools IDE) is a client that works by attaching providers —
/// antigravity, claudeAgent, opencode, codebuddy, glm, qwen, qoder — over
/// ACP; every provider session and turn is projected into
/// `~/.t3/userdata/statev2.sqlite`. Two jobs fall out of that store:
///
/// 1. Working card: which providers attach and which model each runs.
///    Session rows name provider and model, but their `updated_at` only
///    moves on session state changes — turn rows carry the live timestamps.
/// 2. Token merge for the providers tokscale cannot see (antigravity
///    family, glm, qwen, qoder, …): `turnTokenUsage` on each turn rows a
///    full per-turn accounting, and tokscale's antigravity numbers stop in
///    October while T3 burns millions of tokens a day. claudeAgent /
///    opencode / codebuddy are excluded — tokscale already counts those
///    from the agents' own session logs.
public struct T3Summary: Equatable, Sendable {
    public var hosted: [HostedAgent] = []
    /// day key → model id → usage for the merge providers only
    public var daily: DailyUsageTable = [:]
    /// sanitized per-project usage for merge providers carrying a workspace cwd
    public var projectUsage = ProjectUsageSummary()
    public var lastActivity: Date? { hosted.map(\.lastActivity).max() }

    public init(
        hosted: [HostedAgent] = [],
        daily: DailyUsageTable = [:],
        projectUsage: ProjectUsageSummary = ProjectUsageSummary()
    ) {
        self.hosted = hosted
        self.daily = daily
        self.projectUsage = projectUsage
    }
}

private struct T3CachedHostedAgent: Codable, Equatable {
    var agentID: String
    var model: String?
    var lastActivity: Double

    init(_ agent: HostedAgent) {
        agentID = agent.agentID
        model = agent.model
        lastActivity = agent.lastActivity.timeIntervalSince1970
    }
}

private struct T3ColdDaily: Codable, Equatable {
    var finalizedDaily: DailyUsageTable
    var finalizedProjectDaily: ProjectDailyUsageTable?
    var projectIdentities: [String: ProjectIdentity]?
}

private struct T3HotDaily: Codable, Equatable {
    var count: Int
    var totalTurnCount: Int?
    var maxWatermark: String
    var completedCount: Int
    var finalizedUpToRowID: Int64
    var pendingRowIDs: [Int64]
    var pendingDaily: DailyUsageTable
    var pendingProjectDaily: ProjectDailyUsageTable?
    var pendingProjectIdentities: [String: ProjectIdentity]?
    var timeZoneID: String
    var fileSignature: SQLiteFileSignature?
    var hosted: [T3CachedHostedAgent]?
}

private struct T3LegacyCachedDaily: Decodable {
    var count: Int
    var maxWatermark: String
    var completedCount: Int
    var finalizedUpToRowID: Int64
    var pendingRowIDs: [Int64]
    var finalizedDaily: DailyUsageTable
    var daily: DailyUsageTable
    var timeZoneID: String
    var fileSignature: SQLiteFileSignature?
    var hosted: [T3CachedHostedAgent]?
}

private struct T3CachedDaily {
    var count: Int
    var totalTurnCount: Int?
    var maxWatermark: String
    var completedCount: Int
    var finalizedUpToRowID: Int64
    var pendingRowIDs: [Int64]
    var finalizedDaily: DailyUsageTable
    var pendingDaily: DailyUsageTable
    var daily: DailyUsageTable
    var finalizedProjectUsage: ProjectUsageSummary = .init()
    var pendingProjectUsage: ProjectUsageSummary = .init()
    var projectUsage: ProjectUsageSummary = .init()
    var timeZoneID: String
    var fileSignature: SQLiteFileSignature?
    var hosted: [T3CachedHostedAgent]?
}

private struct T3HostedSession {
    let provider: String
    let model: String?
    let updated: Date
}

private struct T3DailyWatermark {
    var count: Int = 0
    var totalTurnCount: Int?
    var maxWatermark: String = ""
    var maxRowID: Int64 = 0
    var completedCount: Int = 0
    var supportsRowID: Bool = true
}

private struct T3DailyQueryPlan {
    let sql: String
    let bind: ((OpaquePointer) -> Void)?
    let finalizedDaily: DailyUsageTable
    let finalizedProjectUsage: ProjectUsageSummary
    let isIncremental: Bool
    let hadPendingRows: Bool
}

private struct T3DailyFoldAccumulator {
    var finalizedDaily: DailyUsageTable
    var pendingDaily: DailyUsageTable = [:]
    var fullDaily: DailyUsageTable = [:]
    var finalizedProjectUsage: ProjectUsageSummary
    var pendingProjectUsage = ProjectUsageSummary()
    var fullProjectUsage = ProjectUsageSummary()
    var nextPendingRowIDs = Set<Int64>()
    var finalizedDirty = false
    var foldedRowCount = 0
}

public final class T3Reader {
    public static let shared = T3Reader()
    public static let clientID = "t3"
    /// Activity within this window counts the host as "working now".
    public static let activeWindow: TimeInterval = 15 * 60

    /// ACP driver id → the client that actually runs the turns. Unknown
    /// drivers pass through with generic suffixes stripped.
    private static let providerMap: [String: String] = [
        "claudeAgent": "claude",
        "antigravity": "antigravity",
        // a second antigravity account/instance — same driver, its own name
        "antigravity_wisdom": "antigravity",
        "opencode": "opencode",
        "codebuddy-code": "codebuddy",
        "glm-acp-agent": "glm",
        "qwen-code": "qwen",
        "qoder": "qoder"
    ]
    private static let providerSuffixes = ["-acp", "-code", "-agent", "-cli"]

    /// Providers whose usage tokscale already counts from the agents' own
    /// logs (claude transcripts, opencode.db, codebuddy sessions); prefix
    /// match absorbs instance-qualified variants. Everything else merges.
    private static let tokscaleVisiblePrefixes = ["claudeagent", "opencode", "codebuddy"]

    private let queue = DispatchQueue(label: "zmeter.t3", qos: .utility)
    private let lock = NSLock()
    private let customDBURL: URL?
    private let cacheName: String?
    private let cacheDir: URL
    private var dailyCache: T3CachedDaily?
    private var cacheLoaded = false
    private var pendingLegacyRemoval = false

    private let dates = ReaderDateParsers()

    /// Test hooks for verifying idle skips, active-window expiration, and time zone invalidation.
    var nowProvider: () -> Date = Date.init
    var timeZoneProvider: () -> TimeZone = { Calendar.current.timeZone }
    private(set) var databaseOpenCount = 0
    private(set) var dailyRecomputeCount = 0
    private(set) var hostedFallbackQueryCount = 0

    public init(
        dbURL: URL? = nil,
        cacheName: String? = "t3-v2.json",
        cacheDir: URL = ReaderDiskCache.cacheDir
    ) {
        customDBURL = dbURL
        self.cacheName = cacheName
        self.cacheDir = cacheDir
    }

    private var dbURL: URL {
        customDBURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".t3/userdata/statev2.sqlite")
    }

    public func summary(completion: @escaping (T3Summary) -> Void) {
        queue.async {
            completion(self.summarySync())
        }
    }

    public func summarySync() -> T3Summary {
        lock.lock()
        defer { lock.unlock() }

        loadCacheIfNeeded()

        let path = dbURL.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else {
            clearCacheIfNeeded()
            return T3Summary()
        }

        let now = nowProvider()
        dates.syncTimeZone(timeZoneProvider())
        let currentSignature = ReadOnlySQLite.fileSignature(at: path)
        if let idleSummary = cachedSummaryIfIdle(signature: currentSignature, now: now) {
            return idleSummary
        }

        let previousDaily = dailyCache
        databaseOpenCount += 1
        let refreshed: (summary: T3Summary, finalizedChanged: Bool)? = try? ReadOnlySQLite.withDatabase(
            at: path,
            tempPrefix: "t3"
        ) { database in
            let hosted = try queryHosted(using: database)
            let dailyResult = try queryDaily(using: database)
            return (
                T3Summary(hosted: hosted, daily: dailyResult.daily, projectUsage: dailyResult.projectUsage),
                dailyResult.finalizedChanged
            )
        }

        guard let refreshed else {
            return T3Summary(
                hosted: [],
                daily: dailyCache?.daily ?? [:],
                projectUsage: dailyCache?.projectUsage ?? ProjectUsageSummary()
            )
        }

        commitSignature(
            currentSignature,
            hosted: refreshed.summary.hosted,
            previous: previousDaily,
            finalizedChanged: refreshed.finalizedChanged
        )
        return refreshed.summary
    }

    // MARK: - Working card

    /// Per provider+model pair: the newest session names the model and the
    /// freshest turn names the moment. A pair last touched outside the
    /// active window is a parked session, not a running model — yesterday's
    /// claude-haiku must not trail today's antigravity on the card.
    private func queryHosted(using database: ReadOnlySQLite) throws -> [HostedAgent] {
        let now = nowProvider()
        // Subtract a 1-second buffer because fractional-second ISO-8601 strings
        // (".998Z") sort before whole-second strings ("Z") in ASCII.
        let cutoff = dates.iso8601String(from: now.addingTimeInterval(-(Self.activeWindow + 1)))
        var sessions = try queryRecentSessions(cutoff: cutoff, using: database)
        let turns = try queryActiveTurns(cutoff: cutoff, using: database)

        // If a provider has an active turn whose session's updated_at froze
        // outside the active window, fetch its newest session to resolve the model.
        let recentProviders = Set(sessions.map(\.provider))
        let missingProviders = turns.keys.filter { !recentProviders.contains($0) }.sorted()
        if !missingProviders.isEmpty {
            try sessions.append(contentsOf: fetchLatestSessions(for: missingProviders, using: database))
        }

        return resolveHostedAgents(sessions: sessions, turns: turns, now: now)
    }

    private func agentID(for provider: String) -> String {
        if let mapped = Self.providerMap[provider] { return mapped }
        var id = provider.lowercased()
        for suffix in Self.providerSuffixes where id.hasSuffix(suffix) {
            id.removeLast(suffix.count)
        }
        return id
    }

    // MARK: - Token merge

    private static let maxPendingBindParams = 500

    /// SQL predicate mirroring `tokscaleVisiblePrefixes` so excluded providers
    /// neither invalidate `dailyCache` nor pay `json_extract` per row.
    private static let includedProviderSQL: String = {
        guard !tokscaleVisiblePrefixes.isEmpty else { return "1 = 1" }
        return tokscaleVisiblePrefixes
            .map { prefix in
                let escaped = prefix
                    .replacingOccurrences(of: "'", with: "''")
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "%", with: "\\%")
                    .replacingOccurrences(of: "_", with: "\\_")
                return "LOWER(pth.provider) NOT LIKE '\(escaped)%' ESCAPE '\\'"
            }
            .joined(separator: " AND ")
    }()

    /// Turns carry `turnTokenUsage`; the turn's model comes from the session
    /// its thread belongs to (a mid-session switch attributes later turns to
    /// the session's current model — turn rows don't name one).
    private static func turnSelectSQL(includeRowID: Bool, rowFilter: String? = nil) -> String {
        let rowIDExpr = includeRowID ? "t.rowid" : "0"
        let extraWhere = rowFilter.map { " AND (\($0))" } ?? ""
        return """
        SELECT \(rowIDExpr),
               t.completed_at,
               pth.provider,
               json_extract(ps.payload_json, '$.model'),
               t.started_at,
               json_extract(t.payload_json, '$.turnTokenUsage.inputTokens'),
               json_extract(t.payload_json, '$.turnTokenUsage.outputTokens'),
               json_extract(t.payload_json, '$.turnTokenUsage.cachedInputTokens'),
               json_extract(t.payload_json, '$.turnTokenUsage.cacheCreationTokens'),
               json_extract(t.payload_json, '$.turnTokenUsage.reasoningTokens'),
               COALESCE(
                   json_extract(t.payload_json, '$.cwd'),
                   json_extract(t.payload_json, '$.workingDirectory'),
                   json_extract(ps.payload_json, '$.cwd'),
                   json_extract(ps.payload_json, '$.workingDirectory')
               )
        FROM orchestration_v2_projection_provider_turns t
        JOIN orchestration_v2_projection_provider_threads pth
          ON t.provider_thread_id = pth.provider_thread_id
        LEFT JOIN orchestration_v2_projection_provider_sessions ps
          ON pth.provider_session_id = ps.provider_session_id
        WHERE (\(includedProviderSQL))\(extraWhere)
        """
    }

    private struct T3DailyQueryResult {
        let daily: DailyUsageTable
        let projectUsage: ProjectUsageSummary
        let finalizedChanged: Bool
    }

    /// Watermarked & incremental: idle databases skip row scans entirely, and
    /// active refreshes seek only new or previously pending `rowid`s.
    private func queryDaily(
        using database: ReadOnlySQLite
    ) throws -> T3DailyQueryResult {
        let watermark = try queryDailyWatermark(using: database)
        let timeZoneID = dates.timeZoneIdentifier
        if let cached = dailyCache, isDailyCacheFresh(cached, watermark: watermark, timeZoneID: timeZoneID) {
            return T3DailyQueryResult(
                daily: cached.daily,
                projectUsage: cached.projectUsage,
                finalizedChanged: false
            )
        }

        let plan = prepareDailyQuery(watermark: watermark, timeZoneID: timeZoneID)
        var accumulator = T3DailyFoldAccumulator(
            finalizedDaily: plan.finalizedDaily,
            finalizedProjectUsage: plan.finalizedProjectUsage
        )
        try database.query(
            plan.sql,
            bind: plan.bind,
            row: { stmt in
                foldTurnRow(stmt, supportsRowID: watermark.supportsRowID, into: &accumulator)
            }
        )

        if !plan.isIncremental || accumulator.foldedRowCount > 0 || plan.hadPendingRows {
            dailyRecomputeCount += 1
        }

        let updated = buildCachedDaily(watermark: watermark, timeZoneID: timeZoneID, accumulator: accumulator)
        dailyCache = updated
        let finalizedChanged = !plan.isIncremental || accumulator.finalizedDirty
        return T3DailyQueryResult(
            daily: updated.daily,
            projectUsage: updated.projectUsage,
            finalizedChanged: finalizedChanged
        )
    }

    private static func isTokscaleVisible(_ provider: String) -> Bool {
        let id = provider.lowercased()
        return Self.tokscaleVisiblePrefixes.contains { id.hasPrefix($0) }
    }

    /// T3 stamps are UTC ISO strings with fractional seconds ("…T12:19:50.998Z").
    private func date(_ stmt: OpaquePointer, _ index: Int32) -> Date? {
        guard let stamp = ReadOnlySQLite.text(stmt, index) else { return nil }
        return dates.parseISO8601(stamp)
    }
}

private extension T3Reader {
    static func mergedDaily(
        finalized: DailyUsageTable,
        pending: DailyUsageTable
    ) -> DailyUsageTable {
        var merged = finalized
        DayModelUsage.merge(pending, into: &merged)
        return merged
    }

    static func subtractTable(
        _ subtrahend: DailyUsageTable,
        from minuend: DailyUsageTable
    ) -> DailyUsageTable {
        var result: DailyUsageTable = [:]
        for (day, models) in minuend {
            var dayResult: [String: DayModelUsage] = [:]
            for (model, usage) in models {
                var remaining = usage
                if let sub = subtrahend[day]?[model] {
                    remaining.subtract(sub)
                }
                if remaining.messages > 0 || remaining.tokens > 0 {
                    dayResult[model] = remaining
                }
            }
            if !dayResult.isEmpty {
                result[day] = dayResult
            }
        }
        return result
    }

    func loadCacheIfNeeded() {
        guard !cacheLoaded else { return }
        cacheLoaded = true
        guard let cacheName else { return }

        let loaded = ReaderDiskCache.loadPartitioned(
            coldType: T3ColdDaily.self,
            hotType: T3HotDaily.self,
            name: cacheName,
            in: cacheDir
        )
        if loaded.hasPartitionedFiles {
            guard let cold = loaded.cold, let hot = loaded.hot else { return }
            let finalizedProject = ProjectUsageSummary(
                identities: cold.projectIdentities ?? [:],
                daily: cold.finalizedProjectDaily ?? [:]
            )
            let pendingProject = ProjectUsageSummary(
                identities: hot.pendingProjectIdentities ?? [:],
                daily: hot.pendingProjectDaily ?? [:]
            )
            dailyCache = T3CachedDaily(
                count: hot.count,
                totalTurnCount: hot.totalTurnCount,
                maxWatermark: hot.maxWatermark,
                completedCount: hot.completedCount,
                finalizedUpToRowID: hot.finalizedUpToRowID,
                pendingRowIDs: hot.pendingRowIDs,
                finalizedDaily: cold.finalizedDaily,
                pendingDaily: hot.pendingDaily,
                daily: Self.mergedDaily(finalized: cold.finalizedDaily, pending: hot.pendingDaily),
                finalizedProjectUsage: finalizedProject,
                pendingProjectUsage: pendingProject,
                projectUsage: finalizedProject.merging(pendingProject),
                timeZoneID: hot.timeZoneID,
                fileSignature: hot.fileSignature,
                hosted: hot.hosted
            )
            return
        }

        loadLegacyCache(name: cacheName)
    }

    func loadLegacyCache(name cacheName: String) {
        guard let legacy = ReaderDiskCache.load(T3LegacyCachedDaily.self, name: cacheName, in: cacheDir) else {
            return
        }
        let finalized: DailyUsageTable
        let pending: DailyUsageTable
        if legacy.finalizedUpToRowID == 0, legacy.finalizedDaily.isEmpty, !legacy.daily.isEmpty {
            finalized = legacy.daily
            pending = [:]
        } else {
            finalized = legacy.finalizedDaily
            pending = Self.subtractTable(legacy.finalizedDaily, from: legacy.daily)
        }
        dailyCache = T3CachedDaily(
            count: legacy.count,
            totalTurnCount: nil,
            maxWatermark: legacy.maxWatermark,
            completedCount: legacy.completedCount,
            finalizedUpToRowID: legacy.finalizedUpToRowID,
            pendingRowIDs: legacy.pendingRowIDs,
            finalizedDaily: finalized,
            pendingDaily: pending,
            daily: Self.mergedDaily(finalized: finalized, pending: pending),
            timeZoneID: legacy.timeZoneID,
            fileSignature: legacy.fileSignature,
            hosted: legacy.hosted
        )
        pendingLegacyRemoval = true
    }

    func clearCacheIfNeeded() {
        guard dailyCache != nil || pendingLegacyRemoval else { return }
        dailyCache = nil
        pendingLegacyRemoval = false
        if let cacheName {
            ReaderDiskCache.removePartitioned(name: cacheName, in: cacheDir)
        }
    }

    func persistDailyCache(_ cached: T3CachedDaily, writeCold: Bool, name: String) {
        let coldPayload: T3ColdDaily? = writeCold
            ? T3ColdDaily(
                finalizedDaily: cached.finalizedDaily,
                finalizedProjectDaily: cached.finalizedProjectUsage.isEmpty
                    ? nil
                    : cached.finalizedProjectUsage.daily,
                projectIdentities: cached.finalizedProjectUsage.identities.isEmpty
                    ? nil
                    : cached.finalizedProjectUsage.identities
            )
            : nil
        let hotPayload = T3HotDaily(
            count: cached.count,
            totalTurnCount: cached.totalTurnCount,
            maxWatermark: cached.maxWatermark,
            completedCount: cached.completedCount,
            finalizedUpToRowID: cached.finalizedUpToRowID,
            pendingRowIDs: cached.pendingRowIDs,
            pendingDaily: cached.pendingDaily,
            pendingProjectDaily: cached.pendingProjectUsage.isEmpty ? nil : cached.pendingProjectUsage.daily,
            pendingProjectIdentities: cached.pendingProjectUsage.identities.isEmpty
                ? nil
                : cached.pendingProjectUsage.identities,
            timeZoneID: cached.timeZoneID,
            fileSignature: cached.fileSignature,
            hosted: cached.hosted
        )
        let result = ReaderDiskCache.savePartitioned(
            cold: coldPayload,
            hot: hotPayload,
            name: name,
            in: cacheDir,
            removeLegacyIfMigrated: pendingLegacyRemoval
        )
        if pendingLegacyRemoval, result.coldSaved, result.hotSaved {
            pendingLegacyRemoval = false
        }
    }

    func cachedSummaryIfIdle(signature: SQLiteFileSignature?, now: Date) -> T3Summary? {
        guard let signature,
              let cached = dailyCache,
              cached.fileSignature == signature,
              cached.timeZoneID == dates.timeZoneIdentifier,
              let cachedHosted = cached.hosted else { return nil }
        if pendingLegacyRemoval, let cacheName {
            persistDailyCache(cached, writeCold: true, name: cacheName)
        }
        return T3Summary(
            hosted: Self.filterHosted(cachedHosted, now: now),
            daily: cached.daily,
            projectUsage: cached.projectUsage
        )
    }

    func queryRecentSessions(cutoff: String, using database: ReadOnlySQLite) throws -> [T3HostedSession] {
        var sessions: [T3HostedSession] = []
        try database.query(
            """
            SELECT provider, updated_at, json_extract(payload_json, '$.model')
            FROM orchestration_v2_projection_provider_sessions
            WHERE updated_at >= ?1
            """,
            bind: { stmt in
                sqlite3_bind_text(stmt, 1, cutoff, -1, ReadOnlySQLite.transient)
            },
            row: { stmt in
                guard let provider = ReadOnlySQLite.text(stmt, 0),
                      let updated = date(stmt, 1) else { return }
                sessions.append(T3HostedSession(
                    provider: provider,
                    model: ReadOnlySQLite.text(stmt, 2),
                    updated: updated
                ))
            }
        )
        return sessions
    }

    func queryActiveTurns(cutoff: String, using database: ReadOnlySQLite) throws -> [String: Date] {
        var turns: [String: Date] = [:]
        try database.query(
            """
            SELECT pth.provider, MAX(t.completed_at), MAX(t.started_at)
            FROM orchestration_v2_projection_provider_turns t
            JOIN orchestration_v2_projection_provider_threads pth
              ON t.provider_thread_id = pth.provider_thread_id
            WHERE t.completed_at >= ?1 OR t.started_at >= ?1
            GROUP BY pth.provider
            """,
            bind: { stmt in
                sqlite3_bind_text(stmt, 1, cutoff, -1, ReadOnlySQLite.transient)
            },
            row: { stmt in
                guard let provider = ReadOnlySQLite.text(stmt, 0) else { return }
                let latest = [date(stmt, 1), date(stmt, 2)].compactMap { $0 }.max()
                if let latest { turns[provider] = latest }
            }
        )
        return turns
    }

    func fetchLatestSessions(for providers: [String], using database: ReadOnlySQLite) throws -> [T3HostedSession] {
        var sessions: [T3HostedSession] = []
        var offset = 0
        while offset < providers.count {
            let end = min(offset + Self.maxPendingBindParams, providers.count)
            let chunk = Array(providers[offset ..< end])
            offset = end
            let placeholders = (1 ... chunk.count).map { "?\($0)" }.joined(separator: ", ")
            hostedFallbackQueryCount += 1
            try database.query(
                """
                SELECT provider, MAX(updated_at), json_extract(payload_json, '$.model')
                FROM orchestration_v2_projection_provider_sessions
                WHERE provider IN (\(placeholders))
                GROUP BY provider
                """,
                bind: { stmt in
                    for (index, provider) in chunk.enumerated() {
                        sqlite3_bind_text(stmt, Int32(index + 1), provider, -1, ReadOnlySQLite.transient)
                    }
                },
                row: { stmt in
                    guard let provider = ReadOnlySQLite.text(stmt, 0),
                          let updated = date(stmt, 1) else { return }
                    sessions.append(T3HostedSession(
                        provider: provider,
                        model: ReadOnlySQLite.text(stmt, 2),
                        updated: updated
                    ))
                }
            )
        }
        return sessions
    }

    func resolveHostedAgents(
        sessions: [T3HostedSession],
        turns: [String: Date],
        now: Date
    ) -> [HostedAgent] {
        // newest session per provider+model pair
        var pairs: [String: T3HostedSession] = [:]
        for session in sessions {
            let key = session.provider + "\u{0}" + (session.model ?? "")
            if let known = pairs[key], known.updated >= session.updated { continue }
            pairs[key] = session
        }
        // per provider, the pair a running turn would be executing on
        var newestPair: [String: String] = [:]
        for (key, pair) in pairs {
            if let current = newestPair[pair.provider],
               let currentPair = pairs[current],
               currentPair.updated >= pair.updated { continue }
            newestPair[pair.provider] = key
        }

        var hosted: [HostedAgent] = []
        for (key, pair) in pairs {
            var last = pair.updated
            // the newest pair rides its provider's freshest turn, since the
            // session's updated_at freezes while turns keep running
            if newestPair[pair.provider] == key, let turn = turns[pair.provider], turn > last {
                last = turn
            }
            guard now.timeIntervalSince(last) < Self.activeWindow else { continue }
            hosted.append(HostedAgent(
                agentID: agentID(for: pair.provider),
                model: pair.model,
                lastActivity: last
            ))
        }
        return hosted.sorted { $0.lastActivity > $1.lastActivity }
    }

    func queryDailyWatermark(using database: ReadOnlySQLite) throws -> T3DailyWatermark {
        var watermark = T3DailyWatermark()
        do {
            try database.query("""
            SELECT COUNT(*), COALESCE(MAX(rowid), 0)
            FROM orchestration_v2_projection_provider_turns
            """) { stmt in
                let totalCount = Int(sqlite3_column_int64(stmt, 0))
                watermark = T3DailyWatermark(
                    count: totalCount,
                    totalTurnCount: totalCount,
                    maxWatermark: "",
                    maxRowID: ReadOnlySQLite.int64(stmt, 1),
                    completedCount: 0,
                    supportsRowID: true
                )
            }
            return watermark
        } catch ReadOnlySQLite.SQLiteError.prepareFailed {
            // Fall back for WITHOUT ROWID tables where `t.rowid` is unavailable.
            try database.query("""
            SELECT COUNT(*),
                   COALESCE(MAX(COALESCE(NULLIF(t.completed_at, ''), t.started_at)), ''),
                   COUNT(NULLIF(t.completed_at, ''))
            FROM orchestration_v2_projection_provider_turns t
            JOIN orchestration_v2_projection_provider_threads pth
              ON t.provider_thread_id = pth.provider_thread_id
            WHERE \(Self.includedProviderSQL)
            """) { stmt in
                watermark = T3DailyWatermark(
                    count: Int(sqlite3_column_int64(stmt, 0)),
                    totalTurnCount: nil,
                    maxWatermark: ReadOnlySQLite.text(stmt, 1) ?? "",
                    maxRowID: 0,
                    completedCount: Int(sqlite3_column_int64(stmt, 2)),
                    supportsRowID: false
                )
            }
            return watermark
        }
    }

    func isDailyCacheFresh(
        _ cached: T3CachedDaily,
        watermark: T3DailyWatermark,
        timeZoneID: String
    ) -> Bool {
        guard cached.timeZoneID == timeZoneID else { return false }
        if watermark.supportsRowID {
            return cached.totalTurnCount == watermark.totalTurnCount
                && cached.finalizedUpToRowID == watermark.maxRowID
                && cached.pendingRowIDs.isEmpty
        }
        return cached.count == watermark.count
            && cached.maxWatermark == watermark.maxWatermark
            && cached.completedCount == watermark.completedCount
    }

    func canIncrementalDaily(
        _ cached: T3CachedDaily,
        watermark: T3DailyWatermark,
        timeZoneID: String
    ) -> Bool {
        guard watermark.supportsRowID,
              cached.timeZoneID == timeZoneID,
              let cachedTotal = cached.totalTurnCount,
              let watermarkTotal = watermark.totalTurnCount else { return false }
        let withinBounds = watermarkTotal >= cachedTotal
            && watermark.maxRowID >= cached.finalizedUpToRowID
            && cached.pendingRowIDs.count <= Self.maxPendingBindParams
        guard withinBounds else { return false }
        let hasBaseline = cached.finalizedUpToRowID > 0 || cachedTotal == 0
        let hasDelta = watermark.maxRowID > cached.finalizedUpToRowID || !cached.pendingRowIDs.isEmpty
        return hasBaseline && hasDelta
    }

    func prepareDailyQuery(watermark: T3DailyWatermark, timeZoneID: String) -> T3DailyQueryPlan {
        if let cached = dailyCache, canIncrementalDaily(cached, watermark: watermark, timeZoneID: timeZoneID) {
            let pendingIDs = cached.pendingRowIDs
            let rowFilter: String
            if pendingIDs.isEmpty {
                rowFilter = "t.rowid > ?1"
            } else {
                let placeholders = (0 ..< pendingIDs.count).map { "?\($0 + 2)" }.joined(separator: ", ")
                rowFilter = "t.rowid > ?1 OR t.rowid IN (\(placeholders))"
            }
            let lastRowID = cached.finalizedUpToRowID
            return T3DailyQueryPlan(
                sql: Self.turnSelectSQL(includeRowID: true, rowFilter: rowFilter),
                bind: { stmt in
                    sqlite3_bind_int64(stmt, 1, lastRowID)
                    for (index, rowID) in pendingIDs.enumerated() {
                        sqlite3_bind_int64(stmt, Int32(index + 2), rowID)
                    }
                },
                finalizedDaily: cached.finalizedDaily,
                finalizedProjectUsage: cached.finalizedProjectUsage,
                isIncremental: true,
                hadPendingRows: !pendingIDs.isEmpty
            )
        }
        return T3DailyQueryPlan(
            sql: Self.turnSelectSQL(includeRowID: watermark.supportsRowID),
            bind: nil,
            finalizedDaily: [:],
            finalizedProjectUsage: ProjectUsageSummary(),
            isIncremental: false,
            hadPendingRows: false
        )
    }

    func foldTurnRow(
        _ stmt: OpaquePointer,
        supportsRowID: Bool,
        into accumulator: inout T3DailyFoldAccumulator
    ) {
        guard let provider = ReadOnlySQLite.text(stmt, 2),
              !Self.isTokscaleVisible(provider) else { return }
        accumulator.foldedRowCount += 1
        let rowID = ReadOnlySQLite.int64(stmt, 0)
        let completedAt = ReadOnlySQLite.text(stmt, 1)
        let isCompleted = completedAt.map { !$0.isEmpty } ?? false
        if supportsRowID, !isCompleted {
            accumulator.nextPendingRowIDs.insert(rowID)
        }
        guard let date = date(stmt, 4) else { return }
        // inputTokens is the gross input (cache hits included); the
        // cache share moves to cacheRead like every other client's
        let gross = SafeNumerics.clampNonNegative(ReadOnlySQLite.int(stmt, 5))
        let cachedTokens = SafeNumerics.clampNonNegative(ReadOnlySQLite.int(stmt, 7))
        let usage = DayModelUsage(
            messages: 1,
            input: gross.subtractingClampedToZero(cachedTokens),
            output: SafeNumerics.clampNonNegative(ReadOnlySQLite.int(stmt, 6)),
            cacheRead: cachedTokens,
            cacheWrite: SafeNumerics.clampNonNegative(ReadOnlySQLite.int(stmt, 8)),
            reasoning: SafeNumerics.clampNonNegative(ReadOnlySQLite.int(stmt, 9))
        )
        let context = TurnFoldContext(
            day: dates.dayKey(for: date),
            model: (ReadOnlySQLite.text(stmt, 3)?.lowercased()) ?? "unknown",
            projectIdentity: ProjectPathSanitizer.sanitize(ReadOnlySQLite.text(stmt, 10)),
            supportsRowID: supportsRowID,
            isCompleted: isCompleted
        )
        recordTurnUsage(usage, context: context, into: &accumulator)
    }

    struct TurnFoldContext {
        let day: String
        let model: String
        let projectIdentity: ProjectIdentity?
        let supportsRowID: Bool
        let isCompleted: Bool
    }

    func recordTurnUsage(
        _ usage: DayModelUsage,
        context: TurnFoldContext,
        into accumulator: inout T3DailyFoldAccumulator
    ) {
        let day = context.day
        let model = context.model
        let projectIdentity = context.projectIdentity
        let projectUsage = ProjectDayUsage(
            input: usage.input,
            output: usage.output,
            cacheRead: usage.cacheRead,
            cacheWrite: usage.cacheWrite,
            reasoning: usage.reasoning
        )
        if context.supportsRowID {
            if context.isCompleted {
                accumulator.finalizedDaily[day, default: [:]][model, default: DayModelUsage()].add(usage)
                if let projectIdentity {
                    accumulator.finalizedProjectUsage.record(
                        identity: projectIdentity,
                        date: day,
                        client: Self.clientID,
                        model: model,
                        usage: projectUsage
                    )
                }
                accumulator.finalizedDirty = true
            } else {
                accumulator.pendingDaily[day, default: [:]][model, default: DayModelUsage()].add(usage)
                if let projectIdentity {
                    accumulator.pendingProjectUsage.record(
                        identity: projectIdentity,
                        date: day,
                        client: Self.clientID,
                        model: model,
                        usage: projectUsage
                    )
                }
            }
        } else {
            accumulator.fullDaily[day, default: [:]][model, default: DayModelUsage()].add(usage)
            if let projectIdentity {
                accumulator.fullProjectUsage.record(
                    identity: projectIdentity,
                    date: day,
                    client: Self.clientID,
                    model: model,
                    usage: projectUsage
                )
            }
        }
    }

    func buildCachedDaily(
        watermark: T3DailyWatermark,
        timeZoneID: String,
        accumulator: T3DailyFoldAccumulator
    ) -> T3CachedDaily {
        if watermark.supportsRowID {
            let merged = Self.mergedDaily(finalized: accumulator.finalizedDaily, pending: accumulator.pendingDaily)
            let mergedProjects = accumulator.finalizedProjectUsage.merging(accumulator.pendingProjectUsage)
            return T3CachedDaily(
                count: watermark.count,
                totalTurnCount: watermark.totalTurnCount,
                maxWatermark: watermark.maxWatermark,
                completedCount: watermark.completedCount,
                finalizedUpToRowID: watermark.maxRowID,
                pendingRowIDs: accumulator.nextPendingRowIDs.sorted(),
                finalizedDaily: accumulator.finalizedDaily,
                pendingDaily: accumulator.pendingDaily,
                daily: merged,
                finalizedProjectUsage: accumulator.finalizedProjectUsage,
                pendingProjectUsage: accumulator.pendingProjectUsage,
                projectUsage: mergedProjects,
                timeZoneID: timeZoneID
            )
        }
        return T3CachedDaily(
            count: watermark.count,
            totalTurnCount: nil,
            maxWatermark: watermark.maxWatermark,
            completedCount: watermark.completedCount,
            finalizedUpToRowID: 0,
            pendingRowIDs: [],
            finalizedDaily: accumulator.fullDaily,
            pendingDaily: [:],
            daily: accumulator.fullDaily,
            finalizedProjectUsage: accumulator.fullProjectUsage,
            pendingProjectUsage: ProjectUsageSummary(),
            projectUsage: accumulator.fullProjectUsage,
            timeZoneID: timeZoneID
        )
    }

    func shouldPersistCache(previous: T3CachedDaily?, updated: T3CachedDaily) -> Bool {
        guard let previous else { return true }
        return updated.count != previous.count
            || updated.totalTurnCount != previous.totalTurnCount
            || updated.maxWatermark != previous.maxWatermark
            || updated.completedCount != previous.completedCount
            || updated.finalizedUpToRowID != previous.finalizedUpToRowID
            || updated.pendingRowIDs != previous.pendingRowIDs
            || updated.pendingDaily != previous.pendingDaily
            || updated.timeZoneID != previous.timeZoneID
            || updated.fileSignature != previous.fileSignature
            || updated.hosted != previous.hosted
    }

    func commitSignature(
        _ signature: SQLiteFileSignature?,
        hosted: [HostedAgent],
        previous: T3CachedDaily?,
        finalizedChanged: Bool
    ) {
        guard var updated = dailyCache else { return }
        updated.fileSignature = signature
        updated.hosted = hosted.map(T3CachedHostedAgent.init)
        dailyCache = updated
        let writeCold = pendingLegacyRemoval
            || previous == nil
            || finalizedChanged
            || previous?.timeZoneID != updated.timeZoneID
        if writeCold || shouldPersistCache(previous: previous, updated: updated), let cacheName {
            persistDailyCache(updated, writeCold: writeCold, name: cacheName)
        }
    }

    static func filterHosted(_ cached: [T3CachedHostedAgent], now: Date) -> [HostedAgent] {
        cached.compactMap { entry in
            let last = Date(timeIntervalSince1970: entry.lastActivity)
            guard now.timeIntervalSince(last) < activeWindow else { return nil }
            return HostedAgent(agentID: entry.agentID, model: entry.model, lastActivity: last)
        }
        .sorted { $0.lastActivity > $1.lastActivity }
    }
}
