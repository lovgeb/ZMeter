import Foundation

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

    private(set) var coldSessions: [String: DevecoCachedSession] = [:]
    private(set) var hotSessions: [String: DevecoCachedSession] = [:]
    private var throttle: ReaderDiskCache.ColdWriteThrottle
    private let hotWindow: TimeInterval
    private var coldDirty = false
    private var hotDirty = false
    private var forceColdWrite = false
    private var pendingLegacyName: String?
    private(set) var needsLegacyV1Rebuild = false

    init(
        hotWindow: TimeInterval = ReaderDiskCache.defaultHotWindow,
        coldThrottleInterval: TimeInterval = ReaderDiskCache.defaultColdThrottleInterval
    ) {
        self.hotWindow = hotWindow
        throttle = ReaderDiskCache.ColdWriteThrottle(interval: coldThrottleInterval)
    }

    var hasSessions: Bool {
        !coldSessions.isEmpty || !hotSessions.isEmpty
    }

    var hasState: Bool {
        hasSessions || fileSignature != nil || totalRows != 0 || globalWatermark != 0
    }

    var hasBaseline: Bool {
        fileSignature != nil || hasSessions || totalRows > 0
    }

    var hasPendingLegacyMigration: Bool {
        pendingLegacyName != nil
    }

    subscript(sessionID: String) -> DevecoCachedSession? {
        hotSessions[sessionID] ?? coldSessions[sessionID]
    }

    func forEachSession(_ body: (String, DevecoCachedSession) -> Void) {
        for (sessionID, session) in coldSessions {
            body(sessionID, session)
        }
        for (sessionID, session) in hotSessions {
            body(sessionID, session)
        }
    }

    mutating func load(name: String, in directory: URL, now: Date = Date()) {
        let loaded = ReaderDiskCache.loadPartitioned(
            coldType: DevecoColdCache.self,
            hotType: DevecoHotCache.self,
            name: name,
            in: directory
        )
        if loaded.hasPartitionedFiles {
            if let cold = loaded.cold, cold.version == DevecoCacheState.currentVersion {
                coldSessions = cold.sessions
            }
            if let hot = loaded.hot, hot.version == DevecoCacheState.currentVersion {
                hotSessions = hot.sessions
                fileSignature = hot.fileSignature
                globalWatermark = hot.globalWatermark
                totalRows = hot.totalRows
            }
            for sessionID in hotSessions.keys {
                coldSessions.removeValue(forKey: sessionID)
            }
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
        partitionLoadedSessions(legacyV2.sessions, now: now)
        markMigrating(from: name)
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
            partitionLoadedSessions(converted, now: now)
            needsLegacyV1Rebuild = true
            markMigrating(from: candidate)
            return
        }
    }

    mutating func setSession(
        _ session: DevecoCachedSession,
        forKey key: String,
        wasCached: Bool,
        now: Date
    ) {
        if wasCached || isHot(session, now: now) {
            hotSessions[key] = session
            hotDirty = true
            if coldSessions.removeValue(forKey: key) != nil {
                coldDirty = true
            }
        } else {
            coldSessions[key] = session
            coldDirty = true
            if hotSessions.removeValue(forKey: key) != nil {
                hotDirty = true
            }
        }
    }

    mutating func replaceAllSessions(_ rebuilt: [String: DevecoCachedSession], now: Date) {
        partitionLoadedSessions(rebuilt, now: now)
        needsLegacyV1Rebuild = false
        coldDirty = true
        hotDirty = true
        forceColdWrite = true
    }

    mutating func clearAll() {
        fileSignature = nil
        globalWatermark = 0
        totalRows = 0
        coldSessions.removeAll()
        hotSessions.removeAll()
        needsLegacyV1Rebuild = false
        coldDirty = true
        hotDirty = true
        forceColdWrite = true
    }

    mutating func updateFileSignature(_ signature: SQLiteFileSignature?) {
        fileSignature = signature
        hotDirty = true
    }

    mutating func commitMetadata(
        globalWatermark: Int64,
        totalRows: Int64,
        fileSignature: SQLiteFileSignature?
    ) {
        self.globalWatermark = globalWatermark
        self.totalRows = totalRows
        self.fileSignature = fileSignature
        hotDirty = true
    }

    mutating func compactStaleHot(now: Date, recentlyUpdated: Set<String>) {
        guard throttle.canWriteCold(now: now) || forceColdWrite else { return }
        var staleKeys: [String] = []
        for (key, session) in hotSessions where !recentlyUpdated.contains(key) {
            if !isHot(session, now: now) {
                staleKeys.append(key)
            }
        }
        guard !staleKeys.isEmpty else { return }
        for key in staleKeys {
            if let session = hotSessions.removeValue(forKey: key) {
                coldSessions[key] = session
            }
        }
        coldDirty = true
        hotDirty = true
    }

    mutating func persistIfNeeded(name: String, in directory: URL, now: Date = Date()) {
        let migrating = pendingLegacyName != nil
        let writeCold = throttle.shouldWriteCold(
            coldDirty: coldDirty,
            forceColdWrite: forceColdWrite || migrating,
            now: now
        )
        let writeHot = hotDirty || migrating
        guard writeCold || writeHot else { return }

        let coldPayload: DevecoColdCache? = writeCold
            ? DevecoColdCache(sessions: coldSessions)
            : nil
        let hotPayload: DevecoHotCache? = writeHot
            ? DevecoHotCache(
                fileSignature: fileSignature,
                globalWatermark: globalWatermark,
                totalRows: totalRows,
                sessions: hotSessions
            )
            : nil

        let result = ReaderDiskCache.savePartitioned(
            cold: coldPayload,
            hot: hotPayload,
            name: name,
            in: directory,
            legacyName: pendingLegacyName,
            removeLegacyIfMigrated: migrating
        )
        if writeCold, result.coldSaved {
            throttle.recordColdWrite(at: now)
            coldDirty = false
            forceColdWrite = false
        }
        if writeHot, result.hotSaved {
            hotDirty = false
        }
        if migrating, result.coldSaved, result.hotSaved {
            pendingLegacyName = nil
        }
    }

    private mutating func partitionLoadedSessions(_ sessions: [String: DevecoCachedSession], now: Date) {
        coldSessions = [:]
        hotSessions = [:]
        for (sessionID, session) in sessions {
            if isHot(session, now: now) {
                hotSessions[sessionID] = session
            } else {
                coldSessions[sessionID] = session
            }
        }
    }

    private mutating func markMigrating(from legacyName: String) {
        pendingLegacyName = legacyName
        coldDirty = true
        hotDirty = true
        forceColdWrite = true
    }

    private func isHot(_ session: DevecoCachedSession, now: Date) -> Bool {
        guard let lastSec = session.last else { return false }
        return now.timeIntervalSince(Date(timeIntervalSince1970: lastSec)) <= hotWindow
    }
}
