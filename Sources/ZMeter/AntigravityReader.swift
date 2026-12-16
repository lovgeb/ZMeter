import Foundation

/// Activity in the current local hour for Antigravity Desktop sessions not
/// yet captured in tokscale's cache.
struct AntigravityHourStats: Equatable {
    var tokens = 0
    var messages = 0
}

struct AntigravitySummary {
    /// day key ("yyyy-MM-dd", local) → lowercased raw model id → usage
    var daily: [String: [String: DayModelUsage]] = [:]
    var lastActivity: Date?
    /// Newest transcript-file mtime (or active summary DB heartbeat).
    var lastWrite: Date?
    /// nil when no uncached usage landed in the current local hour.
    var currentHour: AntigravityHourStats?
    /// Models from uncached sessions active within `liveWindow`, newest first.
    var liveModels: [String] = []
}

/// Antigravity Desktop writes per-step JSONL transcripts to
/// `~/.gemini/antigravity/brain/<conversation_id>/.system_generated/logs/transcript.jsonl`.
/// This reader scans those transcripts purely locally (read-only) via
/// byte-offset tailing, skips rows already covered by any legacy
/// `~/.config/tokscale/antigravity-cache/manifest.json` watermark to avoid
/// double-counting historical cache (while picking up resumed older
/// conversations past `lastModifiedMs`), and checks `conversation_summaries.db`
/// read-only so long in-flight turns stay lit on the working-now card.
final class AntigravityReader {
    static let shared = AntigravityReader()
    static let clientID = "antigravity"
    /// Activity within this window counts the agent as "working now".
    static let activeWindow: TimeInterval = 15 * 60
    /// Sessions whose latest reply falls within this window contribute live models.
    static let liveWindow: TimeInterval = 15 * 60

    private struct ManifestFile: Decodable {
        struct Session: Decodable {
            let sessionId: String
            let lastModifiedMs: Int64?
        }
        let sessions: [Session]?
    }

    private struct CachedSession: Codable {
        var mtime: Double
        var size: Int
        var offset: UInt64
        var minTimestamp: Double?
        var lastModel: String?
        var daily: [String: [String: DayModelUsage]]
        var last: Double?
        var latestModelDate: Double?
        var latestModel: String?
        var hourTokens: Int
        var hourMessages: Int
        var hourStamp: String
    }

    private static let inputNeedle = Data("\"input_tokens\"".utf8)
    private static let outputNeedle = Data("\"output_tokens\"".utf8)

    private let queue = DispatchQueue(label: "zmeter.antigravity", qos: .utility)
    private let customBrainRoot: URL?
    private let customManifestURL: URL?
    private let customSummariesDBURL: URL?
    private let cacheName: String?

    private var cache: [String: CachedSession] = [:]
    private var cacheLoaded = false
    private var manifestCache: (mtime: Date, size: Int, watermarks: [String: Date])?

    private let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private let hourFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH"
        return formatter
    }()

    private let iso: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private let isoWithFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    init(
        brainRoot: URL? = nil,
        manifestURL: URL? = nil,
        summariesDBURL: URL? = nil,
        cacheName: String? = "antigravity-v1.json"
    ) {
        self.customBrainRoot = brainRoot
        self.customManifestURL = manifestURL
        self.customSummariesDBURL = summariesDBURL
        self.cacheName = cacheName
    }

    private var brainRoot: URL {
        customBrainRoot ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/brain")
    }

    private var tokscaleManifestURL: URL {
        customManifestURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/tokscale/antigravity-cache/manifest.json")
    }

    private var summariesDBURL: URL {
        customSummariesDBURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/conversation_summaries.db")
    }

    func summary(completion: @escaping (AntigravitySummary) -> Void) {
        queue.async {
            completion(self.summarySync())
        }
    }

    func summarySync() -> AntigravitySummary {
        if !cacheLoaded {
            cacheLoaded = true
            if let cacheName,
               let loaded = ReaderDiskCache.load([String: CachedSession].self, name: cacheName) {
                cache = loaded
            }
        }

        let calendar = Calendar.current
        dayFormatter.timeZone = calendar.timeZone
        hourFormatter.timeZone = calendar.timeZone

        let now = Date()
        let nowHourStamp = hourFormatter.string(from: now)
        let hourStart = calendar.dateInterval(of: .hour, for: now)?.start ?? now

        let fm = FileManager.default
        let sessionDirs: [URL]
        do {
            sessionDirs = try fm.contentsOfDirectory(
                at: brainRoot,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: .skipsHiddenFiles
            )
        } catch {
            if !fm.fileExists(atPath: brainRoot.path) {
                if !cache.isEmpty {
                    cache.removeAll()
                    if let cacheName { ReaderDiskCache.save(cache, name: cacheName) }
                }
                return AntigravitySummary()
            }
            return mergedFromCache(now: now, nowHourStamp: nowHourStamp)
        }

        guard let watermarks = loadTokscaleWatermarks() else {
            return mergedFromCache(now: now, nowHourStamp: nowHourStamp)
        }

        var merged = AntigravitySummary()
        var latestReplies: [(date: Date, model: String)] = []
        var activeIDs = Set<String>()
        var dirty = false

        for dir in sessionDirs {
            let isDir = (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            guard isDir else { continue }

            let sessionID = dir.lastPathComponent
            let transcriptURL = dir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
            guard fm.fileExists(atPath: transcriptURL.path) else { continue }

            let values = try? transcriptURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let mtime = values?.contentModificationDate ?? .distantPast
            let mtimeSec = mtime.timeIntervalSince1970
            let size = values?.fileSize ?? 0

            var minTimestamp: Double?
            if let watermark = watermarks[sessionID] {
                let cutoff = watermark == .distantFuture
                    ? Date.distantFuture
                    : watermark.addingTimeInterval(1.0)
                if mtime <= cutoff {
                    // Entire session is already captured in tokscale's cache.
                    continue
                }
                // Cached session was resumed later; only count steps newer than cutoff.
                minTimestamp = cutoff.timeIntervalSince1970
            }

            activeIDs.insert(sessionID)

            let entry: CachedSession
            if let cached = cache[sessionID],
               cached.mtime == mtimeSec,
               cached.size == size,
               size >= 0,
               cached.offset == UInt64(size),
               cached.minTimestamp == minTimestamp,
               !(mtime >= hourStart && cached.hourStamp != nowHourStamp) {
                entry = cached
            } else if let cached = cache[sessionID],
                      cached.minTimestamp == minTimestamp,
                      size >= 0,
                      UInt64(size) > cached.offset,
                      cached.offset > 0 {
                if let parsed = tailParse(
                    transcriptURL,
                    existing: cached,
                    mtimeSec: mtimeSec,
                    size: size,
                    minTimestamp: minTimestamp,
                    now: now,
                    nowHourStamp: nowHourStamp,
                    calendar: calendar,
                    dayFormatter: dayFormatter,
                    iso: iso,
                    isoWithFraction: isoWithFraction
                ) {
                    entry = parsed
                    cache[sessionID] = parsed
                    dirty = true
                } else {
                    entry = cached
                }
            } else {
                if let parsed = tailParse(
                    transcriptURL,
                    existing: nil,
                    mtimeSec: mtimeSec,
                    size: size,
                    minTimestamp: minTimestamp,
                    now: now,
                    nowHourStamp: nowHourStamp,
                    calendar: calendar,
                    dayFormatter: dayFormatter,
                    iso: iso,
                    isoWithFraction: isoWithFraction
                ) {
                    entry = parsed
                    cache[sessionID] = parsed
                    dirty = true
                } else if let cached = cache[sessionID] {
                    entry = cached
                } else {
                    continue
                }
            }

            if mtime > (merged.lastWrite ?? .distantPast) {
                merged.lastWrite = mtime
            }
            let hour: AntigravityHourStats? = (entry.hourStamp == nowHourStamp && entry.hourTokens > 0)
                ? AntigravityHourStats(tokens: entry.hourTokens, messages: entry.hourMessages)
                : nil
            let last = entry.last.map { Date(timeIntervalSince1970: $0) }
            merge(entry.daily, hour: hour, last: last, into: &merged)
            if let modelDate = entry.latestModelDate, let model = entry.latestModel {
                latestReplies.append((Date(timeIntervalSince1970: modelDate), model))
            }
        }

        for key in cache.keys where !activeIDs.contains(key) {
            cache.removeValue(forKey: key)
            dirty = true
        }

        if dirty, let cacheName {
            ReaderDiskCache.save(cache, name: cacheName)
        }

        if !latestReplies.isEmpty {
            var seen = Set<String>()
            merged.liveModels = latestReplies
                .filter { now.timeIntervalSince($0.date) <= Self.liveWindow }
                .sorted { $0.date > $1.date }
                .map(\.model)
                .filter { seen.insert($0).inserted }
        }

        if hasActiveRunningSession() {
            merged.lastWrite = max(merged.lastWrite ?? .distantPast, now)
        }

        return merged
    }

    private func mergedFromCache(now: Date, nowHourStamp: String) -> AntigravitySummary {
        var merged = AntigravitySummary()
        var latestReplies: [(date: Date, model: String)] = []
        for entry in cache.values {
            let mtime = Date(timeIntervalSince1970: entry.mtime)
            if mtime > (merged.lastWrite ?? .distantPast) {
                merged.lastWrite = mtime
            }
            let hour: AntigravityHourStats? = (entry.hourStamp == nowHourStamp && entry.hourTokens > 0)
                ? AntigravityHourStats(tokens: entry.hourTokens, messages: entry.hourMessages)
                : nil
            let last = entry.last.map { Date(timeIntervalSince1970: $0) }
            merge(entry.daily, hour: hour, last: last, into: &merged)
            if let modelDate = entry.latestModelDate, let model = entry.latestModel {
                latestReplies.append((Date(timeIntervalSince1970: modelDate), model))
            }
        }
        if !latestReplies.isEmpty {
            var seen = Set<String>()
            merged.liveModels = latestReplies
                .filter { now.timeIntervalSince($0.date) <= Self.liveWindow }
                .sorted { $0.date > $1.date }
                .map(\.model)
                .filter { seen.insert($0).inserted }
        }
        if hasActiveRunningSession() {
            merged.lastWrite = max(merged.lastWrite ?? .distantPast, now)
        }
        return merged
    }

    private func loadTokscaleWatermarks() -> [String: Date]? {
        let url = tokscaleManifestURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            manifestCache = nil
            return [:]
        }
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let mtime = values?.contentModificationDate ?? .distantPast
        let size = values?.fileSize ?? 0
        if let cached = manifestCache, cached.mtime == mtime, cached.size == size {
            return cached.watermarks
        }
        guard let data = try? Data(contentsOf: url),
              let manifest = try? JSONDecoder().decode(ManifestFile.self, from: data) else {
            return manifestCache?.watermarks
        }
        var map: [String: Date] = [:]
        for session in manifest.sessions ?? [] {
            if let ms = session.lastModifiedMs {
                map[session.sessionId] = Date(timeIntervalSince1970: Double(ms) / 1000.0)
            } else {
                map[session.sessionId] = .distantFuture
            }
        }
        manifestCache = (mtime, size, map)
        return map
    }

    private func tailParse(
        _ file: URL,
        existing: CachedSession?,
        mtimeSec: Double,
        size: Int,
        minTimestamp: Double?,
        now: Date,
        nowHourStamp: String,
        calendar: Calendar,
        dayFormatter: DateFormatter,
        iso: ISO8601DateFormatter,
        isoWithFraction: ISO8601DateFormatter
    ) -> CachedSession? {
        var daily = existing?.daily ?? [:]
        var lastSec = existing?.last
        var latestModelDate = existing?.latestModelDate
        var latestModel = existing?.latestModel
        var lastModel = existing?.lastModel
        var hourTokens = (existing?.hourStamp == nowHourStamp) ? (existing?.hourTokens ?? 0) : 0
        var hourMessages = (existing?.hourStamp == nowHourStamp) ? (existing?.hourMessages ?? 0) : 0
        let startOffset = existing?.offset ?? 0

        let newOffset: UInt64
        do {
            newOffset = try JSONLStream.forEachLine(in: file, fromOffset: startOffset) { lineData in
                guard lineData.range(of: Self.inputNeedle) != nil
                        || lineData.range(of: Self.outputNeedle) != nil else {
                    return true
                }
                guard let entry = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any] else {
                    return false
                }

                if let modelName = entry["model"] as? String, !modelName.isEmpty {
                    lastModel = modelName
                }

                let input = max(0, (entry["input_tokens"] as? NSNumber)?.intValue ?? 0)
                let output = max(0, (entry["output_tokens"] as? NSNumber)?.intValue ?? 0)
                let cacheRead = max(0, (entry["cache_read_tokens"] as? NSNumber)?.intValue ?? 0)
                let step = input + output + cacheRead
                guard step > 0,
                      let ts = entry["created_at"] as? String,
                      let date = iso.date(from: ts) ?? isoWithFraction.date(from: ts) else {
                    return true
                }

                let tsSec = date.timeIntervalSince1970
                if let minTimestamp, tsSec <= minTimestamp {
                    return true
                }

                // CHECKPOINT rows omit `model`; inherit the most recent model in the same transcript.
                let rawModel = (entry["model"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    ?? lastModel
                    ?? "unknown"

                let dayKey = dayFormatter.string(from: date)
                let usage = DayModelUsage(
                    messages: 1,
                    input: input,
                    output: output,
                    cacheRead: cacheRead,
                    cacheWrite: 0,
                    reasoning: 0
                )
                daily[dayKey, default: [:]][rawModel.lowercased(), default: DayModelUsage()].add(usage)

                if tsSec > (lastSec ?? -Double.infinity) {
                    lastSec = tsSec
                }
                if rawModel != "unknown", tsSec >= (latestModelDate ?? -Double.infinity) {
                    latestModelDate = tsSec
                    latestModel = rawModel
                }
                if calendar.isDate(date, equalTo: now, toGranularity: .hour) {
                    hourTokens += step
                    hourMessages += 1
                }
                return true
            }
        } catch {
            return nil
        }

        return CachedSession(
            mtime: mtimeSec,
            size: size,
            offset: newOffset,
            minTimestamp: minTimestamp,
            lastModel: lastModel,
            daily: daily,
            last: lastSec,
            latestModelDate: latestModelDate,
            latestModel: latestModel,
            hourTokens: hourTokens,
            hourMessages: hourMessages,
            hourStamp: nowHourStamp
        )
    }

    /// Lightweight read-only check on `conversation_summaries.db` so long tool
    /// executions or thinking phases keep Antigravity lit on the working card.
    private func hasActiveRunningSession() -> Bool {
        let sql = """
            SELECT 1 FROM conversation_summaries
            WHERE (status = 'CASCADE_RUN_STATUS_RUNNING' OR not_fully_idle = 1)
              AND datetime(last_modified_time) >= datetime('now', '-15 minutes')
            LIMIT 1
            """
        return (try? ReadOnlySQLite.withDatabase(at: summariesDBURL.path, tempPrefix: "agy-sum") { db in
            try db.exists(sql)
        }) ?? false
    }

    private func merge(
        _ daily: [String: [String: DayModelUsage]],
        hour: AntigravityHourStats?,
        last: Date?,
        into summary: inout AntigravitySummary
    ) {
        for (day, models) in daily {
            var target = summary.daily[day] ?? [:]
            for (model, usage) in models {
                target[model, default: DayModelUsage()].add(usage)
            }
            summary.daily[day] = target
        }
        if let hour {
            var current = summary.currentHour ?? AntigravityHourStats()
            current.tokens += hour.tokens
            current.messages += hour.messages
            summary.currentHour = current
        }
        if let last, last > (summary.lastActivity ?? .distantPast) {
            summary.lastActivity = last
        }
    }
}
