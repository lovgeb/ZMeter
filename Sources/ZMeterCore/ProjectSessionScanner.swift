import Foundation

/// Scan telemetry exposed for deterministic unit tests and performance checks.
public struct ProjectSessionScanStats: Equatable, Sendable {
    public var filesStatted = 0
    public var filesParsed = 0
    public var cacheHits = 0
    public var tailAppends = 0

    public init(
        filesStatted: Int = 0,
        filesParsed: Int = 0,
        cacheHits: Int = 0,
        tailAppends: Int = 0
    ) {
        self.filesStatted = filesStatted
        self.filesParsed = filesParsed
        self.cacheHits = cacheHits
        self.tailAppends = tailAppends
    }
}

/// Incremental, zero-PII local session scanner that extracts per-project token
/// usage from Claude Code (`~/.claude/projects/**/*.jsonl`) and Oh My Pi
/// (`~/.omp/agent/sessions/**/*.jsonl`) transcripts.
///
/// Cache keys are SHA-256 digests of file paths and all working directories are
/// sanitized to leaf folder names + opaque hashes before touching memory or disk.
public final class ProjectSessionScanner: @unchecked Sendable {
    public static let shared = ProjectSessionScanner()

    enum SourceKind {
        case claude
        case omp

        var clientID: String {
            switch self {
            case .claude: "claude"
            case .omp: OmpReader.clientID
            }
        }
    }

    private struct CachedSessionFile: Codable, Equatable {
        var mtime: Double
        var size: Int
        var offset: UInt64
        var last: Double?
        var lastProject: ProjectIdentity?
        var identities: [String: ProjectIdentity]
        var daily: ProjectDailyUsageTable
    }

    private struct DiscoveredFile {
        let url: URL
        let cacheKey: String
        let kind: SourceKind
        let mtime: Date
        let size: Int
    }

    static let cwdNeedle = Data("\"cwd\"".utf8)
    static let usageNeedle = Data("\"usage\"".utf8)
    static let workingDirNeedle = Data("\"workingDirectory\"".utf8)

    private let queue = DispatchQueue(label: "zmeter.project.scanner", qos: .utility)
    private let lock = NSLock()
    private let customClaudeRoots: [URL]?
    private let customOmpRoots: [URL]?
    private let cacheName: String?
    private let cacheDir: URL
    private var cache: PartitionedDictionaryCache<CachedSessionFile>
    private var cachedTimeZoneID: String?
    private var revision: UInt64 = 0
    private var storedLastScanStats = ProjectSessionScanStats()
    let dates = ReaderDateParsers()

    var nowProvider: () -> Date = Date.init
    var timeZoneProvider: () -> TimeZone = { Calendar.current.timeZone }

    public init(
        claudeRoots: [URL]? = nil,
        ompRoots: [URL]? = nil,
        cacheName: String? = "project-sessions-v1.json",
        cacheDir: URL = ReaderDiskCache.cacheDir,
        coldThrottleInterval: TimeInterval = ReaderDiskCache.defaultColdThrottleInterval
    ) {
        customClaudeRoots = claudeRoots
        customOmpRoots = ompRoots
        self.cacheName = cacheName
        self.cacheDir = cacheDir
        cache = PartitionedDictionaryCache(coldThrottleInterval: coldThrottleInterval)
    }

    public var lastScanStats: ProjectSessionScanStats {
        lock.lock()
        defer { lock.unlock() }
        return storedLastScanStats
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
        let currentTZ = timeZone.identifier

        loadCacheIfNeeded(now: now)
        let timeZoneChanged = cachedTimeZoneID != nil && cachedTimeZoneID != currentTZ
        if timeZoneChanged {
            cache.removeAll()
        }
        cachedTimeZoneID = currentTZ

        var stats = ProjectSessionScanStats()
        let files = discoverSessionFiles(stats: &stats)
        var activeKeys = Set<String>()
        var updatedKeys = Set<String>()
        var dirty = timeZoneChanged

        for file in files {
            activeKeys.insert(file.cacheKey)
            let updated = resolveFile(
                file,
                forceReparse: forceFullScan,
                now: now,
                stats: &stats,
                updatedKeys: &updatedKeys
            )
            if updated {
                dirty = true
            }
        }

        let previousCount = cache.hot.count + cache.cold.count
        cache.prune(keeping: activeKeys)
        if cache.hot.count + cache.cold.count != previousCount {
            dirty = true
        }
        if dirty || cache.hasPendingLegacyMigration {
            cache.compactStaleHot(now: now, recentlyUpdated: updatedKeys, activityDate: Self.activityDate(for:))
            if let cacheName {
                cache.persistIfNeeded(name: cacheName, in: cacheDir, now: now)
            }
            revision &+= 1
        }

        storedLastScanStats = stats
        return buildSummary()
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
        return [
            FileManager.default.homeDirectoryForCurrentUser
                .appending(path: ".omp/agent/sessions", directoryHint: .isDirectory)
        ]
    }

    private func loadCacheIfNeeded(now: Date) {
        guard !cache.loaded else { return }
        cache.loaded = true
        if let cacheName {
            cache.load(name: cacheName, in: cacheDir, now: now, activityDate: Self.activityDate(for:))
        }
    }

    private static func activityDate(for entry: CachedSessionFile) -> Date {
        Date(timeIntervalSince1970: max(entry.mtime, entry.last ?? entry.mtime))
    }

    private func discoverSessionFiles(stats: inout ProjectSessionScanStats) -> [DiscoveredFile] {
        var discovered: [DiscoveredFile] = []
        for root in claudeRoots {
            collectJSONLFiles(under: root, kind: .claude, into: &discovered, stats: &stats)
        }
        for root in ompRoots {
            collectJSONLFiles(under: root, kind: .omp, into: &discovered, stats: &stats)
        }
        return discovered
    }

    private func collectJSONLFiles(
        under root: URL,
        kind: SourceKind,
        into discovered: inout [DiscoveredFile],
        stats: inout ProjectSessionScanStats
    ) {
        let rootPath = root.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: rootPath), let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for case let item as URL in enumerator {
            guard item.pathExtension == "jsonl", let values = try? item.resourceValues(
                forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
            ), values.isRegularFile == true else {
                continue
            }
            stats.filesStatted += 1
            let mtime = values.contentModificationDate ?? .distantPast
            let size = max(0, values.fileSize ?? 0)
            let key = ProjectPathSanitizer.fileCacheKey(for: item)
            discovered.append(DiscoveredFile(url: item, cacheKey: key, kind: kind, mtime: mtime, size: size))
        }
    }

    private func resolveFile(
        _ file: DiscoveredFile,
        forceReparse: Bool,
        now: Date,
        stats: inout ProjectSessionScanStats,
        updatedKeys: inout Set<String>
    ) -> Bool {
        let mtimeSec = file.mtime.timeIntervalSince1970
        let existing = forceReparse ? nil : cache[file.cacheKey]

        if let existing,
           existing.mtime == mtimeSec,
           existing.size == file.size,
           existing.offset == UInt64(file.size)
        {
            stats.cacheHits += 1
            return false
        }

        let isTailAppend: Bool
        let seed: CachedSessionFile?
        if let existing, UInt64(file.size) > existing.offset, existing.offset > 0 {
            isTailAppend = true
            seed = existing
        } else {
            isTailAppend = false
            seed = nil
        }

        guard let parsed = parseSessionFile(file, existing: seed) else {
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
            now: now,
            activityDate: Self.activityDate(for:)
        )
        updatedKeys.insert(file.cacheKey)
        return true
    }
}

private extension ProjectSessionScanner {
    private func parseSessionFile(
        _ file: DiscoveredFile,
        existing: CachedSessionFile?
    ) -> CachedSessionFile? {
        var daily = existing?.daily ?? [:]
        var identities = existing?.identities ?? [:]
        var activeProject = existing?.lastProject
        var lastSec = existing?.last
        let startOffset = existing?.offset ?? 0
        let clientID = file.kind.clientID

        let newOffset: UInt64
        do {
            newOffset = try JSONLStream.forEachLine(
                in: file.url,
                fromOffset: startOffset,
                followSymlinks: false
            ) { lineData in
                guard Self.mightContainProjectOrUsage(lineData) else { return true }
                guard let json = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any] else {
                    return false
                }
                if let extractedProject = Self.extractProjectIdentity(from: json) {
                    activeProject = extractedProject
                    identities[extractedProject.projectKey] = extractedProject
                }
                guard let project = activeProject,
                      let record = extractUsageRecord(from: json, kind: file.kind) else { return true }

                let dayKey = dates.dayKey(for: record.date)
                let modelKey = record.model.lowercased()
                daily[dayKey, default: [:]][project.projectKey, default: [:]][clientID, default: [:]][
                    modelKey,
                    default: ProjectDayUsage()
                ].add(record.usage)
                identities[project.projectKey] = project

                let tsSec = record.date.timeIntervalSince1970
                if tsSec > (lastSec ?? -Double.infinity) {
                    lastSec = tsSec
                }
                return true
            }
        } catch {
            return nil
        }

        return CachedSessionFile(
            mtime: file.mtime.timeIntervalSince1970,
            size: file.size,
            offset: newOffset,
            last: lastSec,
            lastProject: activeProject,
            identities: identities,
            daily: daily
        )
    }

    private func buildSummary() -> ProjectUsageSummary {
        var merged = ProjectUsageSummary(revision: revision)
        for entry in cache.hot.values {
            merged.merge(ProjectUsageSummary(identities: entry.identities, daily: entry.daily))
        }
        for entry in cache.cold.values {
            merged.merge(ProjectUsageSummary(identities: entry.identities, daily: entry.daily))
        }
        return merged
    }
}
