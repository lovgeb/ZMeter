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

    struct CachedSessionFile: Codable, Equatable {
        var mtime: Double
        var size: Int
        var offset: UInt64
        var lastActivitySec: Double?
        var activeModel: String?
        var activeProject: ProjectIdentity?
        var activeBranch: String?
        var pricingFingerprint: String?
        var session: IndexedSession?
    }

    struct DiscoveredFile {
        let url: URL
        let cacheKey: String
        let kind: SourceKind
        let mtime: Date
        let size: Int
    }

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
    private let cacheName: String?
    private let cacheDir: URL
    private let maxTurnsPerSession: Int
    private var cache: PartitionedDictionaryCache<CachedSessionFile>
    private var cachedTimeZoneID: String?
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
        self.cacheName = cacheName
        self.cacheDir = cacheDir
        self.maxTurnsPerSession = max(1, maxTurnsPerSession)
        cache = PartitionedDictionaryCache(coldThrottleInterval: coldThrottleInterval)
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
        let currentTZ = timeZone.identifier

        loadCacheIfNeeded(now: now)
        let tzChanged = cachedTimeZoneID != nil && cachedTimeZoneID != currentTZ
        if tzChanged {
            cache.removeAll()
            cachedT3 = nil
        }
        cachedTimeZoneID = currentTZ

        var stats = SessionIndexScanStats()
        let files = discoverFiles(stats: &stats)
        let dirty = syncDiscoveredFiles(
            files,
            pricingResolver: pricingResolver,
            forceFullScan: forceFullScan,
            now: now,
            stats: &stats
        ) || tzChanged

        if dirty || cache.hasPendingLegacyMigration, let cacheName {
            cache.persistIfNeeded(name: cacheName, in: cacheDir, now: now)
        }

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

    private func syncDiscoveredFiles(
        _ files: [DiscoveredFile],
        pricingResolver: LocalPricingResolver,
        forceFullScan: Bool,
        now: Date,
        stats: inout SessionIndexScanStats
    ) -> Bool {
        var activeKeys = Set<String>()
        var updatedKeys = Set<String>()
        var dirty = false

        let resolveOptions = FileResolveOptions(
            pricingResolver: pricingResolver,
            pricingFingerprint: pricingResolver.pricingFingerprint,
            forceReparse: forceFullScan,
            now: now
        )
        for file in files {
            activeKeys.insert(file.cacheKey)
            let updated = resolveFile(
                file,
                options: resolveOptions,
                stats: &stats,
                updatedKeys: &updatedKeys
            )
            if updated { dirty = true }
        }

        let previousCount = cache.hot.count + cache.cold.count
        cache.prune(keeping: activeKeys)
        if cache.hot.count + cache.cold.count != previousCount {
            dirty = true
        }
        if dirty || cache.hasPendingLegacyMigration {
            cache.compactStaleHot(now: now, recentlyUpdated: updatedKeys, activityDate: Self.activityDate(for:))
        }
        return dirty
    }
}

private struct FileResolveOptions {
    let pricingResolver: LocalPricingResolver
    let pricingFingerprint: String
    let forceReparse: Bool
    let now: Date
}

extension SessionIndexScanner {
    private func resolveFile(
        _ file: DiscoveredFile,
        options: FileResolveOptions,
        stats: inout SessionIndexScanStats,
        updatedKeys: inout Set<String>
    ) -> Bool {
        let mtimeSec = file.mtime.timeIntervalSince1970
        let existing = options.forceReparse ? nil : cache[file.cacheKey]
        let pricingMatches = existing?.pricingFingerprint == options.pricingFingerprint

        if let existing,
           pricingMatches,
           existing.mtime == mtimeSec,
           existing.size == file.size,
           existing.offset == UInt64(file.size)
        {
            stats.cacheHits += 1
            return false
        }

        let isTailAppend = pricingMatches
            && existing != nil
            && UInt64(file.size) > (existing?.offset ?? 0)
            && (existing?.offset ?? 0) > 0
        let seed = isTailAppend ? existing : nil

        guard let parsed = parseSessionFile(
            file,
            existing: seed,
            pricingResolver: options.pricingResolver,
            maxTurns: maxTurnsPerSession
        ) else {
            return false
        }

        if isTailAppend {
            stats.tailAppends += 1
        } else {
            stats.filesParsed += 1
        }

        cache.set(
            parsed,
            forKey: file.cacheKey,
            wasCached: existing != nil,
            now: options.now,
            activityDate: Self.activityDate(for:)
        )
        updatedKeys.insert(file.cacheKey)
        return true
    }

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
        sessions.reserveCapacity(cache.hot.count + cache.cold.count + t3Sessions.count)
        cache.forEachEntry { _, entry in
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

    func loadCacheIfNeeded(now: Date) {
        guard !cache.loaded else { return }
        cache.loaded = true
        if let cacheName {
            cache.load(name: cacheName, in: cacheDir, now: now, activityDate: Self.activityDate(for:))
        }
    }

    static func activityDate(for entry: CachedSessionFile) -> Date {
        Date(timeIntervalSince1970: max(entry.mtime, entry.lastActivitySec ?? entry.mtime))
    }

    func discoverFiles(stats: inout SessionIndexScanStats) -> [DiscoveredFile] {
        var discovered: [DiscoveredFile] = []
        for root in claudeRoots {
            collectJSONLFiles(under: root, kind: .claude, into: &discovered, stats: &stats)
        }
        for root in ompRoots {
            collectJSONLFiles(under: root, kind: .omp, into: &discovered, stats: &stats)
        }
        for root in codexRoots {
            collectJSONLFiles(under: root, kind: .codex, into: &discovered, stats: &stats)
        }
        return discovered
    }

    private func collectJSONLFiles(
        under root: URL,
        kind: SourceKind,
        into discovered: inout [DiscoveredFile],
        stats: inout SessionIndexScanStats
    ) {
        let rootPath = root.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: rootPath),
              let enumerator = FileManager.default.enumerator(
                  at: root,
                  includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
                  options: [.skipsHiddenFiles]
              ) else { return }

        for case let item as URL in enumerator {
            guard item.pathExtension == "jsonl",
                  let values = try? item.resourceValues(
                      forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
                  ),
                  values.isRegularFile == true else { continue }
            stats.filesStatted += 1
            let mtime = values.contentModificationDate ?? .distantPast
            let size = max(0, values.fileSize ?? 0)
            let key = ProjectPathSanitizer.fileCacheKey(for: item)
            discovered.append(DiscoveredFile(url: item, cacheKey: key, kind: kind, mtime: mtime, size: size))
        }
    }

    private var claudeRoots: [URL] {
        if let customClaudeRoots { return customClaudeRoots }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            home.appending(path: ".claude/projects", directoryHint: .isDirectory),
            home.appending(path: ".config/claude/projects", directoryHint: .isDirectory)
        ]
    }

    private var ompRoots: [URL] {
        if let customOmpRoots { return customOmpRoots }
        return [OmpReader.defaultSessionRoot]
    }

    private var codexRoots: [URL] {
        if let customCodexRoots { return customCodexRoots }
        return [
            FileManager.default.homeDirectoryForCurrentUser
                .appending(path: ".codex/sessions", directoryHint: .isDirectory)
        ]
    }
}
