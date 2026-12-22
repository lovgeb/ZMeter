import Foundation

public struct AutoClawSummary: Sendable {
    /// day key ("yyyy-MM-dd", local) → lowercased raw model id → usage
    public var daily: DailyUsageTable = [:]
    public var lastActivity: Date?
    /// Newest transcript-file mtime. A run can stretch far past the active
    /// window between model calls (long tool executions) while still
    /// appending entries, so the write time is a second, more responsive
    /// "working now" signal.
    public var lastWrite: Date?
    /// nil when no usage landed in the current local hour.
    public var currentHour: ReaderHourStats?
}

extension AutoClawSummary: ReaderUsageSummary {}

/// AutoClaw embeds a pi runtime that records per-step usage in
/// `~/Library/Application Support/AutoClaw*/accounts/<hash>/runtime/traces/
/// <run>/transcript-<runId>.jsonl`: each committed `assistant` entry carries
/// a usage object (input/output/cacheRead/cacheWrite) and a UTC ISO
/// timestamp. tokscale does not know this format, so ZMeter parses it
/// directly and merges the result into the snapshot as the separate
/// "autoclaw" client.
///
/// Read transcripts, never the sibling `trace-<runId>.jsonl`: the trace file
/// is only flushed when the run finishes, so an in-progress run would be
/// invisible to both the token totals and the "working now" signals
/// (transcripts are written live and are a superset of the trace entries).
public final class AutoClawReader {
    public static let shared = AutoClawReader()
    public static let clientID = "autoclaw"
    /// A run within this window counts the agent as "working now".
    public static let activeWindow: TimeInterval = 15 * 60

    private struct CachedFile: Codable, CachedTranscriptEntry {
        var mtime: Double
        var size: Int
        var offset: UInt64
        var daily: DailyUsageTable
        var last: Double?
        var hourTokens: Int
        var hourMessages: Int
        var hourStamp: String
    }

    private static let assistantNeedle = Data("\"assistant\"".utf8)
    private static let usageNeedle = Data("\"usage\"".utf8)

    private let queue = DispatchQueue(label: "zmeter.autoclaw", qos: .utility)
    private let customTraceRoots: [URL]?
    private let cacheName: String?
    private let cacheDir: URL
    private var cache: PartitionedDictionaryCache<CachedFile>
    private var cacheLoaded = false

    private let dates = ReaderDateParsers()

    public init(
        traceRoots: [URL]? = nil,
        cacheName: String? = "autoclaw-v1.json",
        cacheDir: URL = ReaderDiskCache.cacheDir,
        coldThrottleInterval: TimeInterval = ReaderDiskCache.defaultColdThrottleInterval
    ) {
        customTraceRoots = traceRoots
        self.cacheName = cacheName
        self.cacheDir = cacheDir
        cache = PartitionedDictionaryCache(coldThrottleInterval: coldThrottleInterval)
    }

    private static func activityDate(for entry: CachedFile) -> Date {
        Date(timeIntervalSince1970: max(entry.mtime, entry.last ?? entry.mtime))
    }

    private var traceRoots: [URL] {
        if let customTraceRoots { return customTraceRoots }
        let support = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support")
        return ["AutoClaw", "AutoClaw-official"].map {
            support.appending(component: $0).appending(component: "accounts")
        }
    }

    public func summary(completion: @escaping (AutoClawSummary) -> Void) {
        queue.async {
            completion(self.summarySync())
        }
    }

    public func summarySync() -> AutoClawSummary {
        let now = Date()
        if !cacheLoaded {
            cacheLoaded = true
            if let cacheName {
                cache.load(name: cacheName, in: cacheDir, now: now, activityDate: Self.activityDate(for:))
            }
        }

        let calendar = Calendar.current
        dates.syncTimeZone(calendar.timeZone)

        let nowHourStamp = dates.hourStamp(for: now)
        let hourStart = calendar.dateInterval(of: .hour, for: now)?.start ?? now
        let cacheWindow = TranscriptCacheWindow(hourStart: hourStart, nowHourStamp: nowHourStamp)

        var merged = AutoClawSummary()
        var seenPaths = Set<String>()
        var updatedPaths = Set<String>()
        let fm = FileManager.default

        for root in traceRoots {
            guard let accountDirs = try? fm.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
            ) else { continue }
            for account in accountDirs {
                let traces = account.appending(path: "runtime/traces")
                guard let runDirs = try? fm.contentsOfDirectory(
                    at: traces, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
                ) else { continue }
                for run in runDirs {
                    guard let files = try? fm.contentsOfDirectory(
                        at: run,
                        includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                        options: .skipsHiddenFiles
                    ) else { continue }
                    for file in files where file.lastPathComponent.hasPrefix("transcript-") {
                        let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                        let mtime = values?.contentModificationDate ?? .distantPast
                        let mtimeSec = mtime.timeIntervalSince1970
                        let size = values?.fileSize ?? 0
                        let key = file.path(percentEncoded: false)
                        seenPaths.insert(key)

                        let stat = TranscriptFileStat(mtime: mtime, size: size)
                        let existingEntry = cache[key]
                        guard let resolved = ReaderTranscriptCache.resolve(
                            cached: existingEntry,
                            stat: stat,
                            window: cacheWindow,
                            parse: { existing in
                                tailParse(
                                    file,
                                    existing: existing,
                                    mtimeSec: mtimeSec,
                                    size: size,
                                    now: now,
                                    nowHourStamp: nowHourStamp,
                                    calendar: calendar
                                )
                            }
                        ) else { continue }
                        if resolved.updated {
                            cache.set(
                                resolved.entry,
                                forKey: key,
                                wasCached: existingEntry != nil,
                                now: now,
                                activityDate: Self.activityDate(for:)
                            )
                            updatedPaths.insert(key)
                        }

                        merged.merge(resolved.entry, mtime: mtime, nowHourStamp: nowHourStamp)
                    }
                }
            }
        }

        cache.prune(keeping: seenPaths)
        cache.compactStaleHot(now: now, recentlyUpdated: updatedPaths, activityDate: Self.activityDate(for:))
        if let cacheName {
            cache.persistIfNeeded(name: cacheName, in: cacheDir, now: now)
        }

        return merged
    }

    private func tailParse(
        _ file: URL,
        existing: CachedFile?,
        mtimeSec: Double,
        size: Int,
        now: Date,
        nowHourStamp: String,
        calendar: Calendar
    ) -> CachedFile? {
        var daily = existing?.daily ?? [:]
        var lastSec = existing?.last
        var hourTokens = (existing?.hourStamp == nowHourStamp) ? (existing?.hourTokens ?? 0) : 0
        var hourMessages = (existing?.hourStamp == nowHourStamp) ? (existing?.hourMessages ?? 0) : 0
        let startOffset = existing?.offset ?? 0

        let newOffset: UInt64
        do {
            newOffset = try JSONLStream.forEachLine(in: file, fromOffset: startOffset) { lineData in
                guard lineData.range(of: Self.assistantNeedle) != nil,
                      lineData.range(of: Self.usageNeedle) != nil else
                {
                    return true
                }
                guard let entry = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any] else {
                    return false
                }
                guard entry["entryType"] as? String == "assistant",
                      let payload = entry["payload"] as? [String: Any],
                      let body = payload["data"] as? [String: Any],
                      let usage = body["usage"] as? [String: Any],
                      let ts = entry["committedAt"] as? String,
                      let date = dates.parseISO8601(ts) else
                {
                    return true
                }

                let input = SafeNumerics.clampNonNegative((usage["input"] as? NSNumber)?.intValue ?? 0)
                let output = SafeNumerics.clampNonNegative((usage["output"] as? NSNumber)?.intValue ?? 0)
                let cacheRead = SafeNumerics.clampNonNegative((usage["cacheRead"] as? NSNumber)?.intValue ?? 0)
                let cacheWrite = SafeNumerics.clampNonNegative((usage["cacheWrite"] as? NSNumber)?.intValue ?? 0)
                let step = SafeNumerics.sumSaturating(input, output, cacheRead, cacheWrite)
                let rawModel = ((body["model"] as? [String: Any])?["model"] as? String)
                    .flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"

                let dayKey = dates.dayKey(for: date)
                let row = DayModelUsage(
                    messages: 1,
                    input: input,
                    output: output,
                    cacheRead: cacheRead,
                    cacheWrite: cacheWrite,
                    reasoning: 0
                )
                daily[dayKey, default: [:]][rawModel.lowercased(), default: DayModelUsage()].add(row)

                let tsSec = date.timeIntervalSince1970
                if tsSec > (lastSec ?? -Double.infinity) {
                    lastSec = tsSec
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

        return CachedFile(
            mtime: mtimeSec,
            size: size,
            offset: newOffset,
            daily: daily,
            last: lastSec,
            hourTokens: hourTokens,
            hourMessages: hourMessages,
            hourStamp: nowHourStamp
        )
    }
}
