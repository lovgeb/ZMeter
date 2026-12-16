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

    private static let usageNeedle = Data("\"usage\"".utf8)

    private let queue = DispatchQueue(label: "zmeter.omp", qos: .utility)
    private let customSessionRoot: URL?
    private var cache: [String: (mtime: Date, size: Int, latest: LatestReply?)] = [:]

    private let iso: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private let isoWithoutFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    init(sessionRoot: URL? = nil) {
        self.customSessionRoot = sessionRoot
    }

    private var sessionRoot: URL {
        customSessionRoot ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".omp/agent/sessions")
    }

    func summary(completion: @escaping (OmpSummary) -> Void) {
        queue.async {
            completion(self.summarySync())
        }
    }

    func summarySync() -> OmpSummary {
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

        var candidates: [(url: URL, mtime: Date, size: Int)] = []
        var activeKeys = Set<String>()
        for case let file as URL in enumerator where file.pathExtension == "jsonl" {
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let mtime = values?.contentModificationDate ?? .distantPast
            guard mtime >= cutoff else { continue }
            let size = values?.fileSize ?? 0
            activeKeys.insert(file.path)
            candidates.append((file, mtime, size))
        }
        candidates.sort { $0.mtime > $1.mtime }

        var latestReplies: [LatestReply] = []
        var newestReplyDate: Date?
        for item in candidates {
            if let anchor = newestReplyDate, item.mtime < anchor.addingTimeInterval(-Self.liveWindow) {
                break
            }
            let key = item.url.path
            let latest: LatestReply?
            if let cached = cache[key], cached.mtime == item.mtime, cached.size == item.size {
                latest = cached.latest
            } else {
                do {
                    let parsed = try parse(item.url, iso: iso, isoWithoutFraction: isoWithoutFraction)
                    cache[key] = (item.mtime, item.size, parsed)
                    latest = parsed
                } catch {
                    latest = cache[key]?.latest
                }
            }
            if let latest {
                latestReplies.append(latest)
                if newestReplyDate == nil || latest.date > newestReplyDate! {
                    newestReplyDate = latest.date
                }
            }
        }
        cache = cache.filter { activeKeys.contains($0.key) && $0.value.mtime >= cutoff }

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

    private func parse(
        _ file: URL,
        iso: ISO8601DateFormatter,
        isoWithoutFraction: ISO8601DateFormatter
    ) throws -> LatestReply? {
        // the session's newest reply that spent tokens names the model it
        // runs now; web-search calls log zero-token entries under the
        // search engine's name ("brave", "exa", …), which are not models
        var result: LatestReply?
        try JSONLStream.forEachLineReversed(in: file) { lineData in
            guard lineData.range(of: Self.usageNeedle) != nil,
                  let root = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any],
                  let stamp = root["timestamp"] as? String,
                  let date = iso.date(from: stamp) ?? isoWithoutFraction.date(from: stamp),
                  let message = root["message"] as? [String: Any],
                  let model = message["model"] as? String,
                  let usage = message["usage"] as? [String: Any] else {
                return false
            }
            let tokens = ["input", "output", "cacheRead", "cacheWrite"]
                .reduce(0) { $0 + (usage[$1] as? Int ?? 0) }
            if tokens > 0 {
                result = (date, model)
                return true
            }
            return false
        }
        return result
    }
}
