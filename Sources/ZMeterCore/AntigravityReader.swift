import Foundation

private struct AntigravitySummariesState {
    var signature: SQLiteFileSignature
    var latestActiveModified: Date?
}

public struct AntigravitySummary: Equatable, Sendable {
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
    private let cacheDir: URL
    private var cache: PartitionedDictionaryCache<CachedSession>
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
        cacheName: String? = "antigravity-v1.json",
        cacheDir: URL = ReaderDiskCache.cacheDir,
        coldThrottleInterval: TimeInterval = ReaderDiskCache.defaultColdThrottleInterval
    ) {
        customBrainRoot = brainRoot
        customManifestURL = manifestURL
        customSummariesDBURL = summariesDBURL
        self.cacheName = cacheName
        self.cacheDir = cacheDir
        cache = PartitionedDictionaryCache(coldThrottleInterval: coldThrottleInterval)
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

        let now = nowProvider()
        cache.loadTranscriptIfNeeded(name: cacheName, in: cacheDir, now: now)
        let cacheWindow = TranscriptCacheWindow.current(using: dates, now: now)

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
                clearMissingBrainRootState(now: now)
                return AntigravitySummary()
            }
            return mergedFromCache(now: cacheWindow.now, nowHourStamp: cacheWindow.nowHourStamp)
        }

        guard let watermarks = loadTokscaleWatermarks() else {
            return mergedFromCache(now: cacheWindow.now, nowHourStamp: cacheWindow.nowHourStamp)
        }

        var merged = AntigravitySummary()
        var latestReplies: [(date: Date, model: String)] = []
        var activeIDs = Set<String>()
        var updatedIDs = Set<String>()

        for dir in sessionDirs {
            let isDir = (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            guard isDir else { continue }

            let sessionID = dir.lastPathComponent
            let transcriptURL = dir.appending(path: ".system_generated/logs/transcript.jsonl")
            guard fm.fileExists(atPath: transcriptURL.path(percentEncoded: false)) else { continue }

            let values = try? transcriptURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let mtime = values?.contentModificationDate ?? .distantPast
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
            guard let entry = cache.resolveTranscript(
                key: sessionID, stat: stat, window: cacheWindow, updatedKeys: &updatedIDs,
                canReuse: { $0.minTimestamp == minTimestamp },
                parse: { tailParse(
                    transcriptURL,
                    existing: $0,
                    stat: stat,
                    minTimestamp: minTimestamp,
                    window: cacheWindow
                ) }
            ) else { continue }

            accumulate(
                entry, mtime: mtime, nowHourStamp: cacheWindow.nowHourStamp,
                into: &merged, latestReplies: &latestReplies
            )
        }

        cache.finishTranscriptSync(
            keeping: activeIDs, updatedKeys: updatedIDs, name: cacheName, in: cacheDir, now: now
        )
        finalize(&merged, latestReplies: latestReplies, now: cacheWindow.now)
        return merged
    }

    private func mergedFromCache(now: Date, nowHourStamp: String) -> AntigravitySummary {
        var merged = AntigravitySummary()
        var latestReplies: [(date: Date, model: String)] = []
        cache.forEachEntry { _, entry in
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
        stat: TranscriptFileStat,
        minTimestamp: Double?,
        window: TranscriptCacheWindow
    ) -> CachedSession? {
        var latestModelDate = existing?.latestModelDate
        var latestModel = existing?.latestModel
        var lastModel = existing?.lastModel

        guard let result = TranscriptTailParser(dates: dates).parse(
            file,
            existing: existing,
            window: window,
            prefilter: { $0.range(of: Self.inputNeedle) != nil || $0.range(of: Self.outputNeedle) != nil },
            extract: { entry in
                if let modelName = entry["model"] as? String, !modelName.isEmpty { lastModel = modelName }
                let input = SafeNumerics.clampNonNegative((entry["input_tokens"] as? NSNumber)?.intValue ?? 0)
                let output = SafeNumerics.clampNonNegative((entry["output_tokens"] as? NSNumber)?.intValue ?? 0)
                let cacheRead = SafeNumerics.clampNonNegative((entry["cache_read_tokens"] as? NSNumber)?.intValue ?? 0)
                let step = SafeNumerics.sumSaturating(input, output, cacheRead)
                guard step > 0, let stamp = entry["created_at"] as? String, let date = dates.parseISO8601(stamp) else {
                    return nil
                }
                let tsSec = date.timeIntervalSince1970
                if let minTimestamp, tsSec <= minTimestamp { return nil }

                // CHECKPOINT rows omit `model`; inherit the most recent model in the same transcript.
                let rawModel = (entry["model"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? lastModel ?? "unknown"
                if rawModel != "unknown", tsSec >= (latestModelDate ?? -Double.infinity) {
                    latestModelDate = tsSec
                    latestModel = rawModel
                }
                let usage = DayModelUsage(messages: 1, input: input, output: output, cacheRead: cacheRead)
                return TranscriptTailRecord(date: date, rawModel: rawModel, usage: usage)
            }
        ) else { return nil }

        return CachedSession(
            mtime: stat.mtimeSec, size: stat.size, offset: result.offset, minTimestamp: minTimestamp,
            lastModel: lastModel, daily: result.daily, last: result.last,
            latestModelDate: latestModelDate, latestModel: latestModel,
            hourTokens: result.hourTokens, hourMessages: result.hourMessages, hourStamp: result.hourStamp
        )
    }
}

private extension AntigravityReader {
    func clearMissingBrainRootState(now: Date) {
        summariesCache = nil
        cache.clearAndPersist(name: cacheName, in: cacheDir, now: now)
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
