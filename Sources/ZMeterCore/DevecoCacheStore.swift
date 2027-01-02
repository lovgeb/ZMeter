import Foundation

public struct DevecoSummary: Equatable, Sendable {
    /// day key ("yyyy-MM-dd", local) → model id (lowercased) → usage
    public var daily: DailyUsageTable
    public var lastActivity: Date?
    public var revision: UUID?

    public init(
        daily: DailyUsageTable = [:],
        lastActivity: Date? = nil,
        revision: UUID? = nil
    ) {
        self.daily = daily
        self.lastActivity = lastActivity
        self.revision = revision
    }

    public static func == (lhs: DevecoSummary, rhs: DevecoSummary) -> Bool {
        lhs.daily == rhs.daily && lhs.lastActivity == rhs.lastActivity
    }
}

struct DevecoCachedMessage: Codable, Equatable {
    var day: String
    var model: String
    var usage: DayModelUsage
}

struct DevecoCachedSession: Codable {
    var watermark: Int64
    var daily: DailyUsageTable
    var last: Double?
    var messages: [Int64: DevecoCachedMessage]
}

struct DevecoCacheState: Codable {
    static let currentVersion = 2

    var version: Int = currentVersion
    var fileSignature: SQLiteFileSignature?
    var globalWatermark: Int64 = 0
    var totalRows: Int64 = 0
    var sessions: [String: DevecoCachedSession] = [:]
}

private struct DevecoLegacyV1Session: Decodable {
    var watermark: Int64
    var daily: DailyUsageTable
    var last: Double?
}

private struct DevecoColdCache: Codable {
    var version: Int = DevecoCacheState.currentVersion
    var sessions: [String: DevecoCachedSession] = [:]
}

private struct DevecoHotCache: Codable {
    var version: Int = DevecoCacheState.currentVersion
    var fileSignature: SQLiteFileSignature?
    var globalWatermark: Int64 = 0
    var totalRows: Int64 = 0
    var sessions: [String: DevecoCachedSession] = [:]
}

/// Manages DevecoReader's cold/hot partitioned sessions, metadata, compaction,
/// cold write throttling, and legacy v1/v2 single-file migration.
struct DevecoCacheStore {
    var fileSignature: SQLiteFileSignature?
    var globalWatermark: Int64 = 0
    var totalRows: Int64 = 0

    private var cache: PartitionedDictionaryCache<DevecoCachedSession>
    private(set) var needsLegacyV1Rebuild = false

    init(
        hotWindow: TimeInterval = ReaderDiskCache.defaultHotWindow,
        coldThrottleInterval: TimeInterval = ReaderDiskCache.defaultColdThrottleInterval
    ) {
        cache = PartitionedDictionaryCache(
            hotWindow: hotWindow,
            coldThrottleInterval: coldThrottleInterval
        )
    }

    var hasSessions: Bool {
        !cache.isEmpty
    }

    var hasState: Bool {
        hasSessions || fileSignature != nil || totalRows != 0 || globalWatermark != 0
    }

    var hasBaseline: Bool {
        fileSignature != nil || hasSessions || totalRows > 0
    }

    var hasPendingLegacyMigration: Bool {
        cache.hasPendingLegacyMigration
    }

    var coldGeneration: UInt64 {
        cache.coldGeneration
    }

    subscript(sessionID: String) -> DevecoCachedSession? {
        cache[sessionID]
    }

    func forEachSession(_ body: (String, DevecoCachedSession) -> Void) {
        cache.forEachEntry(body)
    }

    func forEachColdSession(_ body: (String, DevecoCachedSession) -> Void) {
        cache.forEachColdEntry(body)
    }

    func forEachHotSession(_ body: (String, DevecoCachedSession) -> Void) {
        cache.forEachHotEntry(body)
    }

    mutating func load(name: String, in directory: URL, now: Date = Date()) {
        let loaded = ReaderDiskCache.loadPartitioned(
            coldType: DevecoColdCache.self,
            hotType: DevecoHotCache.self,
            name: name,
            in: directory
        )
        if loaded.hasPartitionedFiles {
            let coldSessions = loaded.cold?.version == DevecoCacheState.currentVersion
                ? (loaded.cold?.sessions ?? [:])
                : [:]
            let hotSessions: [String: DevecoCachedSession]
            if let hot = loaded.hot, hot.version == DevecoCacheState.currentVersion {
                hotSessions = hot.sessions
                fileSignature = hot.fileSignature
                globalWatermark = hot.globalWatermark
                totalRows = hot.totalRows
            } else {
                hotSessions = [:]
            }
            cache.loadPartitioned(cold: coldSessions, hot: hotSessions)
            return
        }

        if loadLegacyV2(name: name, in: directory, now: now) {
            return
        }
        loadLegacyV1(name: name, in: directory, now: now)
    }

    private mutating func loadLegacyV2(name: String, in directory: URL, now: Date) -> Bool {
        guard let legacyV2 = ReaderDiskCache.load(DevecoCacheState.self, name: name, in: directory),
              legacyV2.version == DevecoCacheState.currentVersion else { return false }
        fileSignature = legacyV2.fileSignature
        globalWatermark = legacyV2.globalWatermark
        totalRows = legacyV2.totalRows
        cache.loadLegacy(legacyV2.sessions, legacyName: name, now: now, activityDate: Self.activityDate(for:))
        return true
    }

    private mutating func loadLegacyV1(name: String, in directory: URL, now: Date) {
        let legacyV1Candidates = name == "deveco-v2.json" ? [name, "deveco-v1.json"] : [name]
        for candidate in legacyV1Candidates {
            guard let legacyV1 = ReaderDiskCache.load(
                [String: DevecoLegacyV1Session].self,
                name: candidate,
                in: directory
            ) else { continue }
            var converted: [String: DevecoCachedSession] = [:]
            var maxWatermark: Int64 = 0
            for (sessionID, entry) in legacyV1 {
                converted[sessionID] = DevecoCachedSession(
                    watermark: entry.watermark,
                    daily: entry.daily,
                    last: entry.last,
                    messages: [:]
                )
                maxWatermark = max(maxWatermark, entry.watermark)
            }
            globalWatermark = maxWatermark
            cache.loadLegacy(converted, legacyName: candidate, now: now, activityDate: Self.activityDate(for:))
            needsLegacyV1Rebuild = true
            return
        }
    }

    mutating func setSession(
        _ session: DevecoCachedSession,
        forKey key: String,
        wasCached: Bool,
        now: Date
    ) {
        cache.set(session, forKey: key, wasCached: wasCached, now: now, activityDate: Self.activityDate(for:))
    }

    mutating func replaceAllSessions(_ rebuilt: [String: DevecoCachedSession], now: Date) {
        cache.replaceAll(rebuilt, now: now, activityDate: Self.activityDate(for:))
        needsLegacyV1Rebuild = false
    }

    mutating func clearAll() {
        fileSignature = nil
        globalWatermark = 0
        totalRows = 0
        needsLegacyV1Rebuild = false
        cache.removeAll(forceWriteWhenEmpty: true)
    }

    mutating func updateFileSignature(_ signature: SQLiteFileSignature?) {
        fileSignature = signature
        cache.markHotDirty()
    }

    mutating func commitMetadata(
        globalWatermark: Int64,
        totalRows: Int64,
        fileSignature: SQLiteFileSignature?
    ) {
        self.globalWatermark = globalWatermark
        self.totalRows = totalRows
        self.fileSignature = fileSignature
        cache.markHotDirty()
    }

    mutating func compactStaleHot(now: Date, recentlyUpdated: Set<String>) {
        cache.compactStaleHot(now: now, recentlyUpdated: recentlyUpdated, activityDate: Self.activityDate(for:))
    }

    mutating func persistIfNeeded(name: String, in directory: URL, now: Date = Date()) {
        let fileSignature = fileSignature
        let globalWatermark = globalWatermark
        let totalRows = totalRows
        cache.persistIfNeeded(
            name: name,
            in: directory,
            now: now,
            coldPayload: { DevecoColdCache(sessions: $0) },
            hotPayload: {
                DevecoHotCache(
                    fileSignature: fileSignature,
                    globalWatermark: globalWatermark,
                    totalRows: totalRows,
                    sessions: $0
                )
            }
        )
    }

    private static func activityDate(for session: DevecoCachedSession) -> Date? {
        session.last.map { Date(timeIntervalSince1970: $0) }
    }
}
