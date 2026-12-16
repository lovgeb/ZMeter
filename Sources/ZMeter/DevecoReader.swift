import Foundation
import SQLite3

/// The DevEco agent (华为 DevEco Studio / deveco CLI 搭载的鸿蒙开发智能体) is
/// an OpenCode-family agent: per-message token totals live in the `data` JSON
/// of the `message` table in `~/.local/share/deveco/deveco.db`. tokscale does
/// not know this format, so ZMeter reads it directly and merges the result
/// into the snapshot as the separate "deveco" client.
///
/// Refreshes are incremental: a watermark query per session (MAX over an
/// indexed column, which never touches the large `data` blobs) decides which
/// sessions need a full re-aggregation; idle databases cost a few indexed
/// pages per refresh.
/// Per-day × per-model usage accumulator, shared by readers whose source
/// yields day-level token tables (AutoClaw, DevEco, T3's provider turns, Antigravity).
struct DayModelUsage: Codable, Equatable {
    var messages = 0
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0
    var reasoning = 0

    var tokens: Int { input + output + cacheRead + cacheWrite + reasoning }

    mutating func add(_ other: DayModelUsage) {
        messages += other.messages
        input += other.input
        output += other.output
        cacheRead += other.cacheRead
        cacheWrite += other.cacheWrite
        reasoning += other.reasoning
    }
}

struct DevecoSummary {
    /// day key ("yyyy-MM-dd", local) → model id (lowercased) → usage
    var daily: [String: [String: DayModelUsage]] = [:]
    var lastActivity: Date?
}

final class DevecoReader {
    static let shared = DevecoReader()
    static let clientID = "deveco"
    /// Activity within this window counts the agent as "working now".
    static let activeWindow: TimeInterval = 15 * 60

    private struct CachedSession: Codable {
        var watermark: Int64
        var daily: [String: [String: DayModelUsage]]
        var last: Double?
    }

    private let queue = DispatchQueue(label: "zmeter.deveco", qos: .utility)
    private let customDBURL: URL?
    private let cacheName: String?
    /// session id → (watermark = MAX(message.time_updated), its day×model
    /// aggregates, newest message date). Sessions are re-aggregated wholesale
    /// when the watermark moves, so token revisions self-heal.
    private var cache: [String: CachedSession] = [:]
    private var cacheLoaded = false
    private let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    init(dbURL: URL? = nil, cacheName: String? = "deveco-v1.json") {
        self.customDBURL = dbURL
        self.cacheName = cacheName
    }

    private var dbURL: URL {
        customDBURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".local/share/deveco/deveco.db")
    }

    func summary(completion: @escaping (DevecoSummary) -> Void) {
        queue.async {
            completion(self.summarySync())
        }
    }

    func summarySync() -> DevecoSummary {
        if !cacheLoaded {
            cacheLoaded = true
            if let cacheName,
               let loaded = ReaderDiskCache.load([String: CachedSession].self, name: cacheName) {
                cache = loaded
            }
        }

        let path = dbURL.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else {
            if !cache.isEmpty {
                cache.removeAll()
                if let cacheName { ReaderDiskCache.save(cache, name: cacheName) }
            }
            return merged()
        }

        dayFormatter.timeZone = Calendar.current.timeZone
        _ = ReadOnlySQLite.withDatabase(at: path, tempPrefix: "deveco") { db in
            syncWatermarks(using: db) ? true : nil
        }
        return merged()
    }

    // MARK: - Queries

    /// Prefix filter skips multi-megabyte `"role":"user"` inline diff blobs
    /// before SQLite runs `json_extract` over them.
    private static let sessionSQL = """
        SELECT time_created, json_extract(data,
            '$.role', '$.modelID',
            '$.tokens.input', '$.tokens.output',
            '$.tokens.cache.read', '$.tokens.cache.write',
            '$.tokens.reasoning')
        FROM message
        WHERE session_id = ? AND substr(data, 1, 64) LIKE '%"role":"assistant"%'
        """

    /// Compares per-session watermarks with the cache and re-aggregates only
    /// what changed; drops cache entries for sessions that vanished.
    private func syncWatermarks(using db: ReadOnlySQLite) -> Bool {
        var watermarks: [(id: String, watermark: Int64)] = []
        let ok = db.query("SELECT session_id, MAX(time_updated) FROM message GROUP BY session_id") { stmt in
            if let id = ReadOnlySQLite.text(stmt, 0) {
                watermarks.append((id, ReadOnlySQLite.int64(stmt, 1)))
            }
        }
        guard ok else { return false }

        let current = Dictionary(watermarks.map { ($0.id, $0.watermark) }, uniquingKeysWith: { a, _ in a })
        var dirty = false

        for (id, watermark) in current where cache[id]?.watermark != watermark {
            var entry: (daily: [String: [String: DayModelUsage]], last: Date?)?
            autoreleasepool {
                entry = rescan(id, using: db)
            }
            guard let resolved = entry else { return false }
            cache[id] = CachedSession(
                watermark: watermark,
                daily: resolved.daily,
                last: resolved.last?.timeIntervalSince1970
            )
            dirty = true
        }
        for id in cache.keys where current[id] == nil {
            cache.removeValue(forKey: id)
            dirty = true
        }
        if dirty, let cacheName {
            ReaderDiskCache.save(cache, name: cacheName)
        }
        return true
    }

    private func rescan(_ sessionID: String, using db: ReadOnlySQLite) -> (daily: [String: [String: DayModelUsage]], last: Date?)? {
        var daily: [String: [String: DayModelUsage]] = [:]
        var last: Date?
        let ok = db.query(Self.sessionSQL, bind: { stmt in
            sqlite3_bind_text(stmt, 1, sessionID, -1, ReadOnlySQLite.transient)
        }) { stmt in
            let created = Date(timeIntervalSince1970: Double(ReadOnlySQLite.int64(stmt, 0)) / 1000)
            guard let payload = ReadOnlySQLite.text(stmt, 1),
                  let raw = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [Any],
                  raw.count >= 7, raw[0] as? String == "assistant" else { return }
            // role, modelID, input, output, cacheRead, cacheWrite, reasoning
            let usage = DayModelUsage(
                messages: 1,
                input: number(raw[2]),
                output: number(raw[3]),
                cacheRead: number(raw[4]),
                cacheWrite: number(raw[5]),
                reasoning: number(raw[6])
            )
            let model = (raw[1] as? String)?.lowercased() ?? "unknown"
            let day = dayFormatter.string(from: created)
            var models = daily[day] ?? [:]
            models[model, default: DayModelUsage()].add(usage)
            daily[day] = models
            if created > (last ?? .distantPast) { last = created }
        }
        return ok ? (daily, last) : nil
    }

    private func merged() -> DevecoSummary {
        var daily: [String: [String: DayModelUsage]] = [:]
        var last: Date?
        for entry in cache.values {
            for (day, models) in entry.daily {
                var target = daily[day] ?? [:]
                for (model, usage) in models {
                    target[model, default: DayModelUsage()].add(usage)
                }
                daily[day] = target
            }
            if let entryLastSec = entry.last {
                let entryLast = Date(timeIntervalSince1970: entryLastSec)
                if entryLast > (last ?? .distantPast) {
                    last = entryLast
                }
            }
        }
        return DevecoSummary(daily: daily, lastActivity: last)
    }

    /// JSON null / missing / non-numeric all read as 0.
    private func number(_ value: Any?) -> Int {
        (value as? NSNumber)?.intValue ?? 0
    }
}
