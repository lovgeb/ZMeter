import Foundation

protocol IncrementalSessionCacheEntry {
    var mtime: Double { get }
    var size: Int { get }
    var offset: UInt64 { get }
    var activityTimestamp: Double? { get }
}

struct DiscoveredSessionFile<SourceKind> {
    let url: URL
    let cacheKey: String
    let kind: SourceKind
    let mtime: Date
    let size: Int
}

enum SessionFileDiscovery {
    /// Periodic reconciliation sweep interval to catch APFS appends to cold (>24h) files.
    static let defaultColdReconciliationInterval: TimeInterval = 15 * 60

    static func claudeRoots(custom: [URL]?) -> [URL] {
        if let custom { return custom }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            home.appending(path: ".claude/projects", directoryHint: .isDirectory),
            home.appending(path: ".config/claude/projects", directoryHint: .isDirectory)
        ]
    }

    static func ompRoots(custom: [URL]?) -> [URL] {
        if let custom { return custom }
        return [OmpReader.defaultSessionRoot]
    }

    static func codexRoots(custom: [URL]?) -> [URL] {
        if let custom { return custom }
        return [
            FileManager.default.homeDirectoryForCurrentUser
                .appending(path: ".codex/sessions", directoryHint: .isDirectory)
        ]
    }

    static func collectJSONLFiles<SourceKind>(
        sources: [(roots: [URL], kind: SourceKind)]
    ) -> [DiscoveredSessionFile<SourceKind>] {
        var discovered: [DiscoveredSessionFile<SourceKind>] = []
        for source in sources {
            for root in source.roots {
                collectJSONLFiles(under: root, kind: source.kind, into: &discovered)
            }
        }
        return discovered
    }

    static func collectJSONLFiles<SourceKind>(
        under root: URL,
        kind: SourceKind,
        into discovered: inout [DiscoveredSessionFile<SourceKind>]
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
            let mtime = values.contentModificationDate ?? .distantPast
            let size = max(0, values.fileSize ?? 0)
            let key = ProjectPathSanitizer.fileCacheKey(for: item)
            discovered.append(
                DiscoveredSessionFile(url: item, cacheKey: key, kind: kind, mtime: mtime, size: size)
            )
        }
    }
}

struct IncrementalSessionSyncRequest {
    let now: Date
    let timeZoneID: String
    let forceFullScan: Bool
    let cacheInvalidated: Bool

    init(
        now: Date,
        timeZoneID: String,
        forceFullScan: Bool,
        cacheInvalidated: Bool = false
    ) {
        self.now = now
        self.timeZoneID = timeZoneID
        self.forceFullScan = forceFullScan
        self.cacheInvalidated = cacheInvalidated
    }
}

struct IncrementalSessionSyncResult: Equatable {
    var filesStatted = 0
    var filesParsed = 0
    var cacheHits = 0
    var tailAppends = 0
    var directoriesVisited = 0
    var hotPathsRestatted = 0
    var coldReconciliationSweeps = 0
    var didChange = false
    var timeZoneChanged = false
}

struct TrackedSessionRootState: Equatable {
    let sourceIndex: Int
    let exists: Bool
}

struct TrackedSessionDirectoryState {
    var mtime: Date
    var sourceIndex: Int
    var files: Set<String>
    var subdirectories: Set<String>
}

struct SessionStoreSyncHandlers<Entry, SourceKind> {
    let canReuse: (Entry) -> Bool
    let parse: (DiscoveredSessionFile<SourceKind>, Entry?) -> Entry?
}

struct SessionStoreWalkContext {
    let request: IncrementalSessionSyncRequest
    var result: IncrementalSessionSyncResult
    var updatedKeys = Set<String>()
    var activeKeys = Set<String>()
    var activePaths = Set<String>()
    var visitedDirs = Set<String>()
    var dirty: Bool

    init(request: IncrementalSessionSyncRequest, timeZoneChanged: Bool) {
        self.request = request
        result = IncrementalSessionSyncResult(timeZoneChanged: timeZoneChanged)
        dirty = timeZoneChanged
    }
}

struct DirectoryWalkTarget<SourceKind> {
    let url: URL
    let dirPath: String
    let mtime: Date
    let sourceIndex: Int
    let kind: SourceKind

    func child(_ subdir: PendingWalkSubdirectory) -> DirectoryWalkTarget<SourceKind> {
        DirectoryWalkTarget(
            url: subdir.url,
            dirPath: subdir.dirPath,
            mtime: subdir.mtime,
            sourceIndex: sourceIndex,
            kind: kind
        )
    }
}

struct PendingWalkSubdirectory {
    let url: URL
    let dirPath: String
    let mtime: Date
}

struct DirectoryScanSnapshot {
    var files = Set<String>()
    var subdirectories = Set<String>()
    var childDirectories: [PendingWalkSubdirectory] = []
}

struct IncrementalJSONLSessionStore<Entry: IncrementalSessionCacheEntry & Codable> {
    let cacheName: String?
    let cacheDir: URL
    let coldReconciliationInterval: TimeInterval
    var cache: PartitionedDictionaryCache<Entry>
    var cachedTimeZoneID: String?
    var trackedRoots: [String: TrackedSessionRootState] = [:]
    var trackedDirectories: [String: TrackedSessionDirectoryState] = [:]
    var pathToCacheKey: [String: String] = [:]
    var cacheKeyToPath: [String: String] = [:]
    var pathToSourceIndex: [String: Int] = [:]
    var retryKeys = Set<String>()
    var hasCompletedFullScan = false
    var lastColdSweepAt: Date?

    init(
        cacheName: String?,
        cacheDir: URL,
        coldThrottleInterval: TimeInterval = ReaderDiskCache.defaultColdThrottleInterval,
        coldReconciliationInterval: TimeInterval = SessionFileDiscovery.defaultColdReconciliationInterval
    ) {
        self.cacheName = cacheName
        self.cacheDir = cacheDir
        self.coldReconciliationInterval = coldReconciliationInterval
        cache = PartitionedDictionaryCache(coldThrottleInterval: coldThrottleInterval)
    }

    var count: Int {
        cache.hot.count + cache.cold.count
    }

    var coldCount: Int {
        cache.cold.count
    }

    var hotCount: Int {
        cache.hot.count
    }

    var coldGeneration: UInt64 {
        cache.coldGeneration
    }

    func forEachEntry(_ body: (String, Entry) -> Void) {
        cache.forEachEntry(body)
    }

    func forEachColdEntry(_ body: (String, Entry) -> Void) {
        cache.forEachColdEntry(body)
    }

    func forEachHotEntry(_ body: (String, Entry) -> Void) {
        cache.forEachHotEntry(body)
    }

    mutating func sync<SourceKind>(
        files: [DiscoveredSessionFile<SourceKind>],
        request: IncrementalSessionSyncRequest,
        canReuse: (Entry) -> Bool = { _ in true },
        parse: (DiscoveredSessionFile<SourceKind>, Entry?) -> Entry?
    ) -> IncrementalSessionSyncResult {
        loadCacheIfNeeded(now: request.now)

        let timeZoneChanged = cachedTimeZoneID != nil && cachedTimeZoneID != request.timeZoneID
        if timeZoneChanged {
            cache.removeAll()
        }
        cachedTimeZoneID = request.timeZoneID

        var result = IncrementalSessionSyncResult(
            filesStatted: files.count,
            timeZoneChanged: timeZoneChanged
        )
        var activeKeys = Set<String>()
        var updatedKeys = Set<String>()
        var dirty = timeZoneChanged

        for file in files {
            activeKeys.insert(file.cacheKey)
            if resolveFile(file, request: request, canReuse: canReuse, parse: parse, result: &result) {
                updatedKeys.insert(file.cacheKey)
                dirty = true
            }
        }

        let previousCount = count
        cache.prune(keeping: activeKeys)
        if count != previousCount {
            dirty = true
        }

        let didChange = dirty || cache.hasPendingLegacyMigration
        if didChange {
            cache.compactStaleHot(
                now: request.now,
                recentlyUpdated: updatedKeys,
                activityDate: Self.activityDate(for:)
            )
            if let cacheName {
                cache.persistIfNeeded(name: cacheName, in: cacheDir, now: request.now)
            }
        }
        result.didChange = didChange
        return result
    }

    mutating func loadCacheIfNeeded(now: Date) {
        guard !cache.loaded else { return }
        cache.loaded = true
        if let cacheName {
            cache.load(name: cacheName, in: cacheDir, now: now, activityDate: Self.activityDate(for:))
        }
    }

    mutating func resolveFile<SourceKind>(
        _ file: DiscoveredSessionFile<SourceKind>,
        request: IncrementalSessionSyncRequest,
        canReuse: (Entry) -> Bool,
        parse: (DiscoveredSessionFile<SourceKind>, Entry?) -> Entry?,
        result: inout IncrementalSessionSyncResult
    ) -> Bool {
        let mtimeSec = file.mtime.timeIntervalSince1970
        let existing = request.forceFullScan ? nil : cache[file.cacheKey]
        let reusableEntry: Entry? = existing.flatMap { canReuse($0) ? $0 : nil }

        if let reusableEntry, Self.isExactCacheHit(reusableEntry, size: file.size, mtimeSec: mtimeSec) {
            retryKeys.remove(file.cacheKey)
            result.cacheHits += 1
            return false
        }

        let isTailAppend = reusableEntry.map { Self.isTailAppendCandidate($0, size: file.size) } ?? false
        let seed = isTailAppend ? reusableEntry : nil
        guard let parsed = parse(file, seed) else {
            if request.now.timeIntervalSince(file.mtime) <= ReaderDiskCache.defaultHotWindow {
                retryKeys.insert(file.cacheKey)
            } else {
                retryKeys.remove(file.cacheKey)
            }
            return false
        }

        retryKeys.remove(file.cacheKey)
        if isTailAppend {
            result.tailAppends += 1
        } else {
            result.filesParsed += 1
        }

        cache.set(
            parsed,
            forKey: file.cacheKey,
            wasCached: existing != nil,
            now: request.now,
            activityDate: Self.activityDate(for:)
        )
        return true
    }

    private static func isExactCacheHit(_ existing: Entry, size: Int, mtimeSec: Double) -> Bool {
        existing.mtime == mtimeSec
            && existing.size == size
            && existing.offset == UInt64(size)
    }

    private static func isTailAppendCandidate(_ existing: Entry, size: Int) -> Bool {
        existing.offset > 0 && UInt64(size) > existing.offset
    }

    static func activityDate(for entry: Entry) -> Date {
        Date(timeIntervalSince1970: max(entry.mtime, entry.activityTimestamp ?? entry.mtime))
    }
}
