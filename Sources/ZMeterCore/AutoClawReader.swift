import Foundation

public struct AutoClawSummary: Equatable, Sendable {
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
        cache.loadTranscriptIfNeeded(name: cacheName, in: cacheDir, now: now)
        let cacheWindow = TranscriptCacheWindow.current(using: dates, now: now)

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
                        let size = values?.fileSize ?? 0
                        let key = file.path(percentEncoded: false)
                        seenPaths.insert(key)

                        let stat = TranscriptFileStat(mtime: mtime, size: size)
                        guard let entry = cache.resolveTranscript(
                            key: key,
                            stat: stat,
                            window: cacheWindow,
                            updatedKeys: &updatedPaths,
                            parse: { tailParse(file, existing: $0, stat: stat, window: cacheWindow) }
                        ) else { continue }

                        merged.merge(entry, mtime: mtime, nowHourStamp: cacheWindow.nowHourStamp)
                    }
                }
            }
        }

        cache.finishTranscriptSync(
            keeping: seenPaths, updatedKeys: updatedPaths, name: cacheName, in: cacheDir, now: now
        )
        return merged
    }

    private func tailParse(
        _ file: URL,
        existing: CachedFile?,
        stat: TranscriptFileStat,
        window: TranscriptCacheWindow
    ) -> CachedFile? {
        guard let result = TranscriptTailParser(dates: dates).parse(
            file,
            existing: existing,
            window: window,
            prefilter: { $0.range(of: Self.assistantNeedle) != nil && $0.range(of: Self.usageNeedle) != nil },
            extract: { entry in
                guard entry["entryType"] as? String == "assistant" else { return nil }
                let body = (entry["payload"] as? [String: Any])?["data"] as? [String: Any]
                guard let body, let usage = body["usage"] as? [String: Any] else { return nil }
                let date = (entry["committedAt"] as? String).flatMap(dates.parseISO8601)
                guard let date else { return nil }

                let input = SafeNumerics.clampNonNegative((usage["input"] as? NSNumber)?.intValue ?? 0)
                let output = SafeNumerics.clampNonNegative((usage["output"] as? NSNumber)?.intValue ?? 0)
                let cacheRead = SafeNumerics.clampNonNegative((usage["cacheRead"] as? NSNumber)?.intValue ?? 0)
                let cacheWrite = SafeNumerics.clampNonNegative((usage["cacheWrite"] as? NSNumber)?.intValue ?? 0)
                let rawModel = ((body["model"] as? [String: Any])?["model"] as? String)
                    .flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
                let row = DayModelUsage(
                    messages: 1, input: input, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite
                )
                return TranscriptTailRecord(date: date, rawModel: rawModel, usage: row)
            }
        ) else { return nil }

        return CachedFile(
            mtime: stat.mtimeSec, size: stat.size, offset: result.offset, daily: result.daily,
            last: result.last, hourTokens: result.hourTokens, hourMessages: result.hourMessages,
            hourStamp: result.hourStamp
        )
    }
}
