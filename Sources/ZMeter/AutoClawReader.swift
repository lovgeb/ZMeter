import Foundation

/// Activity in the current local hour. tokscale's hourly split cannot see
/// this client, so the working-now card's "this hour" line is counted here.
struct AutoClawHourStats: Equatable {
    var tokens = 0
    var messages = 0
}

struct AutoClawSummary {
    /// day key ("yyyy-MM-dd", local) → lowercased raw model id → usage
    var daily: [String: [String: DayModelUsage]] = [:]
    var lastActivity: Date?
    /// Newest transcript-file mtime. A run can stretch far past the active
    /// window between model calls (long tool executions) while still
    /// appending entries, so the write time is a second, more responsive
    /// "working now" signal.
    var lastWrite: Date?
    /// nil when no usage landed in the current local hour.
    var currentHour: AutoClawHourStats?

    var allTokens: Int {
        daily.values.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.tokens } }
    }
}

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
final class AutoClawReader {
    static let shared = AutoClawReader()
    static let clientID = "autoclaw"
    /// A run within this window counts the agent as "working now".
    static let activeWindow: TimeInterval = 15 * 60

    private struct CachedFile: Codable {
        var mtime: Double
        var size: Int
        var offset: UInt64
        var daily: [String: [String: DayModelUsage]]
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
    private var cache: [String: CachedFile] = [:]
    private var cacheLoaded = false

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

    private let isoWithFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private let isoWithoutFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    init(traceRoots: [URL]? = nil, cacheName: String? = "autoclaw-v1.json") {
        self.customTraceRoots = traceRoots
        self.cacheName = cacheName
    }

    private var traceRoots: [URL] {
        if let customTraceRoots { return customTraceRoots }
        let support = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support")
        return ["AutoClaw", "AutoClaw-official"].map {
            support.appendingPathComponent($0).appendingPathComponent("accounts")
        }
    }

    func summary(completion: @escaping (AutoClawSummary) -> Void) {
        queue.async {
            completion(self.summarySync())
        }
    }

    func summarySync() -> AutoClawSummary {
        if !cacheLoaded {
            cacheLoaded = true
            if let cacheName,
               let loaded = ReaderDiskCache.load([String: CachedFile].self, name: cacheName) {
                cache = loaded
            }
        }

        let calendar = Calendar.current
        dayFormatter.timeZone = calendar.timeZone
        hourFormatter.timeZone = calendar.timeZone

        let now = Date()
        let nowHourStamp = hourFormatter.string(from: now)
        let hourStart = calendar.dateInterval(of: .hour, for: now)?.start ?? now

        var merged = AutoClawSummary()
        var seenPaths = Set<String>()
        var dirty = false
        let fm = FileManager.default

        for root in traceRoots {
            guard let accountDirs = try? fm.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
            ) else { continue }
            for account in accountDirs {
                let traces = account.appendingPathComponent("runtime/traces")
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
                        let key = file.path
                        seenPaths.insert(key)

                        let entry: CachedFile
                        if let cached = cache[key],
                           cached.mtime == mtimeSec,
                           cached.size == size,
                           size >= 0,
                           cached.offset == UInt64(size),
                           !(mtime >= hourStart && cached.hourStamp != nowHourStamp) {
                            entry = cached
                        } else if let cached = cache[key],
                                  size >= 0,
                                  UInt64(size) > cached.offset,
                                  cached.offset > 0 {
                            if let parsed = tailParse(
                                file,
                                existing: cached,
                                mtimeSec: mtimeSec,
                                size: size,
                                now: now,
                                nowHourStamp: nowHourStamp,
                                calendar: calendar,
                                dayFormatter: dayFormatter,
                                isoWithFraction: isoWithFraction,
                                isoWithoutFraction: isoWithoutFraction
                            ) {
                                entry = parsed
                                cache[key] = parsed
                                dirty = true
                            } else {
                                entry = cached
                            }
                        } else {
                            if let parsed = tailParse(
                                file,
                                existing: nil,
                                mtimeSec: mtimeSec,
                                size: size,
                                now: now,
                                nowHourStamp: nowHourStamp,
                                calendar: calendar,
                                dayFormatter: dayFormatter,
                                isoWithFraction: isoWithFraction,
                                isoWithoutFraction: isoWithoutFraction
                            ) {
                                entry = parsed
                                cache[key] = parsed
                                dirty = true
                            } else if let cached = cache[key] {
                                entry = cached
                            } else {
                                continue
                            }
                        }

                        let hour: AutoClawHourStats? = (entry.hourStamp == nowHourStamp && entry.hourTokens > 0)
                            ? AutoClawHourStats(tokens: entry.hourTokens, messages: entry.hourMessages)
                            : nil
                        let last = entry.last.map { Date(timeIntervalSince1970: $0) }
                        merge(entry.daily, hour: hour, last: last, mtime: mtime, into: &merged)
                    }
                }
            }
        }

        for key in cache.keys where !seenPaths.contains(key) {
            cache.removeValue(forKey: key)
            dirty = true
        }

        if dirty, let cacheName {
            ReaderDiskCache.save(cache, name: cacheName)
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
        calendar: Calendar,
        dayFormatter: DateFormatter,
        isoWithFraction: ISO8601DateFormatter,
        isoWithoutFraction: ISO8601DateFormatter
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
                      lineData.range(of: Self.usageNeedle) != nil else {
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
                      let date = isoWithFraction.date(from: ts) ?? isoWithoutFraction.date(from: ts) else {
                    return true
                }

                let input = max(0, (usage["input"] as? NSNumber)?.intValue ?? 0)
                let output = max(0, (usage["output"] as? NSNumber)?.intValue ?? 0)
                let cacheRead = max(0, (usage["cacheRead"] as? NSNumber)?.intValue ?? 0)
                let cacheWrite = max(0, (usage["cacheWrite"] as? NSNumber)?.intValue ?? 0)
                let step = input + output + cacheRead + cacheWrite
                let rawModel = ((body["model"] as? [String: Any])?["model"] as? String)
                    .flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"

                let dayKey = dayFormatter.string(from: date)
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
                    hourTokens += step
                    hourMessages += 1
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

    private func merge(
        _ daily: [String: [String: DayModelUsage]],
        hour: AutoClawHourStats?,
        last: Date?,
        mtime: Date,
        into summary: inout AutoClawSummary
    ) {
        for (key, models) in daily {
            var target = summary.daily[key] ?? [:]
            for (model, usage) in models {
                target[model, default: DayModelUsage()].add(usage)
            }
            summary.daily[key] = target
        }
        if let hour {
            var current = summary.currentHour ?? AutoClawHourStats()
            current.tokens += hour.tokens
            current.messages += hour.messages
            summary.currentHour = current
        }
        if let last, last > (summary.lastActivity ?? .distantPast) {
            summary.lastActivity = last
        }
        if mtime > (summary.lastWrite ?? .distantPast) {
            summary.lastWrite = mtime
        }
    }
}
