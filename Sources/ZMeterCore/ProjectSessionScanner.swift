import Foundation

/// Scan telemetry exposed for deterministic unit tests and performance checks.
public struct ProjectSessionScanStats: Equatable, Sendable {
    public var filesStatted = 0
    public var filesParsed = 0
    public var cacheHits = 0
    public var tailAppends = 0
    public var directoriesVisited = 0
    public var hotPathsRestatted = 0
    public var coldReconciliationSweeps = 0
    public var summaryRebuilds = 0

    public init(
        filesStatted: Int = 0,
        filesParsed: Int = 0,
        cacheHits: Int = 0,
        tailAppends: Int = 0,
        directoriesVisited: Int = 0,
        hotPathsRestatted: Int = 0,
        coldReconciliationSweeps: Int = 0,
        summaryRebuilds: Int = 0
    ) {
        self.filesStatted = filesStatted
        self.filesParsed = filesParsed
        self.cacheHits = cacheHits
        self.tailAppends = tailAppends
        self.directoriesVisited = directoriesVisited
        self.hotPathsRestatted = hotPathsRestatted
        self.coldReconciliationSweeps = coldReconciliationSweeps
        self.summaryRebuilds = summaryRebuilds
    }
}

/// Incremental, zero-PII local session scanner that extracts per-project and
/// per-branch token usage from Claude Code (`~/.claude/projects/**/*.jsonl`),
/// Oh My Pi (`~/.omp/agent/sessions/**/*.jsonl`), and Codex
/// (`~/.codex/sessions/**/*.jsonl`) transcripts.
///
/// Cache keys are SHA-256 digests of file paths and all working directories are
/// sanitized to leaf folder names + opaque hashes before touching memory or disk.
public final class ProjectSessionScanner: @unchecked Sendable {
    public static let shared = ProjectSessionScanner()
    public static let defaultCacheName = "project-sessions-v2.json"
    public static let defaultColdReconciliationInterval: TimeInterval = SessionFileDiscovery
        .defaultColdReconciliationInterval

    typealias DiscoveredFile = DiscoveredSessionFile<JSONLSessionSourceKind>

    struct CachedSessionFile: IncrementalSessionCacheEntry, Codable, Equatable {
        var mtime: Double
        var size: Int
        var offset: UInt64
        var last: Double?
        var lastProject: ProjectIdentity?
        var lastModel: String?
        var lastBranch: String?
        var identities: [String: ProjectIdentity]
        var daily: ProjectDailyUsageTable
        var dailyByBranch: ProjectDailyBranchUsageTable

        var activityTimestamp: Double? { last }
    }

    private struct ColdSummaryCache {
        let generation: UInt64
        let summary: ProjectUsageSummary
    }

    private let queue = DispatchQueue(label: "zmeter.project.scanner", qos: .utility)
    private let lock = NSLock()
    private let customClaudeRoots: [URL]?
    private let customOmpRoots: [URL]?
    private let customCodexRoots: [URL]?
    private var store: IncrementalJSONLSessionStore<CachedSessionFile>
    private var revision: UInt64 = 0
    private var cachedSummary: ProjectUsageSummary?
    private var cachedColdSummary: ColdSummaryCache?
    private var storedLastScanStats = ProjectSessionScanStats()
    private var storedSummaryRebuildCount = 0
    private var storedColdSummaryRebuildCount = 0
    let dates = ReaderDateParsers()

    var nowProvider: () -> Date = Date.init
    var timeZoneProvider: () -> TimeZone = { Calendar.current.timeZone }

    public init(
        claudeRoots: [URL]? = nil,
        ompRoots: [URL]? = nil,
        codexRoots: [URL]? = nil,
        cacheName: String? = ProjectSessionScanner.defaultCacheName,
        cacheDir: URL = ReaderDiskCache.cacheDir,
        coldThrottleInterval: TimeInterval = ReaderDiskCache.defaultColdThrottleInterval,
        coldReconciliationInterval: TimeInterval = ProjectSessionScanner.defaultColdReconciliationInterval
    ) {
        customClaudeRoots = claudeRoots
        customOmpRoots = ompRoots
        customCodexRoots = codexRoots
        store = IncrementalJSONLSessionStore(
            cacheName: cacheName,
            cacheDir: cacheDir,
            coldThrottleInterval: coldThrottleInterval,
            coldReconciliationInterval: coldReconciliationInterval
        )
    }

    public var lastScanStats: ProjectSessionScanStats {
        lock.lock()
        defer { lock.unlock() }
        return storedLastScanStats
    }

    var summaryRebuildCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedSummaryRebuildCount
    }

    var coldSummaryRebuildCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedColdSummaryRebuildCount
    }

    public func summary(forceFullScan: Bool = false, completion: @escaping (ProjectUsageSummary) -> Void) {
        queue.async {
            completion(self.summarySync(forceFullScan: forceFullScan))
        }
    }

    public func summarySync(forceFullScan: Bool = false) -> ProjectUsageSummary {
        lock.lock()
        defer { lock.unlock() }

        let now = nowProvider()
        let timeZone = timeZoneProvider()
        dates.syncTimeZone(timeZone)

        let request = IncrementalSessionSyncRequest(
            now: now,
            timeZoneID: timeZone.identifier,
            forceFullScan: forceFullScan
        )
        let syncResult = store.sync(
            sources: [
                (SessionFileDiscovery.claudeRoots(custom: customClaudeRoots), JSONLSessionSourceKind.claude),
                (SessionFileDiscovery.ompRoots(custom: customOmpRoots), JSONLSessionSourceKind.omp),
                (SessionFileDiscovery.codexRoots(custom: customCodexRoots), JSONLSessionSourceKind.codex)
            ],
            request: request
        ) { file, existing in
            parseSessionFile(file, existing: existing)
        }
        if syncResult.didChange {
            revision &+= 1
        }
        if syncResult.timeZoneChanged {
            cachedColdSummary = nil
        }

        let summary: ProjectUsageSummary
        let summaryRebuilds: Int
        if let cachedSummary, !syncResult.didChange, !syncResult.timeZoneChanged {
            summary = cachedSummary
            summaryRebuilds = 0
        } else {
            let rebuilt = buildSummary()
            cachedSummary = rebuilt
            summary = rebuilt
            summaryRebuilds = 1
            storedSummaryRebuildCount += 1
        }

        storedLastScanStats = ProjectSessionScanStats(
            filesStatted: syncResult.filesStatted,
            filesParsed: syncResult.filesParsed,
            cacheHits: syncResult.cacheHits,
            tailAppends: syncResult.tailAppends,
            directoriesVisited: syncResult.directoriesVisited,
            hotPathsRestatted: syncResult.hotPathsRestatted,
            coldReconciliationSweeps: syncResult.coldReconciliationSweeps,
            summaryRebuilds: summaryRebuilds
        )
        return summary
    }
}

extension ProjectSessionScanner {
    func buildSummary() -> ProjectUsageSummary {
        var merged = coldSummaryBase()
        merged.revision = revision
        store.forEachHotEntry { _, entry in
            merged.merge(
                ProjectUsageSummary(
                    identities: entry.identities,
                    daily: entry.daily,
                    dailyByBranch: entry.dailyByBranch
                )
            )
        }
        return merged
    }

    private func coldSummaryBase() -> ProjectUsageSummary {
        let currentGeneration = store.coldGeneration
        if let cachedColdSummary, cachedColdSummary.generation == currentGeneration {
            return cachedColdSummary.summary
        }
        var cold = ProjectUsageSummary()
        store.forEachColdEntry { _, entry in
            cold.merge(
                ProjectUsageSummary(
                    identities: entry.identities,
                    daily: entry.daily,
                    dailyByBranch: entry.dailyByBranch
                )
            )
        }
        cachedColdSummary = ColdSummaryCache(generation: currentGeneration, summary: cold)
        storedColdSummaryRebuildCount += 1
        return cold
    }
}

extension ProjectSessionScanner {
    func fullReferenceSummary() -> ProjectUsageSummary {
        lock.lock()
        defer { lock.unlock() }
        var merged = ProjectUsageSummary(revision: revision)
        store.forEachEntry { _, entry in
            merged.merge(
                ProjectUsageSummary(
                    identities: entry.identities,
                    daily: entry.daily,
                    dailyByBranch: entry.dailyByBranch
                )
            )
        }
        return merged
    }
}
