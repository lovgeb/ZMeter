import Foundation
import SQLite3

/// One agent running inside a host tool (T3 Code, OpenChamber).
struct HostedAgent {
    let agentID: String
    /// model id the agent runs now, where the host knows one
    let model: String?
    let lastActivity: Date

    /// working-card line: "Antigravity · gemini-4-hydrogen" (agent ·
    /// model), or just the agent when the host doesn't know a model
    var label: String {
        let agent = AgentStyle.displayName(for: agentID)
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
struct T3Summary {
    var hosted: [HostedAgent] = []
    /// day key → model id → usage for the merge providers only
    var daily: [String: [String: DayModelUsage]] = [:]
    var lastActivity: Date? { hosted.map(\.lastActivity).max() }
}

final class T3Reader {
    static let shared = T3Reader()
    static let clientID = "t3"
    /// Activity within this window counts the host as "working now".
    static let activeWindow: TimeInterval = 15 * 60

    private struct CachedDaily: Codable {
        var count: Int
        var maxWatermark: String
        var daily: [String: [String: DayModelUsage]]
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
        "qoder": "qoder",
    ]
    private static let providerSuffixes = ["-acp", "-code", "-agent", "-cli"]

    /// Providers whose usage tokscale already counts from the agents' own
    /// logs (claude transcripts, opencode.db, codebuddy sessions); prefix
    /// match absorbs instance-qualified variants. Everything else merges.
    private static let tokscaleVisiblePrefixes = ["claudeagent", "opencode", "codebuddy"]

    private let queue = DispatchQueue(label: "zmeter.t3", qos: .utility)
    private let customDBURL: URL?
    private let cacheName: String?
    private var dailyCache: CachedDaily?
    private var cacheLoaded = false

    private let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private let isoWithFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter
    }()

    private let iso: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter
    }()

    init(dbURL: URL? = nil, cacheName: String? = "t3-v1.json") {
        self.customDBURL = dbURL
        self.cacheName = cacheName
    }

    private var dbURL: URL {
        customDBURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".t3/userdata/statev2.sqlite")
    }

    func summary(completion: @escaping (T3Summary) -> Void) {
        queue.async {
            completion(self.summarySync())
        }
    }

    func summarySync() -> T3Summary {
        if !cacheLoaded {
            cacheLoaded = true
            if let cacheName,
               let loaded = ReaderDiskCache.load(CachedDaily.self, name: cacheName) {
                dailyCache = loaded
            }
        }

        let path = dbURL.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else {
            if dailyCache != nil {
                dailyCache = nil
                if let cacheName {
                    try? FileManager.default.removeItem(
                        at: ReaderDiskCache.cacheDir.appending(component: cacheName)
                    )
                }
            }
            return T3Summary()
        }

        dayFormatter.timeZone = Calendar.current.timeZone
        return ReadOnlySQLite.withDatabase(at: path, tempPrefix: "t3") { db in
            guard let hosted = queryHosted(using: db) else { return nil }
            return T3Summary(hosted: hosted, daily: queryDaily(using: db))
        } ?? T3Summary()
    }

    // MARK: - Working card

    /// Per provider+model pair: the newest session names the model and the
    /// freshest turn names the moment. A pair last touched outside the
    /// active window is a parked session, not a running model — yesterday's
    /// claude-haiku must not trail today's antigravity on the card.
    private func queryHosted(using db: ReadOnlySQLite) -> [HostedAgent]? {
        var sessions: [(provider: String, model: String?, updated: Date)] = []
        let sessionsOK = db.query("""
            SELECT provider, updated_at, json_extract(payload_json, '$.model')
            FROM orchestration_v2_projection_provider_sessions
            """) { stmt in
                guard let provider = ReadOnlySQLite.text(stmt, 0),
                      let updated = date(stmt, 1) else { return }
                sessions.append((provider, ReadOnlySQLite.text(stmt, 2), updated))
            }
        guard sessionsOK else { return nil }

        var turns: [String: Date] = [:]
        let turnsOK = db.query("""
            SELECT pth.provider, MAX(t.completed_at), MAX(t.started_at)
            FROM orchestration_v2_projection_provider_turns t
            JOIN orchestration_v2_projection_provider_threads pth
              ON t.provider_thread_id = pth.provider_thread_id
            GROUP BY pth.provider
            """) { stmt in
                guard let provider = ReadOnlySQLite.text(stmt, 0) else { return }
                let latest = [date(stmt, 1), date(stmt, 2)].compactMap { $0 }.max()
                if let latest { turns[provider] = latest }
            }
        guard turnsOK else { return nil }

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

        let now = Date()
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

    /// Turns carry `turnTokenUsage`; the turn's model comes from the session
    /// its thread belongs to (a mid-session switch attributes later turns to
    /// the session's current model — turn rows don't name one).
    private static let turnSQL = """
        SELECT pth.provider,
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
        """

    /// Watermarked: idle databases cost one indexed aggregate per refresh.
    private func queryDaily(using db: ReadOnlySQLite) -> [String: [String: DayModelUsage]] {
        var watermark = (count: 0, maxWatermark: "")
        let countOK = db.query("""
            SELECT COUNT(*), COALESCE(MAX(COALESCE(completed_at, started_at)), '')
            FROM orchestration_v2_projection_provider_turns
            """) { stmt in
                watermark = (Int(sqlite3_column_int64(stmt, 0)), ReadOnlySQLite.text(stmt, 1) ?? "")
            }
        guard countOK else { return dailyCache?.daily ?? [:] }
        if let cached = dailyCache,
           cached.count == watermark.count, cached.maxWatermark == watermark.maxWatermark {
            return cached.daily
        }

        var daily: [String: [String: DayModelUsage]] = [:]
        let ok = db.query(Self.turnSQL) { stmt in
            guard let provider = ReadOnlySQLite.text(stmt, 0),
                  !Self.isTokscaleVisible(provider),
                  let date = date(stmt, 2) else { return }
            // inputTokens is the gross input (cache hits included); the
            // cache share moves to cacheRead like every other client's
            let gross = ReadOnlySQLite.int(stmt, 3)
            let cached = ReadOnlySQLite.int(stmt, 5)
            let usage = DayModelUsage(
                messages: 1,
                input: max(0, gross - cached),
                output: ReadOnlySQLite.int(stmt, 4),
                cacheRead: cached,
                cacheWrite: ReadOnlySQLite.int(stmt, 6),
                reasoning: ReadOnlySQLite.int(stmt, 7)
            )
            let model = (ReadOnlySQLite.text(stmt, 1)?.lowercased()) ?? "unknown"
            daily[dayFormatter.string(from: date), default: [:]][model, default: DayModelUsage()].add(usage)
        }
        guard ok else { return dailyCache?.daily ?? [:] }
        let updated = CachedDaily(count: watermark.count, maxWatermark: watermark.maxWatermark, daily: daily)
        dailyCache = updated
        if let cacheName {
            ReaderDiskCache.save(updated, name: cacheName)
        }
        return daily
    }

    private static func isTokscaleVisible(_ provider: String) -> Bool {
        let id = provider.lowercased()
        return Self.tokscaleVisiblePrefixes.contains { id.hasPrefix($0) }
    }

    /// T3 stamps are UTC ISO strings with fractional seconds ("…T12:19:50.998Z").
    private func date(_ stmt: OpaquePointer, _ index: Int32) -> Date? {
        guard let stamp = ReadOnlySQLite.text(stmt, index) else { return nil }
        return isoWithFraction.date(from: stamp) ?? iso.date(from: stamp)
    }
}
