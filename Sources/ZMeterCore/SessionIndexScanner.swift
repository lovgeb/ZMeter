import Foundation

/// Incremental, zero-PII local session indexer powering the detached Session Explorer
/// and `GET /v1/sessions`.
///
/// Reads per-session usage and per-turn breakdowns from:
/// - Claude Code (`~/.claude/projects/**/*.jsonl`, `~/.config/claude/projects/**/*.jsonl`)
/// - Oh My Pi (`~/.omp/agent/sessions/**/*.jsonl`)
/// - Codex (`~/.codex/sessions/**/*.jsonl`)
/// - T3 Code (`~/.t3/userdata/statev2.sqlite`)
///
/// Persists indexed JSONL summaries in hot/cold partitions via `PartitionedDictionaryCache`
/// so unchanged historical transcripts are never re-parsed on subsequent refreshes.
/// Runs exclusively on a `.utility` background queue and never blocks `TokscaleService.fetchGraph`.
public final class SessionIndexScanner: @unchecked Sendable {
    public static let shared = SessionIndexScanner()
    public static let defaultMaxTurnsPerSession = 250
    public static let defaultCacheName = "session-index-v2.json"

    enum SourceKind: String, Codable, Equatable {
        case claude
        case omp
        case codex

        var agentID: String {
            switch self {
            case .claude: "claude"
            case .omp: OmpReader.clientID
            case .codex: "codex"
            }
        }
    }

    struct CachedSessionFile: IncrementalSessionCacheEntry, Codable, Equatable {
        var mtime: Double
        var size: Int
        var offset: UInt64
        var lastActivitySec: Double?
        var activeModel: String?
        var activeProject: ProjectIdentity?
        var activeBranch: String?
        var pricingFingerprint: String?
        var session: IndexedSession?

        var activityTimestamp: Double? { lastActivitySec }
    }

    typealias DiscoveredFile = DiscoveredSessionFile<SourceKind>

    private struct CachedT3Sessions {
        let signature: SQLiteFileSignature
        let timeZoneID: String
        let pricingFingerprint: String
        let sessions: [IndexedSession]
    }

    private let queue = DispatchQueue(label: "zmeter.session.index", qos: .utility)
    private let lock = NSLock()
    private let customClaudeRoots: [URL]?
    private let customOmpRoots: [URL]?
    private let customCodexRoots: [URL]?
    private let customT3Reader: T3Reader?
    private let maxTurnsPerSession: Int
    private var store: IncrementalJSONLSessionStore<CachedSessionFile>
    private var cachedT3: CachedT3Sessions?
    private var storedLastScanStats = SessionIndexScanStats()
    let dates = ReaderDateParsers()

    var nowProvider: () -> Date = Date.init
    var timeZoneProvider: () -> TimeZone = { Calendar.current.timeZone }

    public init(
        claudeRoots: [URL]? = nil,
        ompRoots: [URL]? = nil,
        codexRoots: [URL]? = nil,
        t3Reader: T3Reader? = nil,
        cacheName: String? = SessionIndexScanner.defaultCacheName,
        cacheDir: URL = ReaderDiskCache.cacheDir,
        coldThrottleInterval: TimeInterval = ReaderDiskCache.defaultColdThrottleInterval,
        maxTurnsPerSession: Int = SessionIndexScanner.defaultMaxTurnsPerSession
    ) {
        customClaudeRoots = claudeRoots
        customOmpRoots = ompRoots
        customCodexRoots = codexRoots
        customT3Reader = t3Reader
        self.maxTurnsPerSession = max(1, maxTurnsPerSession)
        store = IncrementalJSONLSessionStore(
            cacheName: cacheName,
            cacheDir: cacheDir,
            coldThrottleInterval: coldThrottleInterval
        )
    }

    public var lastScanStats: SessionIndexScanStats {
        lock.lock()
        defer { lock.unlock() }
        return storedLastScanStats
    }

    /// Scans local session logs asynchronously on the scanner's background `.utility` queue.
    public func scan(
        pricingResolver: LocalPricingResolver = LocalPricingResolver(),
        forceFullScan: Bool = false,
        completion: @escaping ([IndexedSession]) -> Void
    ) {
        queue.async {
            let sessions = self.scanSync(pricingResolver: pricingResolver, forceFullScan: forceFullScan)
            completion(sessions)
        }
    }

    /// Synchronously scans local session logs using hot/cold `PartitionedDictionaryCache` persistence.
    public func scanSync(
        pricingResolver: LocalPricingResolver = LocalPricingResolver(),
        forceFullScan: Bool = false
    ) -> [IndexedSession] {
        lock.lock()
        defer { lock.unlock() }

        let now = nowProvider()
        let timeZone = timeZoneProvider()
        dates.syncTimeZone(timeZone)

        let files = SessionFileDiscovery.collectJSONLFiles(sources: [
            (SessionFileDiscovery.claudeRoots(custom: customClaudeRoots), SourceKind.claude),
            (SessionFileDiscovery.ompRoots(custom: customOmpRoots), SourceKind.omp),
            (SessionFileDiscovery.codexRoots(custom: customCodexRoots), SourceKind.codex)
        ])
        let request = IncrementalSessionSyncRequest(
            now: now,
            timeZoneID: timeZone.identifier,
            forceFullScan: forceFullScan
        )
        let pricingFingerprint = pricingResolver.pricingFingerprint
        let syncResult = store.sync(
            files: files,
            request: request,
            canReuse: { $0.pricingFingerprint == pricingFingerprint },
            parse: { file, existing in
                parseSessionFile(
                    file,
                    existing: existing,
                    pricingResolver: pricingResolver,
                    maxTurns: maxTurnsPerSession
                )
            }
        )
        if syncResult.timeZoneChanged {
            cachedT3 = nil
        }

        var stats = SessionIndexScanStats(
            filesStatted: syncResult.filesStatted,
            filesParsed: syncResult.filesParsed,
            cacheHits: syncResult.cacheHits,
            tailAppends: syncResult.tailAppends
        )
        let t3Sessions = loadT3Sessions(
            pricingResolver: pricingResolver,
            timeZone: timeZone,
            forceFullScan: forceFullScan,
            stats: &stats
        )
        let allSessions = collectAllSessions(t3Sessions: t3Sessions)
        stats.sessionCount = allSessions.count
        storedLastScanStats = stats
        return allSessions
    }
}

extension SessionIndexScanner {
    func loadT3Sessions(
        pricingResolver: LocalPricingResolver,
        timeZone: TimeZone,
        forceFullScan: Bool,
        stats: inout SessionIndexScanStats
    ) -> [IndexedSession] {
        let reader = customT3Reader ?? T3Reader.shared
        let dbPath = reader.dbURL.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: dbPath) else {
            cachedT3 = nil
            return []
        }

        let pricingFingerprint = pricingResolver.pricingFingerprint
        let signature = ReadOnlySQLite.fileSignature(at: dbPath)
        if !forceFullScan,
           let signature,
           let cachedT3,
           cachedT3.signature == signature,
           cachedT3.timeZoneID == timeZone.identifier,
           cachedT3.pricingFingerprint == pricingFingerprint
        {
            stats.cacheHits += 1
            return cachedT3.sessions
        }

        stats.sqliteOpened += 1
        let sessions = reader.indexedSessionsSync(
            pricingResolver: pricingResolver,
            timeZone: timeZone,
            maxTurnsPerSession: maxTurnsPerSession
        )
        if let signature {
            cachedT3 = CachedT3Sessions(
                signature: signature,
                timeZoneID: timeZone.identifier,
                pricingFingerprint: pricingFingerprint,
                sessions: sessions
            )
        }
        return sessions
    }

    func collectAllSessions(t3Sessions: [IndexedSession]) -> [IndexedSession] {
        var sessions: [IndexedSession] = []
        sessions.reserveCapacity(store.count + t3Sessions.count)
        store.forEachEntry { _, entry in
            if let session = entry.session {
                sessions.append(session)
            }
        }
        sessions.append(contentsOf: t3Sessions)
        sessions.sort { lhs, rhs in
            if lhs.startedAt != rhs.startedAt { return lhs.startedAt > rhs.startedAt }
            return lhs.id < rhs.id
        }
        return sessions
    }
}
