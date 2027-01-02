import Foundation

public struct AutoClawSummary: Equatable, Sendable {
    /// day key ("yyyy-MM-dd", local) → lowercased raw model id → usage
    public var daily: DailyUsageTable
    public var lastActivity: Date?
    /// Newest transcript-file mtime. A run can stretch far past the active
    /// window between model calls (long tool executions) while still
    /// appending entries, so the write time is a second, more responsive
    /// "working now" signal.
    public var lastWrite: Date?
    /// nil when no usage landed in the current local hour.
    public var currentHour: ReaderHourStats?
    /// Monotonic revision bumped whenever `daily` is rebuilt from changed entries.
    public var dailyRevision: UInt64

    public init(
        daily: DailyUsageTable = [:],
        lastActivity: Date? = nil,
        lastWrite: Date? = nil,
        currentHour: ReaderHourStats? = nil,
        dailyRevision: UInt64 = 0
    ) {
        self.daily = daily
        self.lastActivity = lastActivity
        self.lastWrite = lastWrite
        self.currentHour = currentHour
        self.dailyRevision = dailyRevision
    }

    public static func == (lhs: AutoClawSummary, rhs: AutoClawSummary) -> Bool {
        lhs.daily == rhs.daily
            && lhs.lastActivity == rhs.lastActivity
            && lhs.lastWrite == rhs.lastWrite
            && lhs.currentHour == rhs.currentHour
    }
}

extension AutoClawSummary: ReaderUsageSummary {}

public struct AutoClawScanStats: Equatable, Sendable {
    public var directoriesVisited = 0
    public var filesStatted = 0
    public var filesParsed = 0
    public var summaryMerges = 0
    public var hotPathsRestatted = 0
    public var coldReconciliationSweeps = 0

    public init(
        directoriesVisited: Int = 0,
        filesStatted: Int = 0,
        filesParsed: Int = 0,
        summaryMerges: Int = 0,
        hotPathsRestatted: Int = 0,
        coldReconciliationSweeps: Int = 0
    ) {
        self.directoriesVisited = directoriesVisited
        self.filesStatted = filesStatted
        self.filesParsed = filesParsed
        self.summaryMerges = summaryMerges
        self.hotPathsRestatted = hotPathsRestatted
        self.coldReconciliationSweeps = coldReconciliationSweeps
    }
}

struct AutoClawWalkState {
    var nextRootMtimes: [String: Date?] = [:]
    var nextTracesMtimes: [String: Date?] = [:]
    var nextRunMtimes: [String: Date] = [:]
    var nextRunFiles: [String: Set<String>] = [:]
    var seenPaths = Set<String>()
    var stattedDuringWalk = Set<String>()
}

struct AutoClawPassContext {
    let window: TranscriptCacheWindow
    let forceReparse: Bool
    let forceRestatAll: Bool
    var stats = AutoClawScanStats()
    var updatedPaths = Set<String>()
    var fallbackLastWrite: Date?
    var dailyDirty = false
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
public final class AutoClawReader {
    public static let shared = AutoClawReader()
    public static let clientID = "autoclaw"
    /// A run within this window counts the agent as "working now".
    public static let activeWindow: TimeInterval = 15 * 60
    /// Periodic sweep interval to discover APFS appends to cold (>24h) transcripts.
    public static let defaultColdReconciliationInterval: TimeInterval = 15 * 60

    struct CachedFile: Codable, CachedTranscriptEntry {
        var mtime: Double
        var size: Int
        var offset: UInt64
        var daily: DailyUsageTable
        var last: Double?
        var hourTokens: Int
        var hourMessages: Int
        var hourStamp: String
    }

    static let assistantNeedle = Data("\"assistant\"".utf8)
    static let usageNeedle = Data("\"usage\"".utf8)

    private let queue = DispatchQueue(label: "zmeter.autoclaw", qos: .utility)
    private let customTraceRoots: [URL]?
    let cacheName: String?
    let cacheDir: URL
    let coldReconciliationInterval: TimeInterval
    var cache: PartitionedDictionaryCache<CachedFile>

    var trackedRootMtimes: [String: Date?] = [:]
    var trackedTracesMtimes: [String: Date?] = [:]
    var trackedRunMtimes: [String: Date] = [:]
    var trackedRunFiles: [String: Set<String>] = [:]
    var retryPaths = Set<String>()
    var hasCompletedFullScan = false
    var lastColdSweepAt: Date?
    var cachedTimeZoneID: String?
    var dailyRevision: UInt64 = 0
    var cachedSummary: AutoClawSummary?
    var cachedColdAggregate: ColdAutoClawAggregate?
    var cachedSummaryHourStamp: String?

    let dates = ReaderDateParsers()

    /// Injectable clock and timezone hooks for deterministic unit tests and benchmarks.
    var nowProvider: () -> Date = Date.init
    var timeZoneProvider: () -> TimeZone = { Calendar.current.timeZone }
    public private(set) var lastScanStats = AutoClawScanStats()
    var summaryMergeCount = 0
    var coldSummaryRebuildCount = 0

    public init(
        traceRoots: [URL]? = nil,
        cacheName: String? = "autoclaw-v1.json",
        cacheDir: URL = ReaderDiskCache.cacheDir,
        coldThrottleInterval: TimeInterval = ReaderDiskCache.defaultColdThrottleInterval,
        coldReconciliationInterval: TimeInterval = AutoClawReader.defaultColdReconciliationInterval
    ) {
        customTraceRoots = traceRoots
        self.cacheName = cacheName
        self.cacheDir = cacheDir
        self.coldReconciliationInterval = coldReconciliationInterval
        cache = PartitionedDictionaryCache(coldThrottleInterval: coldThrottleInterval)
    }

    var traceRoots: [URL] {
        if let customTraceRoots { return customTraceRoots }
        let support = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support")
        return ["AutoClaw", "AutoClaw-official"].map {
            support.appending(component: $0).appending(component: "accounts")
        }
    }

    public func summary(forceFullScan: Bool = false, completion: @escaping (AutoClawSummary) -> Void) {
        queue.async {
            completion(self.summarySync(forceFullScan: forceFullScan))
        }
    }

    public func summarySync(forceFullScan: Bool = false) -> AutoClawSummary {
        let now = nowProvider()
        var calendar = Calendar.current
        calendar.timeZone = timeZoneProvider()

        cache.loadTranscriptIfNeeded(name: cacheName, in: cacheDir, now: now)
        let cacheWindow = TranscriptCacheWindow.current(using: dates, now: now, calendar: calendar)
        let currentTimeZoneID = calendar.timeZone.identifier
        let timeZoneChanged = cachedTimeZoneID != nil && cachedTimeZoneID != currentTimeZoneID
        cachedTimeZoneID = currentTimeZoneID
        if timeZoneChanged {
            cachedColdAggregate = nil
        }

        let needsColdSweep = shouldRunColdSweep(now: now, forceFullScan: forceFullScan)
        var pass = AutoClawPassContext(
            window: cacheWindow,
            forceReparse: timeZoneChanged,
            forceRestatAll: forceFullScan || needsColdSweep || timeZoneChanged || !hasCompletedFullScan
        )

        if canUseWarmPath(
            forceFullScan: forceFullScan,
            needsColdSweep: needsColdSweep,
            timeZoneChanged: timeZoneChanged
        ) {
            runWarmRefresh(now: now, pass: &pass)
        } else {
            if hasCompletedFullScan, forceFullScan || needsColdSweep {
                pass.stats.coldReconciliationSweeps += 1
            }
            runDirectoryWalk(now: now, pass: &pass)
            if forceFullScan || needsColdSweep || lastColdSweepAt == nil {
                lastColdSweepAt = now
            }
        }

        if cachedSummary == nil || pass.dailyDirty || timeZoneChanged {
            rebuildCachedSummary(nowHourStamp: cacheWindow.nowHourStamp, stats: &pass.stats)
        }

        let result = finalizeSummary(nowHourStamp: cacheWindow.nowHourStamp, fallbackLastWrite: pass.fallbackLastWrite)
        lastScanStats = pass.stats
        return result
    }
}
