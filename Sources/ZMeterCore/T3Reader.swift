import Foundation
import SQLite3

/// One agent running inside a host tool (T3 Code, OpenChamber).
public struct HostedAgent: Sendable {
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
public struct T3Summary: Sendable {
    public var hosted: [HostedAgent] = []
    /// day key → model id → usage for the merge providers only
    public var daily: DailyUsageTable = [:]
    public var lastActivity: Date? { hosted.map(\.lastActivity).max() }
}

public final class T3Reader {
    public static let shared = T3Reader()
    public static let clientID = "t3"
    /// Activity within this window counts the host as "working now".
    public static let activeWindow: TimeInterval = 15 * 60

    private struct ColdDaily: Codable, Equatable {
        var finalizedDaily: DailyUsageTable
    }

    private struct HotDaily: Codable, Equatable {
        var count: Int
        var maxWatermark: String
        var completedCount: Int
        var finalizedUpToRowID: Int64
        var pendingRowIDs: [Int64]
        var pendingDaily: DailyUsageTable
        var timeZoneID: String
    }

    private struct LegacyCachedDaily: Decodable {
        var count: Int
        var maxWatermark: String
        var completedCount: Int
        var finalizedUpToRowID: Int64
        var pendingRowIDs: [Int64]
        var finalizedDaily: DailyUsageTable
        var daily: DailyUsageTable
        var timeZoneID: String
    }

    private struct CachedDaily {
        var count: Int
        var maxWatermark: String
        var completedCount: Int
        var finalizedUpToRowID: Int64
        var pendingRowIDs: [Int64]
        var finalizedDaily: DailyUsageTable
        var pendingDaily: DailyUsageTable
        var daily: DailyUsageTable
        var timeZoneID: String
    }

    private struct DailyWatermark {
        var count: Int = 0
        var maxWatermark: String = ""
        var maxRowID: Int64 = 0
        var completedCount: Int = 0
        var supportsRowID: Bool = true
    }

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
    private let customDBURL: URL?
    private let cacheName: String?
    private let cacheDir: URL
    private var dailyCache: CachedDaily?
    private var cacheLoaded = false
    private var pendingLegacyRemoval = false

    private let dates = ReaderDateParsers()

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
        loadCacheIfNeeded()

        let path = dbURL.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else {
            if dailyCache != nil || pendingLegacyRemoval {
                dailyCache = nil
                pendingLegacyRemoval = false
                if let cacheName {
                    ReaderDiskCache.removePartitioned(name: cacheName, in: cacheDir)
                }
            }
            return T3Summary()
        }

        dates.syncTimeZone(Calendar.current.timeZone)
        return (try? ReadOnlySQLite.withDatabase(at: path, tempPrefix: "t3") { db in
            let hosted = try queryHosted(using: db)
            let daily = try queryDaily(using: db)
            return T3Summary(hosted: hosted, daily: daily)
        }) ?? T3Summary(hosted: [], daily: dailyCache?.daily ?? [:])
    }

    // MARK: - Working card

    /// Per provider+model pair: the newest session names the model and the
    /// freshest turn names the moment. A pair last touched outside the
    /// active window is a parked session, not a running model — yesterday's
    /// claude-haiku must not trail today's antigravity on the card.
    private func queryHosted(using db: ReadOnlySQLite) throws -> [HostedAgent] {
        let now = Date()
        // Subtract a 1-second buffer because fractional-second ISO-8601 strings
        // (".998Z") sort before whole-second strings ("Z") in ASCII.
        let cutoff = dates.iso8601String(from: now.addingTimeInterval(-(Self.activeWindow + 1)))
        var sessions: [(provider: String, model: String?, updated: Date)] = []
        try db.query("""
        SELECT provider, updated_at, json_extract(payload_json, '$.model')
        FROM orchestration_v2_projection_provider_sessions
        WHERE updated_at >= ?1
        """, bind: { stmt in
            sqlite3_bind_text(stmt, 1, cutoff, -1, ReadOnlySQLite.transient)
        }) { stmt in
            guard let provider = ReadOnlySQLite.text(stmt, 0),
                  let updated = date(stmt, 1) else { return }
            sessions.append((provider, ReadOnlySQLite.text(stmt, 2), updated))
        }

        var turns: [String: Date] = [:]
        try db.query("""
        SELECT pth.provider, MAX(t.completed_at), MAX(t.started_at)
        FROM orchestration_v2_projection_provider_turns t
        JOIN orchestration_v2_projection_provider_threads pth
          ON t.provider_thread_id = pth.provider_thread_id
        WHERE t.completed_at >= ?1 OR t.started_at >= ?1
        GROUP BY pth.provider
        """, bind: { stmt in
            sqlite3_bind_text(stmt, 1, cutoff, -1, ReadOnlySQLite.transient)
        }) { stmt in
            guard let provider = ReadOnlySQLite.text(stmt, 0) else { return }
            let latest = [date(stmt, 1), date(stmt, 2)].compactMap { $0 }.max()
            if let latest { turns[provider] = latest }
        }

        // If a provider has an active turn whose session's updated_at froze
        // outside the active window, fetch its newest session to resolve the model.
        let recentProviders = Set(sessions.map(\.provider))
        for provider in turns.keys where !recentProviders.contains(provider) {
            try db.query("""
            SELECT updated_at, json_extract(payload_json, '$.model')
            FROM orchestration_v2_projection_provider_sessions
            WHERE provider = ?1
            ORDER BY updated_at DESC
            LIMIT 1
            """, bind: { stmt in
                sqlite3_bind_text(stmt, 1, provider, -1, ReadOnlySQLite.transient)
            }) { stmt in
                guard let updated = date(stmt, 0) else { return }
                sessions.append((provider, ReadOnlySQLite.text(stmt, 1), updated))
            }
        }

        // newest session per provider+model pair
        var pairs: [String: (provider: String, model: String?, updated: Date)] = [:]
        for session in sessions {
            let key = session.provider + "\u{0}" + (session.model ?? "")
            if let known = pairs[key], known.updated >= session.updated { continue }
            pairs[key] = (session.provider, session.model, session.updated)
        }
        // per provider, the pair a running turn would be executing on
        var newestPair: [String: String] = [:]
        for (key, pair) in pairs {
            if let current = newestPair[pair.provider],
               pairs[current]!.updated >= pair.updated { continue }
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
               json_extract(t.payload_json, '$.turnTokenUsage.reasoningTokens')
        FROM orchestration_v2_projection_provider_turns t
        JOIN orchestration_v2_projection_provider_threads pth
          ON t.provider_thread_id = pth.provider_thread_id
        LEFT JOIN orchestration_v2_projection_provider_sessions ps
          ON pth.provider_session_id = ps.provider_session_id
        WHERE (\(includedProviderSQL))\(extraWhere)
        """
    }

    private func queryDailyWatermark(using db: ReadOnlySQLite) throws -> DailyWatermark {
        var watermark = DailyWatermark()
        do {
            try db.query("""
            SELECT COUNT(*),
                   COALESCE(MAX(COALESCE(NULLIF(t.completed_at, ''), t.started_at)), ''),
                   COALESCE(MAX(t.rowid), 0),
                   COUNT(NULLIF(t.completed_at, ''))
            FROM orchestration_v2_projection_provider_turns t
            JOIN orchestration_v2_projection_provider_threads pth
              ON t.provider_thread_id = pth.provider_thread_id
            WHERE \(Self.includedProviderSQL)
            """) { stmt in
                watermark = DailyWatermark(
                    count: Int(sqlite3_column_int64(stmt, 0)),
                    maxWatermark: ReadOnlySQLite.text(stmt, 1) ?? "",
                    maxRowID: ReadOnlySQLite.int64(stmt, 2),
                    completedCount: Int(sqlite3_column_int64(stmt, 3)),
                    supportsRowID: true
                )
            }
            return watermark
        } catch ReadOnlySQLite.SQLiteError.prepareFailed {
            // Fall back for WITHOUT ROWID tables where `t.rowid` is unavailable.
            try db.query("""
            SELECT COUNT(*),
                   COALESCE(MAX(COALESCE(NULLIF(t.completed_at, ''), t.started_at)), ''),
                   COUNT(NULLIF(t.completed_at, ''))
            FROM orchestration_v2_projection_provider_turns t
            JOIN orchestration_v2_projection_provider_threads pth
              ON t.provider_thread_id = pth.provider_thread_id
            WHERE \(Self.includedProviderSQL)
            """) { stmt in
                watermark = DailyWatermark(
                    count: Int(sqlite3_column_int64(stmt, 0)),
                    maxWatermark: ReadOnlySQLite.text(stmt, 1) ?? "",
                    maxRowID: 0,
                    completedCount: Int(sqlite3_column_int64(stmt, 2)),
                    supportsRowID: false
                )
            }
            return watermark
        }
    }

    /// Watermarked & incremental: idle databases skip row scans entirely, and
    /// active refreshes seek only new or previously pending `rowid`s.
    private func queryDaily(using db: ReadOnlySQLite) throws -> DailyUsageTable {
        let watermark = try queryDailyWatermark(using: db)
        let timeZoneID = dates.timeZoneIdentifier
        if let cached = dailyCache,
           cached.timeZoneID == timeZoneID,
           cached.count == watermark.count,
           cached.maxWatermark == watermark.maxWatermark,
           cached.completedCount == watermark.completedCount,
           !watermark.supportsRowID || cached.finalizedUpToRowID == watermark.maxRowID
        {
            if pendingLegacyRemoval, let cacheName {
                persistDailyCache(cached, writeCold: true, name: cacheName)
            }
            return cached.daily
        }

        let canIncremental = if let cached = dailyCache,
                                watermark.supportsRowID,
                                cached.timeZoneID == timeZoneID,
                                watermark.count >= cached.count,
                                watermark.maxRowID >= cached.finalizedUpToRowID,
                                cached.pendingRowIDs.count <= Self.maxPendingBindParams,
                                cached.finalizedUpToRowID > 0 || cached.count == 0,
                                watermark.maxRowID > cached.finalizedUpToRowID || !cached.pendingRowIDs.isEmpty
        {
            true
        } else {
            false
        }

        let sql: String
        let bind: ((OpaquePointer) -> Void)?
        var finalizedDaily: DailyUsageTable

        if canIncremental, let cached = dailyCache {
            finalizedDaily = cached.finalizedDaily
            let pendingIDs = cached.pendingRowIDs
            let rowFilter: String
            if pendingIDs.isEmpty {
                rowFilter = "t.rowid > ?1"
            } else {
                let placeholders = (0 ..< pendingIDs.count).map { "?\($0 + 2)" }.joined(separator: ", ")
                rowFilter = "t.rowid > ?1 OR t.rowid IN (\(placeholders))"
            }
            sql = Self.turnSelectSQL(includeRowID: true, rowFilter: rowFilter)
            let lastRowID = cached.finalizedUpToRowID
            bind = { stmt in
                sqlite3_bind_int64(stmt, 1, lastRowID)
                for (index, rowID) in pendingIDs.enumerated() {
                    sqlite3_bind_int64(stmt, Int32(index + 2), rowID)
                }
            }
        } else {
            finalizedDaily = [:]
            sql = Self.turnSelectSQL(includeRowID: watermark.supportsRowID)
            bind = nil
        }

        var pendingDaily: DailyUsageTable = [:]
        var nextPendingRowIDs = Set<Int64>()
        var fullDaily: DailyUsageTable = [:]

        try db.query(sql, bind: bind) { stmt in
            guard let provider = ReadOnlySQLite.text(stmt, 2),
                  !Self.isTokscaleVisible(provider) else { return }
            let rowID = ReadOnlySQLite.int64(stmt, 0)
            let completedAt = ReadOnlySQLite.text(stmt, 1)
            let isCompleted = completedAt.map { !$0.isEmpty } ?? false
            if watermark.supportsRowID, !isCompleted {
                nextPendingRowIDs.insert(rowID)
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
            let day = dates.dayKey(for: date)
            let model = (ReadOnlySQLite.text(stmt, 3)?.lowercased()) ?? "unknown"
            if watermark.supportsRowID {
                if isCompleted {
                    finalizedDaily[day, default: [:]][model, default: DayModelUsage()].add(usage)
                } else {
                    pendingDaily[day, default: [:]][model, default: DayModelUsage()].add(usage)
                }
            } else {
                fullDaily[day, default: [:]][model, default: DayModelUsage()].add(usage)
            }
        }
        let updated: CachedDaily
        if watermark.supportsRowID {
            let merged = Self.mergedDaily(finalized: finalizedDaily, pending: pendingDaily)
            updated = CachedDaily(
                count: watermark.count,
                maxWatermark: watermark.maxWatermark,
                completedCount: watermark.completedCount,
                finalizedUpToRowID: watermark.maxRowID,
                pendingRowIDs: nextPendingRowIDs.sorted(),
                finalizedDaily: finalizedDaily,
                pendingDaily: pendingDaily,
                daily: merged,
                timeZoneID: timeZoneID
            )
        } else {
            updated = CachedDaily(
                count: watermark.count,
                maxWatermark: watermark.maxWatermark,
                completedCount: watermark.completedCount,
                finalizedUpToRowID: 0,
                pendingRowIDs: [],
                finalizedDaily: fullDaily,
                pendingDaily: [:],
                daily: fullDaily,
                timeZoneID: timeZoneID
            )
        }
        let writeCold = pendingLegacyRemoval
            || dailyCache == nil
            || dailyCache?.finalizedDaily != updated.finalizedDaily
            || dailyCache?.timeZoneID != updated.timeZoneID
        dailyCache = updated
        if let cacheName {
            persistDailyCache(updated, writeCold: writeCold, name: cacheName)
        }
        return updated.daily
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
            coldType: ColdDaily.self,
            hotType: HotDaily.self,
            name: cacheName,
            in: cacheDir
        )
        if loaded.hasPartitionedFiles {
            guard let cold = loaded.cold, let hot = loaded.hot else { return }
            let merged = Self.mergedDaily(finalized: cold.finalizedDaily, pending: hot.pendingDaily)
            dailyCache = CachedDaily(
                count: hot.count,
                maxWatermark: hot.maxWatermark,
                completedCount: hot.completedCount,
                finalizedUpToRowID: hot.finalizedUpToRowID,
                pendingRowIDs: hot.pendingRowIDs,
                finalizedDaily: cold.finalizedDaily,
                pendingDaily: hot.pendingDaily,
                daily: merged,
                timeZoneID: hot.timeZoneID
            )
            return
        }

        guard let legacy = ReaderDiskCache.load(LegacyCachedDaily.self, name: cacheName, in: cacheDir) else {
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
        let merged = Self.mergedDaily(finalized: finalized, pending: pending)
        dailyCache = CachedDaily(
            count: legacy.count,
            maxWatermark: legacy.maxWatermark,
            completedCount: legacy.completedCount,
            finalizedUpToRowID: legacy.finalizedUpToRowID,
            pendingRowIDs: legacy.pendingRowIDs,
            finalizedDaily: finalized,
            pendingDaily: pending,
            daily: merged,
            timeZoneID: legacy.timeZoneID
        )
        pendingLegacyRemoval = true
    }

    private func persistDailyCache(_ cached: CachedDaily, writeCold: Bool, name: String) {
        let coldPayload: ColdDaily? = writeCold ? ColdDaily(finalizedDaily: cached.finalizedDaily) : nil
        let hotPayload = HotDaily(
            count: cached.count,
            maxWatermark: cached.maxWatermark,
            completedCount: cached.completedCount,
            finalizedUpToRowID: cached.finalizedUpToRowID,
            pendingRowIDs: cached.pendingRowIDs,
            pendingDaily: cached.pendingDaily,
            timeZoneID: cached.timeZoneID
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
}
