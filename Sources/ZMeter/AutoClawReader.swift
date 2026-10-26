import Foundation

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
struct AutoClawModelUse {
    var tokens = 0
    var messages = 0
    var input = 0
    var output = 0
    var cacheRead = 0
}

struct AutoClawDayStats {
    var tokens = 0
    var messages = 0
    var input = 0
    var output = 0
    var cacheRead = 0
    /// usage per reported model, feeding the model-name line and the
    /// monthly export's agent × model detail
    var models: [String: AutoClawModelUse] = [:]
}

/// Activity in the current local hour. tokscale's hourly split cannot see
/// this client, so the working-now card's "this hour" line is counted here.
struct AutoClawHourStats {
    var tokens = 0
    var messages = 0
}

struct AutoClawSummary {
    var daily: [String: AutoClawDayStats] = [:]
    var lastActivity: Date?
    /// Newest transcript-file mtime. A run can stretch far past the active
    /// window between model calls (long tool executions) while still
    /// appending entries, so the write time is a second, more responsive
    /// "working now" signal.
    var lastWrite: Date?
    /// nil when no usage landed in the current local hour.
    var currentHour: AutoClawHourStats?

    func bucket(for key: String) -> AutoClawDayStats { daily[key] ?? AutoClawDayStats() }
    var allTokens: Int { daily.values.reduce(0) { $0 + $1.tokens } }
}

final class AutoClawReader {
    static let shared = AutoClawReader()
    static let clientID = "autoclaw"
    /// A run within this window counts the agent as "working now".
    static let activeWindow: TimeInterval = 15 * 60

    private let queue = DispatchQueue(label: "zmeter.autoclaw", qos: .utility)
    private var cache: [String: (mtime: Date, size: Int, daily: [String: AutoClawDayStats],
                                 last: Date?, hour: AutoClawHourStats?, hourStamp: String)] = [:]

    private var traceRoots: [URL] {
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

    private func summarySync() -> AutoClawSummary {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = calendar.timeZone

        var merged = AutoClawSummary()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let hourFormatter = DateFormatter()
        hourFormatter.dateFormat = "yyyy-MM-dd HH"
        hourFormatter.timeZone = calendar.timeZone

        let now = Date()
        let nowHourStamp = hourFormatter.string(from: now)

        for root in traceRoots {
            guard let accountDirs = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
            ) else { continue }
            for account in accountDirs {
                let traces = account.appendingPathComponent("runtime/traces")
                guard let runDirs = try? FileManager.default.contentsOfDirectory(
                    at: traces, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles
                ) else { continue }
                for run in runDirs {
                    guard let files = try? FileManager.default.contentsOfDirectory(
                        at: run, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey], options: .skipsHiddenFiles
                    ) else { continue }
                    for file in files where file.lastPathComponent.hasPrefix("transcript-") {
                        let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                        let mtime = values?.contentModificationDate ?? .distantPast
                        let size = values?.fileSize ?? 0
                        let key = file.path

                        // ignore files untouched since yesterday: they cannot
                        // hold today's usage, and their history is cached
                        let dayStart = calendar.startOfDay(for: now)
                        if mtime < dayStart, let cached = cache[key], cached.mtime == mtime, cached.size == size {
                            merge(cached.daily, hour: nil, last: cached.last, mtime: mtime, into: &merged)
                            continue
                        }

                        var daily: [String: AutoClawDayStats] = [:]
                        var last: Date?
                        var hour: AutoClawHourStats?
                        var hourStamp = ""
                        if let cached = cache[key], cached.mtime == mtime, cached.size == size {
                            daily = cached.daily
                            last = cached.last
                            hour = cached.hour
                            hourStamp = cached.hourStamp
                        } else if let content = try? String(contentsOf: file, encoding: .utf8) {
                            for line in content.split(separator: "\n") {
                                guard let data = line.data(using: .utf8),
                                      let entry = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                                      entry["entryType"] as? String == "assistant",
                                      let payload = entry["payload"] as? [String: Any],
                                      let body = payload["data"] as? [String: Any],
                                      let usage = body["usage"] as? [String: Any],
                                      let ts = entry["committedAt"] as? String else { continue }
                                let date = iso.date(from: ts) ?? isoFormatterWithoutFraction.date(from: ts)
                                guard let date else { continue }
                                if date > (last ?? .distantPast) { last = date }
                                let dayKey = formatter.string(from: date)
                                var stat = daily[dayKey] ?? AutoClawDayStats()
                                let input = usage["input"] as? Int ?? 0
                                let output = usage["output"] as? Int ?? 0
                                let cacheRead = usage["cacheRead"] as? Int ?? 0
                                let cacheWrite = usage["cacheWrite"] as? Int ?? 0
                                let step = input + output + cacheRead + cacheWrite
                                stat.input += input
                                stat.output += output
                                stat.cacheRead += cacheRead
                                stat.tokens += step
                                stat.messages += 1
                                if let model = body["model"] as? [String: Any],
                                   let modelID = model["model"] as? String {
                                    var use = stat.models[modelID] ?? AutoClawModelUse()
                                    use.tokens += step
                                    use.messages += 1
                                    use.input += input
                                    use.output += output
                                    use.cacheRead += cacheRead
                                    stat.models[modelID] = use
                                }
                                daily[dayKey] = stat
                                if calendar.isDate(date, equalTo: now, toGranularity: .hour) {
                                    var current = hour ?? AutoClawHourStats()
                                    current.tokens += step
                                    current.messages += 1
                                    hour = current
                                }
                            }
                            // the cached hour stat is only valid for the hour
                            // it was parsed in; merge() drops stale stamps
                            hourStamp = nowHourStamp
                            cache[key] = (mtime, size, daily, last, hour, hourStamp)
                        }

                        merge(daily, hour: hourStamp == nowHourStamp ? hour : nil,
                              last: last, mtime: mtime, into: &merged)
                    }
                }
            }
        }
        return merged
    }

    private var isoFormatterWithoutFraction: ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }

    private func merge(_ daily: [String: AutoClawDayStats], hour: AutoClawHourStats?, last: Date?, mtime: Date,
                       into summary: inout AutoClawSummary) {
        for (key, stat) in daily {
            var target = summary.daily[key] ?? AutoClawDayStats()
            target.tokens += stat.tokens
            target.messages += stat.messages
            target.input += stat.input
            target.output += stat.output
            target.cacheRead += stat.cacheRead
            for (model, use) in stat.models {
                var merged = target.models[model] ?? AutoClawModelUse()
                merged.tokens += use.tokens
                merged.messages += use.messages
                merged.input += use.input
                merged.output += use.output
                merged.cacheRead += use.cacheRead
                target.models[model] = merged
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
