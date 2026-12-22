import Foundation

private struct AntigravitySummariesState {
    var signature: SQLiteFileSignature
    var latestActiveModified: Date?
}

public struct AntigravitySummary: Sendable {
    /// day key ("yyyy-MM-dd", local) → lowercased raw model id → usage
    public var daily: DailyUsageTable = [:]
    public var lastActivity: Date?
    /// Newest transcript-file mtime (or active summary DB heartbeat).
    public var lastWrite: Date?
    /// nil when no uncached usage landed in the current local hour.
    public var currentHour: ReaderHourStats?
    /// Models from uncached sessions active within `liveWindow`, newest first.
    public var liveModels: [String] = []
}

extension AntigravitySummary: ReaderUsageSummary {}

/// Antigravity Desktop writes per-step JSONL transcripts to
/// `~/.gemini/antigravity/brain/<conversation_id>/.system_generated/logs/transcript.jsonl`.
/// This reader scans those transcripts purely locally (read-only) via
/// byte-offset tailing, skips rows already covered by any legacy
/// `~/.config/tokscale/antigravity-cache/manifest.json` watermark to avoid
/// double-counting historical cache (while picking up resumed older
/// conversations past `lastModifiedMs`), and checks `conversation_summaries.db`
/// read-only so long in-flight turns stay lit on the working-now card.
public final class AntigravityReader {
    public static let shared = AntigravityReader()
    public static let clientID = "antigravity"
    /// Activity within this window counts the agent as "working now".
    public static let activeWindow: TimeInterval = 15 * 60
    /// Sessions whose latest reply falls within this window contribute live models.
    public static let liveWindow: TimeInterval = 15 * 60

    private struct ManifestFile: Decodable {
        struct Session: Decodable {
            let sessionId: String
            let lastModifiedMs: Int64?
        }

        let sessions: [Session]?
    }

    private struct CachedSession: Codable, CachedTranscriptEntry {
        var mtime: Double
        var size: Int
        var offset: UInt64
        var minTimestamp: Double?
        var lastModel: String?
        var daily: DailyUsageTable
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
    private let lock = NSLock()
    private let customBrainRoot: URL?
    private let customManifestURL: URL?
    private let customSummariesDBURL: URL?
    private let cacheName: String?

    private var cache: [String: CachedSession] = [:]
    private var cacheLoaded = false
    private var manifestCache: (mtime: Date, size: Int, watermarks: [String: Date])?
    private var summariesCache: AntigravitySummariesState?

    private let dates = ReaderDateParsers()
    private let sqliteDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    /// Test hooks for verifying idle skips and active-window expiration on `conversation_summaries.db`.
    var nowProvider: () -> Date = Date.init
    private(set) var databaseOpenCount = 0

    public init(
        brainRoot: URL? = nil,
        manifestURL: URL? = nil,
        summariesDBURL: URL? = nil,
        cacheName: String? = "antigravity-v1.json"
    ) {
        customBrainRoot = brainRoot
        customManifestURL = manifestURL
        customSummariesDBURL = summariesDBURL
        self.cacheName = cacheName
    }

    private var brainRoot: URL {
        customBrainRoot ?? FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".gemini/antigravity/brain")
    }

    private var tokscaleManifestURL: URL {
        customManifestURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".config/tokscale/antigravity-cache/manifest.json")
    }

    private var summariesDBURL: URL {
        customSummariesDBURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".gemini/antigravity/conversation_summaries.db")
    }

    public func summary(completion: @escaping (AntigravitySummary) -> Void) {
        queue.async {
            completion(self.summarySync())
        }
    }

    public func summarySync() -> AntigravitySummary {
        lock.lock()
        defer { lock.unlock() }

        if !cacheLoaded {
            cacheLoaded = true
            if let cacheName,
               let loaded = ReaderDiskCache.load([String: CachedSession].self, name: cacheName)
            {
                cache = loaded
            }
        }

        let calendar = Calendar.current
        dates.syncTimeZone(calendar.timeZone)

        let now = nowProvider()
        let nowHourStamp = dates.hourStamp(for: now)
        let hourStart = calendar.dateInterval(of: .hour, for: now)?.start ?? now
        let cacheWindow = TranscriptCacheWindow(hourStart: hourStart, nowHourStamp: nowHourStamp)

        let fm = FileManager.default
        let sessionDirs: [URL]
        do {
            sessionDirs = try fm.contentsOfDirectory(
                at: brainRoot,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: .skipsHiddenFiles
            )
        } catch {
            if !fm.fileExists(atPath: brainRoot.path(percentEncoded: false)) {
                clearMissingBrainRootState()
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
            let transcriptURL = dir.appending(path: ".system_generated/logs/transcript.jsonl")
            guard fm.fileExists(atPath: transcriptURL.path(percentEncoded: false)) else { continue }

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

            let stat = TranscriptFileStat(mtime: mtime, size: size)
            guard let resolved = ReaderTranscriptCache.resolve(
                cached: cache[sessionID],
                stat: stat,
                window: cacheWindow,
                canReuse: { $0.minTimestamp == minTimestamp },
                parse: { existing in
                    tailParse(
                        transcriptURL,
                        existing: existing,
                        mtimeSec: mtimeSec,
                        size: size,
                        minTimestamp: minTimestamp,
                        now: now,
                        nowHourStamp: nowHourStamp,
                        calendar: calendar
                    )
                }
            ) else { continue }
            if resolved.updated {
                cache[sessionID] = resolved.entry
                dirty = true
            }

            accumulate(
                resolved.entry,
                mtime: mtime,
                nowHourStamp: nowHourStamp,
                into: &merged,
                latestReplies: &latestReplies
            )
        }

        for key in cache.keys where !activeIDs.contains(key) {
            cache.removeValue(forKey: key)
            dirty = true
        }

        if dirty, let cacheName {
            ReaderDiskCache.save(cache, name: cacheName)
        }

        finalize(&merged, latestReplies: latestReplies, now: now)
        return merged
    }

    private func mergedFromCache(now: Date, nowHourStamp: String) -> AntigravitySummary {
        var merged = AntigravitySummary()
        var latestReplies: [(date: Date, model: String)] = []
        for entry in cache.values {
            accumulate(
                entry,
                mtime: Date(timeIntervalSince1970: entry.mtime),
                nowHourStamp: nowHourStamp,
                into: &merged,
                latestReplies: &latestReplies
            )
        }
        finalize(&merged, latestReplies: latestReplies, now: now)
        return merged
    }

    private func accumulate(
        _ entry: CachedSession,
        mtime: Date,
        nowHourStamp: String,
        into summary: inout AntigravitySummary,
        latestReplies: inout [(date: Date, model: String)]
    ) {
        summary.merge(entry, mtime: mtime, nowHourStamp: nowHourStamp)
        if let modelDate = entry.latestModelDate, let model = entry.latestModel {
            latestReplies.append((Date(timeIntervalSince1970: modelDate), model))
        }
    }

    private func finalize(
        _ summary: inout AntigravitySummary,
        latestReplies: [(date: Date, model: String)],
        now: Date
    ) {
        if !latestReplies.isEmpty {
            var seen = Set<String>()
            summary.liveModels = latestReplies
                .filter { now.timeIntervalSince($0.date) <= Self.liveWindow }
                .sorted { $0.date > $1.date }
                .map(\.model)
                .filter { seen.insert($0).inserted }
        }
        if hasActiveRunningSession(now: now) {
            summary.lastWrite = max(summary.lastWrite ?? .distantPast, now)
        }
    }

    private func loadTokscaleWatermarks() -> [String: Date]? {
        let url = tokscaleManifestURL
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            manifestCache = nil
            return [:]
        }
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let mtime = values?.contentModificationDate ?? .distantPast
        let size = values?.fileSize ?? 0
        if let cached = manifestCache, cached.mtime == mtime, cached.size == size {
            return cached.watermarks
        }
        guard let data = BoundedFileReader.readData(at: url, maxBytes: BoundedFileReader.maxAntigravityManifestBytes),
              let manifest = try? JSONDecoder().decode(ManifestFile.self, from: data) else
        {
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
        calendar: Calendar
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
                    || lineData.range(of: Self.outputNeedle) != nil else
                {
                    return true
                }
                guard let entry = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any] else {
                    return false
                }

                if let modelName = entry["model"] as? String, !modelName.isEmpty {
                    lastModel = modelName
                }

                let input = SafeNumerics.clampNonNegative((entry["input_tokens"] as? NSNumber)?.intValue ?? 0)
                let output = SafeNumerics.clampNonNegative((entry["output_tokens"] as? NSNumber)?.intValue ?? 0)
                let cacheRead = SafeNumerics.clampNonNegative((entry["cache_read_tokens"] as? NSNumber)?.intValue ?? 0)
                let step = SafeNumerics.sumSaturating(input, output, cacheRead)
                guard step > 0,
                      let ts = entry["created_at"] as? String,
                      let date = dates.parseISO8601(ts) else
                {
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

                let dayKey = dates.dayKey(for: date)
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
                    hourTokens = hourTokens.addingSaturating(step)
                    hourMessages = hourMessages.addingSaturating(1)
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
}

private extension AntigravityReader {
    func clearMissingBrainRootState() {
        summariesCache = nil
        if !cache.isEmpty {
            cache.removeAll()
            if let cacheName { ReaderDiskCache.save(cache, name: cacheName) }
        }
    }

    /// Lightweight read-only check on `conversation_summaries.db` so long tool
    /// executions or thinking phases keep Antigravity lit on the working card.
    func hasActiveRunningSession(now: Date) -> Bool {
        let dbPath = summariesDBURL.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: dbPath) else {
            summariesCache = nil
            return false
        }

        let currentSignature = ReadOnlySQLite.fileSignature(at: dbPath)
        if let currentSignature, let cached = summariesCache, cached.signature == currentSignature {
            return isWithinActiveWindow(cached.latestActiveModified, now: now)
        }

        let sql = """
        SELECT MAX(datetime(last_modified_time))
        FROM conversation_summaries
        WHERE (status = 'CASCADE_RUN_STATUS_RUNNING' OR not_fully_idle = 1)
          AND datetime(last_modified_time) IS NOT NULL
        """
        databaseOpenCount += 1
        let latestModified: Date?
        do {
            latestModified = try ReadOnlySQLite.withDatabase(at: dbPath, tempPrefix: "agy-sum") { database in
                var normalized: String?
                try database.query(sql) { stmt in
                    normalized = ReadOnlySQLite.text(stmt, 0)
                }
                return normalized.flatMap { sqliteDateFormatter.date(from: $0) }
            }
        } catch {
            return false
        }

        if let currentSignature {
            summariesCache = AntigravitySummariesState(
                signature: currentSignature,
                latestActiveModified: latestModified
            )
        }
        return isWithinActiveWindow(latestModified, now: now)
    }

    func isWithinActiveWindow(_ modified: Date?, now: Date) -> Bool {
        guard let modified else { return false }
        return modified >= now.addingTimeInterval(-Self.activeWindow)
    }
}
