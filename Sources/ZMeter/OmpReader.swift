import Foundation

/// Oh My Pi's session JSONL names the model every reply ran on, while
/// tokscale's omp aggregation only carries token totals. ZMeter parses the
/// sessions to tell the working card what an omp session is running now.
struct OmpSummary {
    /// what the most recent sessions run, newest first: each session's
    /// latest token-spending reply, over sessions within `liveWindow` of
    /// the newest reply anywhere. omp switches models mid-session, so
    /// today's token leaders say little about the model running now
    var liveModels: [String] = []
}

final class OmpReader {
    static let shared = OmpReader()
    static let clientID = "omp"
    /// A main session and its advisor/subagents reply in interleaved
    /// bursts; sessions whose latest reply falls this close to the newest
    /// one count as running together.
    static let liveWindow: TimeInterval = 15 * 60

    private typealias LatestReply = (date: Date, model: String)

    private let queue = DispatchQueue(label: "zmeter.omp", qos: .utility)
    private var cache: [String: (mtime: Date, size: Int, latest: LatestReply?)] = [:]

    private var sessionRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".omp/agent/sessions")
    }

    func summary(completion: @escaping (OmpSummary) -> Void) {
        queue.async {
            completion(self.summarySync())
        }
    }

    private func summarySync() -> OmpSummary {
        var merged = OmpSummary()
        // a session file's last-modified date bounds its content dates, so
        // files untouched for over a month cannot name a model running now
        let cutoff = Date().addingTimeInterval(-32 * 86400)
        // advisor and subagent sessions live inside their parent session's
        // folder (a subagent's own advisor one level deeper still); a
        // top-level-only scan would miss the models they run
        guard let enumerator = FileManager.default.enumerator(
            at: sessionRoot, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: .skipsHiddenFiles
        ) else { return merged }

        var latestReplies: [LatestReply] = []
        for case let file as URL in enumerator where file.pathExtension == "jsonl" {
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let mtime = values?.contentModificationDate ?? .distantPast
            guard mtime >= cutoff else { continue }
            let size = values?.fileSize ?? 0
            let key = file.path
            if let cached = cache[key], cached.mtime == mtime, cached.size == size {
                if let latest = cached.latest {
                    latestReplies.append(latest)
                }
            } else {
                let latest = parse(file)
                cache[key] = (mtime, size, latest)
                if let latest {
                    latestReplies.append(latest)
                }
            }
        }

        if let newest = latestReplies.map({ $0.date }).max() {
            var seen = Set<String>()
            merged.liveModels = latestReplies
                .filter { newest.timeIntervalSince($0.date) <= Self.liveWindow }
                .sorted { $0.date > $1.date }
                .map { $0.model }
                .filter { seen.insert($0).inserted }
        }
        return merged
    }

    private func parse(_ file: URL) -> LatestReply? {
        guard let content = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoWithoutFraction = ISO8601DateFormatter()

        // session lines carry a UTC ISO timestamp at the root; the
        // model/usage pair lives inside the `message` object
        func decode(_ line: Substring) -> (root: [String: Any], date: Date)? {
            guard let data = line.data(using: .utf8),
                  let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let stamp = root["timestamp"] as? String,
                  let date = iso.date(from: stamp) ?? isoWithoutFraction.date(from: stamp) else { return nil }
            return (root, date)
        }

        let lines = content.split(separator: "\n")
        // the session's newest reply that spent tokens names the model it
        // runs now; web-search calls log zero-token entries under the
        // search engine's name ("brave", "exa", …), which are not models
        for line in lines.reversed() where line.contains("\"usage\"") {
            guard let entry = decode(line),
                  let message = entry.root["message"] as? [String: Any],
                  let model = message["model"] as? String,
                  let usage = message["usage"] as? [String: Any] else { continue }
            let tokens = ["input", "output", "cacheRead", "cacheWrite"]
                .reduce(0) { $0 + (usage[$1] as? Int ?? 0) }
            if tokens > 0 {
                return (entry.date, model)
            }
        }
        return nil
    }
}
