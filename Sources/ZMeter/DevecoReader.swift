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
struct DevecoModelUsage {
    var messages = 0
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0
    var reasoning = 0
    var cost = 0.0

    var tokens: Int { input + output + cacheRead + cacheWrite + reasoning }

    mutating func add(_ other: DevecoModelUsage) {
        messages += other.messages
        input += other.input
        output += other.output
        cacheRead += other.cacheRead
        cacheWrite += other.cacheWrite
        reasoning += other.reasoning
        cost += other.cost
    }
}

struct DevecoSummary {
    /// day key ("yyyy-MM-dd", local) → model id (lowercased) → usage
    var daily: [String: [String: DevecoModelUsage]] = [:]
    var lastActivity: Date?
}

final class DevecoReader {
    static let shared = DevecoReader()
    static let clientID = "deveco"
    /// Activity within this window counts the agent as "working now".
    static let activeWindow: TimeInterval = 15 * 60

    private let queue = DispatchQueue(label: "zmeter.deveco", qos: .utility)
    /// session id → (watermark = MAX(message.time_updated), its day×model
    /// aggregates, newest message date). Sessions are re-aggregated wholesale
    /// when the watermark moves, so token revisions self-heal.
    private var cache: [String: (watermark: Int64, daily: [String: [String: DevecoModelUsage]], last: Date?)] = [:]
    private var db: OpaquePointer?
    private var copyDir: URL?

    private var dbURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/share/deveco/deveco.db")
    }

    func summary(completion: @escaping (DevecoSummary) -> Void) {
        queue.async {
            completion(self.summarySync())
        }
    }

    private func summarySync() -> DevecoSummary {
        let path = dbURL.path
        guard FileManager.default.fileExists(atPath: path) else {
            cache.removeAll()
            close()
            return merged()
        }
        // first pass opens the live database read-only; if that fails (WAL
        // shared-memory edge cases), retry against a private file copy
        for copyInstead in [false, true] {
            guard open(path: path, copyInstead: copyInstead) else { break }
            if syncWatermarks() { return merged() }
            close()
        }
        return merged()
    }

    // MARK: - Queries

    /// One JSON parse per message row: json_extract takes all fields at once
    /// and returns them as a small JSON array.
    private static let sessionSQL = """
        SELECT time_created, json_extract(data,
            '$.role', '$.modelID',
            '$.tokens.input', '$.tokens.output',
            '$.tokens.cache.read', '$.tokens.cache.write',
            '$.tokens.reasoning', '$.cost')
        FROM message WHERE session_id = ?
        """

    /// Compares per-session watermarks with the cache and re-aggregates only
    /// what changed; drops cache entries for sessions that vanished.
    private func syncWatermarks() -> Bool {
        var watermarks: [(id: String, watermark: Int64)] = []
        let ok = run("SELECT session_id, MAX(time_updated) FROM message GROUP BY session_id") { stmt in
            if let id = text(stmt, 0) {
                watermarks.append((id, sqlite3_column_int64(stmt, 1)))
            }
        }
        guard ok else { return false }

        let current = Dictionary(watermarks.map { ($0.id, $0.watermark) }, uniquingKeysWith: { a, _ in a })
        for (id, watermark) in current where cache[id]?.watermark != watermark {
            guard let entry = rescan(id) else { return false }
            cache[id] = (watermark, entry.daily, entry.last)
        }
        for id in cache.keys where current[id] == nil {
            cache.removeValue(forKey: id)
        }
        return true
    }

    private func rescan(_ sessionID: String) -> (daily: [String: [String: DevecoModelUsage]], last: Date?)? {
        let formatter = dayFormatter()
        var daily: [String: [String: DevecoModelUsage]] = [:]
        var last: Date?
        let ok = run(Self.sessionSQL, bind: { stmt in
            sqlite3_bind_text(stmt, 1, sessionID, -1, Self.transient)
        }) { stmt in
            let created = Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 0)) / 1000)
            guard let payload = text(stmt, 1),
                  let raw = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [Any],
                  raw.count >= 8, raw[0] as? String == "assistant" else { return }
            // role, modelID, input, output, cacheRead, cacheWrite, reasoning, cost
            let usage = DevecoModelUsage(
                messages: 1,
                input: number(raw[2]),
                output: number(raw[3]),
                cacheRead: number(raw[4]),
                cacheWrite: number(raw[5]),
                reasoning: number(raw[6]),
                cost: Double(number(raw[7]))
            )
            let model = (raw[1] as? String)?.lowercased() ?? "unknown"
            let day = formatter.string(from: created)
            var models = daily[day] ?? [:]
            models[model, default: DevecoModelUsage()].add(usage)
            daily[day] = models
            if created > (last ?? .distantPast) { last = created }
        }
        return ok ? (daily, last) : nil
    }

    private func merged() -> DevecoSummary {
        var daily: [String: [String: DevecoModelUsage]] = [:]
        var last: Date?
        for entry in cache.values {
            for (day, models) in entry.daily {
                var target = daily[day] ?? [:]
                for (model, usage) in models {
                    target[model, default: DevecoModelUsage()].add(usage)
                }
                daily[day] = target
            }
            if let entryLast = entry.last, entryLast > (last ?? .distantPast) {
                last = entryLast
            }
        }
        return DevecoSummary(daily: daily, lastActivity: last)
    }

    // MARK: - SQLite plumbing

    private func open(path: String, copyInstead: Bool) -> Bool {
        guard db == nil else { return true }
        let target = copyInstead ? makeCopy(path: path) : URL(fileURLWithPath: path)
        guard let target else { return false }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(target.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let opened = handle else {
            sqlite3_close(handle)
            return false
        }
        db = opened
        return true
    }

    /// Copies db + WAL + shared memory into a scratch directory; used when
    /// read-only access to the live database fails.
    private func makeCopy(path: String) -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zmeter-deveco-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for suffix in ["", "-wal", "-shm"] {
                let source = URL(fileURLWithPath: path + suffix)
                guard FileManager.default.fileExists(atPath: source.path) else { continue }
                try FileManager.default.copyItem(
                    at: source, to: dir.appendingPathComponent("deveco.db" + suffix))
            }
            copyDir = dir
            return dir.appendingPathComponent("deveco.db")
        } catch {
            try? FileManager.default.removeItem(at: dir)
            return nil
        }
    }

    private func close() {
        if let db { sqlite3_close_v2(db) }
        db = nil
        if let copyDir {
            try? FileManager.default.removeItem(at: copyDir)
            self.copyDir = nil
        }
    }

    private func run(_ sql: String, bind: ((OpaquePointer) -> Void)? = nil,
                     row: (OpaquePointer) -> Void) -> Bool {
        guard let db else { return false }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let prepared = stmt else {
            sqlite3_finalize(stmt)
            return false
        }
        defer { sqlite3_finalize(prepared) }
        bind?(prepared)
        while true {
            switch sqlite3_step(prepared) {
            case SQLITE_ROW:
                row(prepared)
            case SQLITE_DONE:
                return true
            default:
                return false
            }
        }
    }

    private func text(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard let cString = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cString)
    }

    /// JSON null / missing / non-numeric all read as 0.
    private func number(_ value: Any?) -> Int {
        (value as? NSNumber)?.intValue ?? 0
    }

    private func dayFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = Calendar.current.timeZone
        return formatter
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
}
