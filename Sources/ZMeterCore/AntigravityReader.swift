import Foundation

struct AntigravitySummariesState {
    var signature: SQLiteFileSignature
    var latestActiveModified: Date?
}

struct AntigravityManifestSession: Decodable {
    let sessionId: String
    let lastModifiedMs: Int64?
}

struct AntigravityManifestFile: Decodable {
    let sessions: [AntigravityManifestSession]?
}

struct AntigravityManifestSignature: Equatable {
    let exists: Bool
    let mtime: Date
    let size: Int
}

struct AntigravityManifestCache {
    let signature: AntigravityManifestSignature
    let watermarks: [String: Date]
}

enum AntigravityManifestOutcome {
    case unchanged([String: Date])
    case updated(AntigravityManifestCache)
    case readError
}

struct AntigravityModelReply {
    let date: Date
    let model: String
}

struct ColdAntigravityAggregate {
    let generation: UInt64
    let hourStamp: String
    let summary: AntigravitySummary
    let sortedModelReplies: [AntigravityModelReply]
    let coldHourStamps: Set<String>
    let includedColdCurrentHour: Bool

    func isValid(forHourStamp nowHourStamp: String) -> Bool {
        hourStamp == nowHourStamp
            || (!includedColdCurrentHour && !coldHourStamps.contains(nowHourStamp))
    }
}

struct AntigravitySummariesProbe {
    let isActive: Bool
    let openedDatabase: Bool
    let nextCache: AntigravitySummariesState?
    let shouldClearCache: Bool
}

public struct AntigravitySummary: Equatable, Sendable {
    /// day key ("yyyy-MM-dd", local) → lowercased raw model id → usage
    public var daily: DailyUsageTable
    public var lastActivity: Date?
    /// Newest transcript-file mtime (or active summary DB heartbeat).
    public var lastWrite: Date?
    /// nil when no uncached usage landed in the current local hour.
    public var currentHour: ReaderHourStats?
    /// Models from uncached sessions active within `liveWindow`, newest first.
    public var liveModels: [String]
    /// Monotonic revision bumped whenever `daily` is rebuilt from changed entries.
    public var dailyRevision: UInt64

    public init(
        daily: DailyUsageTable = [:],
        lastActivity: Date? = nil,
        lastWrite: Date? = nil,
        currentHour: ReaderHourStats? = nil,
        liveModels: [String] = [],
        dailyRevision: UInt64 = 0
    ) {
        self.daily = daily
        self.lastActivity = lastActivity
        self.lastWrite = lastWrite
        self.currentHour = currentHour
        self.liveModels = liveModels
        self.dailyRevision = dailyRevision
    }

    public static func == (lhs: AntigravitySummary, rhs: AntigravitySummary) -> Bool {
        lhs.daily == rhs.daily
            && lhs.lastActivity == rhs.lastActivity
            && lhs.lastWrite == rhs.lastWrite
            && lhs.currentHour == rhs.currentHour
            && lhs.liveModels == rhs.liveModels
    }
}

extension AntigravitySummary: ReaderUsageSummary {}

public struct AntigravityScanStats: Equatable, Sendable {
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
    /// Periodic sweep interval to discover APFS appends to cold (>24h) transcripts.
    public static let defaultColdReconciliationInterval: TimeInterval = 15 * 60

    struct CachedSession: Codable, CachedTranscriptEntry {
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

    static let inputNeedle = Data("\"input_tokens\"".utf8)
    static let outputNeedle = Data("\"output_tokens\"".utf8)

    private let queue = DispatchQueue(label: "zmeter.antigravity", qos: .utility)
    let lock = NSLock()
    private let customBrainRoot: URL?
    private let customManifestURL: URL?
    private let customSummariesDBURL: URL?
    let cacheName: String?
    let cacheDir: URL
    let coldReconciliationInterval: TimeInterval
    var cache: PartitionedDictionaryCache<CachedSession>
    var manifestCache: AntigravityManifestCache?
    var summariesCache: AntigravitySummariesState?

    var trackedBrainRootMtime: Date?
    var hasCompletedFullScan = false
    var lastColdSweepAt: Date?
    var cachedTimeZoneID: String?
    var retryIDs = Set<String>()
    var dailyRevision: UInt64 = 0
    var cachedBaseSummary: AntigravitySummary?
    var cachedColdAggregate: ColdAntigravityAggregate?
    var cachedSummaryHourStamp: String?
    var cachedHotModelReplies: [AntigravityModelReply] = []
    var storedLastScanStats = AntigravityScanStats()
    var storedSummaryMergeCount = 0
    var storedColdSummaryRebuildCount = 0

    let dates = ReaderDateParsers()

    /// Test hooks for verifying idle skips, timezone changes, and active-window expiration.
    var nowProvider: () -> Date = Date.init
    var timeZoneProvider: () -> TimeZone = { Calendar.current.timeZone }
    private(set) var databaseOpenCount = 0

    public var lastScanStats: AntigravityScanStats {
        lock.lock()
        defer { lock.unlock() }
        return storedLastScanStats
    }

    var summaryMergeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedSummaryMergeCount
    }

    var coldSummaryRebuildCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedColdSummaryRebuildCount
    }

    public init(
        brainRoot: URL? = nil,
        manifestURL: URL? = nil,
        summariesDBURL: URL? = nil,
        cacheName: String? = "antigravity-v1.json",
        cacheDir: URL = ReaderDiskCache.cacheDir,
        coldThrottleInterval: TimeInterval = ReaderDiskCache.defaultColdThrottleInterval,
        coldReconciliationInterval: TimeInterval = AntigravityReader.defaultColdReconciliationInterval
    ) {
        customBrainRoot = brainRoot
        customManifestURL = manifestURL
        customSummariesDBURL = summariesDBURL
        self.cacheName = cacheName
        self.cacheDir = cacheDir
        self.coldReconciliationInterval = coldReconciliationInterval
        cache = PartitionedDictionaryCache(coldThrottleInterval: coldThrottleInterval)
    }

    var brainRoot: URL {
        customBrainRoot ?? FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".gemini/antigravity/brain")
    }

    var tokscaleManifestURL: URL {
        customManifestURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".config/tokscale/antigravity-cache/manifest.json")
    }

    var summariesDBURL: URL {
        customSummariesDBURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".gemini/antigravity/conversation_summaries.db")
    }

    public func summary(forceFullScan: Bool = false, completion: @escaping (AntigravitySummary) -> Void) {
        queue.async {
            completion(self.summarySync(forceFullScan: forceFullScan))
        }
    }

    public func summarySync(forceFullScan: Bool = false) -> AntigravitySummary {
        let plan = prepareScanPlan(forceFullScan: forceFullScan)
        let outcome = executeScanOutsideLock(plan: plan)
        return commitScanOutcome(outcome, plan: plan)
    }

    func recordDatabaseOpenLocked() {
        databaseOpenCount += 1
    }
}
