import Foundation

/// Oh My Pi's session JSONL names the model every reply ran on, while
/// tokscale's omp aggregation only carries token totals. ZMeter parses the
/// sessions to tell the working card what an omp session is running now.
public struct OmpSummary: Equatable, Sendable {
    /// what the most recent sessions run, newest first: each session's
    /// latest token-spending reply, over sessions within `liveWindow` of
    /// the newest reply anywhere. omp switches models mid-session, so
    /// today's token leaders say little about the model running now
    public var liveModels: [String]

    public init(liveModels: [String] = []) {
        self.liveModels = liveModels
    }
}

public struct OmpScanStats: Equatable, Sendable {
    public var directoriesVisited = 0
    public var directoriesPruned = 0
    public var filesStatted = 0
    public var filesParsed = 0
    public var cachedPathsRestatted = 0

    public init(
        directoriesVisited: Int = 0,
        directoriesPruned: Int = 0,
        filesStatted: Int = 0,
        filesParsed: Int = 0,
        cachedPathsRestatted: Int = 0
    ) {
        self.directoriesVisited = directoriesVisited
        self.directoriesPruned = directoriesPruned
        self.filesStatted = filesStatted
        self.filesParsed = filesParsed
        self.cachedPathsRestatted = cachedPathsRestatted
    }
}

public final class OmpReader: @unchecked Sendable {
    public static let shared = OmpReader()
    public static let clientID = "omp"
    /// A main session and its advisor/subagents reply in interleaved
    /// bursts; sessions whose latest reply falls this close to the newest
    /// one count as running together.
    public static let liveWindow: TimeInterval = 15 * 60

    private struct LatestReply {
        let date: Date
        let model: String
    }

    private struct CacheEntry {
        let mtime: Date
        let size: Int
        let latest: LatestReply?
    }

    private struct Candidate {
        let url: URL
        let key: String
        let mtime: Date
        let size: Int
    }

    private static let usageNeedle = Data("\"usage\"".utf8)

    private let queue = DispatchQueue(label: "zmeter.omp", qos: .utility)
    private let stateLock = NSLock()
    private let customSessionRoot: URL?
    private let now: () -> Date
    private let onSessionRootStat: (@Sendable (URL) -> Void)?
    private var cache: [String: CacheEntry] = [:]
    private var retryKeys = Set<String>()
    private var storedLastScanStats = OmpScanStats()
    private var storedHadReadError = false
    private var storedScanCount = 0
    private var storedLastCheckedRootMtime: Date?

    private let dates = ReaderDateParsers()

    public init(sessionRoot: URL? = nil, now: @escaping () -> Date = Date.init) {
        customSessionRoot = sessionRoot
        self.now = now
        onSessionRootStat = nil
    }

    init(
        sessionRoot: URL? = nil,
        now: @escaping () -> Date = Date.init,
        onSessionRootStat: @escaping @Sendable (URL) -> Void
    ) {
        customSessionRoot = sessionRoot
        self.now = now
        self.onSessionRootStat = onSessionRootStat
    }

    public static var defaultSessionRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".omp/agent/sessions")
    }

    private var sessionRoot: URL {
        customSessionRoot ?? Self.defaultSessionRoot
    }

    public var lastScanStats: OmpScanStats {
        stateLock.lock()
        defer { stateLock.unlock() }
        return storedLastScanStats
    }

    public var hadReadErrorOnLastScan: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return storedHadReadError
    }

    public var scanCount: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return storedScanCount
    }

    public func sessionRootModificationDate() -> Date? {
        let root = sessionRoot
        onSessionRootStat?(root)
        let attrs = try? FileManager.default.attributesOfItem(atPath: root.path(percentEncoded: false))
        return attrs?[.modificationDate] as? Date
    }

    public func summary(completion: @escaping (OmpSummary) -> Void) {
        queue.async {
            completion(self.summarySync())
        }
    }

    public func summarySync() -> OmpSummary {
        stateLock.lock()
        defer { stateLock.unlock() }

        storedScanCount += 1
        var stats = OmpScanStats()
        let cutoff = now().addingTimeInterval(-Self.liveWindow)
        var activeKeys = Set<String>()
        var candidates = collectCandidates(cutoff: cutoff, activeKeys: &activeKeys, stats: &stats)
        restatTrackedPaths(cutoff: cutoff, activeKeys: &activeKeys, candidates: &candidates, stats: &stats)
        candidates.sort { $0.mtime > $1.mtime }

        var hadReadError = false
        var nextRetryKeys = Set<String>()
        let latestReplies = resolveLatestReplies(
            candidates: candidates,
            stats: &stats,
            hadReadError: &hadReadError,
            nextRetryKeys: &nextRetryKeys
        )

        cache = cache.filter { activeKeys.contains($0.key) && $0.value.mtime >= cutoff }
        retryKeys = nextRetryKeys.filter { activeKeys.contains($0) }
        storedLastScanStats = stats
        storedHadReadError = hadReadError

        var merged = OmpSummary()
        if let newest = latestReplies.map(\.date).max() {
            var seen = Set<String>()
            merged.liveModels = latestReplies
                .filter { newest.timeIntervalSince($0.date) <= Self.liveWindow }
                .sorted { $0.date > $1.date }
                .map(\.model)
                .filter { seen.insert($0).inserted }
        }
        return merged
    }

    private func collectCandidates(
        cutoff: Date,
        activeKeys: inout Set<String>,
        stats: inout OmpScanStats
    ) -> [Candidate] {
        // advisor and subagent sessions live inside their parent session's
        // folder (a subagent's own advisor one level deeper still); prune
        // subdirectories older than cutoff so idle history is never walked
        guard let enumerator = FileManager.default.enumerator(
            at: sessionRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey],
            options: .skipsHiddenFiles
        ) else {
            return []
        }

        var candidates: [Candidate] = []
        for case let item as URL in enumerator {
            let values = try? item.resourceValues(
                forKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey]
            )
            if values?.isDirectory == true {
                stats.directoriesVisited += 1
                let mtime = values?.contentModificationDate ?? .distantPast
                if mtime < cutoff {
                    stats.directoriesPruned += 1
                    enumerator.skipDescendants()
                }
                continue
            }
            guard item.pathExtension == "jsonl" else { continue }
            stats.filesStatted += 1
            let mtime = values?.contentModificationDate ?? .distantPast
            guard mtime >= cutoff else { continue }
            let size = values?.fileSize ?? 0
            let key = item.path(percentEncoded: false)
            activeKeys.insert(key)
            candidates.append(Candidate(url: item, key: key, mtime: mtime, size: size))
        }
        return candidates
    }

    private func restatTrackedPaths(
        cutoff: Date,
        activeKeys: inout Set<String>,
        candidates: inout [Candidate],
        stats: inout OmpScanStats
    ) {
        // Appending to an existing .jsonl file does not update its parent
        // directory mtime on APFS; re-stat cached active and retry paths so
        // resumed sessions and transient read-error retries remain visible.
        let trackedKeys = Set(cache.keys).union(retryKeys)
        for key in trackedKeys where !activeKeys.contains(key) {
            stats.cachedPathsRestatted += 1
            let url = URL(filePath: key)
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let mtime = values.contentModificationDate,
                  mtime >= cutoff else { continue }
            stats.filesStatted += 1
            activeKeys.insert(key)
            candidates.append(Candidate(url: url, key: key, mtime: mtime, size: values.fileSize ?? 0))
        }
    }

    private func resolveLatestReplies(
        candidates: [Candidate],
        stats: inout OmpScanStats,
        hadReadError: inout Bool,
        nextRetryKeys: inout Set<String>
    ) -> [LatestReply] {
        var latestReplies: [LatestReply] = []
        var newestReplyDate: Date?
        for item in candidates {
            if let anchor = newestReplyDate, item.mtime < anchor.addingTimeInterval(-Self.liveWindow) {
                break
            }
            let latest: LatestReply?
            if let cached = cache[item.key], cached.mtime == item.mtime, cached.size == item.size {
                latest = cached.latest
            } else {
                stats.filesParsed += 1
                do {
                    let parsed = try parse(item.url)
                    cache[item.key] = CacheEntry(mtime: item.mtime, size: item.size, latest: parsed)
                    latest = parsed
                } catch {
                    hadReadError = true
                    nextRetryKeys.insert(item.key)
                    latest = cache[item.key]?.latest
                }
            }
            if let latest {
                latestReplies.append(latest)
                if let existing = newestReplyDate {
                    if latest.date > existing { newestReplyDate = latest.date }
                } else {
                    newestReplyDate = latest.date
                }
            }
        }
        return latestReplies
    }

    private func parse(_ file: URL) throws -> LatestReply? {
        // the session's newest reply that spent tokens names the model it
        // runs now; web-search calls log zero-token entries under the
        // search engine's name ("brave", "exa", …), which are not models
        var result: LatestReply?
        try JSONLStream.forEachLineReversed(in: file) { lineData in
            if lineData.range(of: Self.usageNeedle) == nil { return false }
            guard let root = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any],
                  let stamp = root["timestamp"] as? String,
                  let date = dates.parseISO8601(stamp),
                  let message = root["message"] as? [String: Any],
                  let model = message["model"] as? String,
                  let usage = message["usage"] as? [String: Any] else { return false }
            let tokens = SafeNumerics.sumSaturating(
                ["input", "output", "cacheRead", "cacheWrite"].map {
                    SafeNumerics.clampNonNegative(usage[$0] as? Int ?? 0)
                }
            )
            if tokens > 0 {
                result = LatestReply(date: date, model: model)
                return true
            }
            return false
        }
        return result
    }
}

public extension OmpReader {
    struct RefreshOutcome: Equatable, Sendable {
        public let summary: OmpSummary?
        public let sessionRootModificationDate: Date?

        public init(summary: OmpSummary?, sessionRootModificationDate: Date?) {
            self.summary = summary
            self.sessionRootModificationDate = sessionRootModificationDate
        }
    }

    /// Evaluates `sessionRootModificationDate()` and `hadReadErrorOnLastScan` on the
    /// reader's `.utility` queue, scanning sessions only when active, changed, or retrying.
    func refreshSummaryIfNeeded(
        isActive: Bool,
        completion: @escaping @Sendable (RefreshOutcome) -> Void
    ) {
        queue.async { [self] in
            let rootMtime = sessionRootModificationDate()
            let shouldScan = stateLock.withLock { () -> Bool in
                let rootChanged = rootMtime != storedLastCheckedRootMtime
                let shouldRetry = storedHadReadError
                guard isActive || rootChanged || shouldRetry else { return false }
                storedLastCheckedRootMtime = rootMtime
                return true
            }
            guard shouldScan else {
                completion(RefreshOutcome(summary: nil, sessionRootModificationDate: rootMtime))
                return
            }
            let summary = summarySync()
            completion(RefreshOutcome(summary: summary, sessionRootModificationDate: rootMtime))
        }
    }
}
