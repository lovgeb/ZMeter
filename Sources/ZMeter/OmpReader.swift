import Foundation

/// Oh My Pi routes some requests through the Antigravity provider
/// (`provider: "google-antigravity"` in its session JSONL), and tokscale's
/// omp aggregation merges those tokens into the plain model ids. This reader
/// parses the sessions directly so ZMeter can split the Antigravity-routed
/// usage out as separate `antigravity/<model>` entries.
struct OmpRouteUsage {
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0

    var tokens: Int { input + output + cacheRead + cacheWrite }

    mutating func add(_ other: OmpRouteUsage) {
        input += other.input
        output += other.output
        cacheRead += other.cacheRead
        cacheWrite += other.cacheWrite
    }
}

struct OmpAntigravitySummary {
    /// date → model (without prefix) → usage breakdown
    var daily: [String: [String: OmpRouteUsage]] = [:]

    func tokens(for date: String, model: String) -> Int { daily[date]?[model]?.tokens ?? 0 }
}

final class OmpReader {
    static let shared = OmpReader()
    static let routePrefix = "antigravity/"
    private static let provider = "google-antigravity"

    private let queue = DispatchQueue(label: "zmeter.omp", qos: .utility)
    private var cache: [String: (mtime: Date, size: Int, daily: [String: [String: OmpRouteUsage]])] = [:]

    private var sessionRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".omp/agent/sessions")
    }

    func summary(completion: @escaping (OmpAntigravitySummary) -> Void) {
        queue.async {
            completion(self.summarySync())
        }
    }

    private func summarySync() -> OmpAntigravitySummary {
        var merged = OmpAntigravitySummary()
        // a session file's last-modified date bounds its content dates, so
        // files untouched for over a month cannot hold 30-day-window usage
        let cutoff = Date().addingTimeInterval(-32 * 86400)
        guard let projectDirs = try? FileManager.default.contentsOfDirectory(
            at: sessionRoot, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        ) else { return merged }

        for project in projectDirs {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: project, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey], options: .skipsHiddenFiles
            ) else { continue }
            for file in files where file.pathExtension == "jsonl" {
                let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                let mtime = values?.contentModificationDate ?? .distantPast
                guard mtime >= cutoff else { continue }
                let size = values?.fileSize ?? 0
                let key = file.path
                var daily: [String: [String: OmpRouteUsage]]
                if let cached = cache[key], cached.mtime == mtime, cached.size == size {
                    daily = cached.daily
                } else {
                    daily = parse(file)
                    cache[key] = (mtime, size, daily)
                }
                for (date, models) in daily {
                    for (model, usage) in models {
                        merged.daily[date, default: [:]][model, default: OmpRouteUsage()].add(usage)
                    }
                }
            }
        }
        return merged
    }

    private func parse(_ file: URL) -> [String: [String: OmpRouteUsage]] {
        var daily: [String: [String: OmpRouteUsage]] = [:]
        guard let content = try? String(contentsOf: file, encoding: .utf8) else { return daily }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = .current

        for line in content.split(separator: "\n") {
            // cheap pre-filter before JSON parsing
            guard line.contains(Self.provider) else { continue }
            guard let data = line.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data) else { continue }
            // session lines carry the ISO timestamp at the root; the
            // provider/model/usage triple lives inside the `message` object
            let day = (root as? [String: Any]).flatMap { $0["timestamp"] as? String }
                .map { String($0.prefix(10)) }
            guard let day, formatter.date(from: day) != nil else { continue }
            harvest(root, day: day, into: &daily)
        }
        return daily
    }

    private func harvest(_ node: Any, day: String, into daily: inout [String: [String: OmpRouteUsage]]) {
        if let dict = node as? [String: Any] {
            if dict["provider"] as? String == Self.provider,
               let usage = dict["usage"] as? [String: Any],
               let model = dict["model"] as? String {
                // reasoningTokens is a subset of output (omp's totalTokens
                // excludes it), so it stays out of the breakdown
                let parsed = OmpRouteUsage(
                    input: usage["input"] as? Int ?? 0,
                    output: usage["output"] as? Int ?? 0,
                    cacheRead: usage["cacheRead"] as? Int ?? 0,
                    cacheWrite: usage["cacheWrite"] as? Int ?? 0
                )
                if parsed.tokens > 0 {
                    daily[day, default: [:]][model, default: OmpRouteUsage()].add(parsed)
                }
            }
            for value in dict.values {
                harvest(value, day: day, into: &daily)
            }
        } else if let array = node as? [Any] {
            for value in array {
                harvest(value, day: day, into: &daily)
            }
        }
    }
}
