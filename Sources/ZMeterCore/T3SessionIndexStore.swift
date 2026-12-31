import Foundation

/// Inputs for a single T3 session index synchronization request.
struct T3SessionSyncRequest {
    let now: Date
    let timeZone: TimeZone
    let pricingResolver: LocalPricingResolver
    let pricingFingerprint: String
    let forceFullScan: Bool

    var timeZoneID: String { timeZone.identifier }
}

/// Decoded batch of turns returned from a full or incremental SQLite query.
struct T3SessionDeltaBatch {
    var finalizedBySession: [String: (agentID: String, turns: [T3SessionRawTurn])] = [:]
    var pendingBySession: [String: (agentID: String, turns: [T3SessionRawTurn])] = [:]
    var nextPendingRowIDs = Set<Int64>()
    var rowsScanned = 0

    mutating func record(opaqueID: String, agentID: String, turn: T3SessionRawTurn, supportsRowID: Bool) {
        if supportsRowID, !turn.isCompleted {
            var bucket = pendingBySession[opaqueID] ?? (agentID: agentID, turns: [])
            bucket.turns.append(turn)
            pendingBySession[opaqueID] = bucket
        } else {
            var bucket = finalizedBySession[opaqueID] ?? (agentID: agentID, turns: [])
            bucket.turns.append(turn)
            finalizedBySession[opaqueID] = bucket
        }
    }
}

struct T3SessionCacheMetadata: Equatable {
    var totalTurnCount: Int
    var finalizedUpToRowID: Int64
    var pendingRowIDs: [Int64]
    var supportsRowID: Bool
    var fileSignature: SQLiteFileSignature?
    var timeZoneID: String
    var maxTurnsPerSession: Int
    var pricingFingerprint: String
}

/// Manages partitioned cold/hot disk persistence, `ColdWriteThrottle`, and
/// incremental `rowid` folding for T3 sessions.
struct T3SessionIndexStore {
    static let maxPendingBindParams = 500

    let cacheName: String?
    let cacheDir: URL
    let maxTurnsPerSession: Int
    let hotWindow: TimeInterval
    var coldThrottle: ReaderDiskCache.ColdWriteThrottle
    var loaded = false
    var cold: [String: T3CachedSessionEntry] = [:]
    var hot: [String: T3CachedSessionEntry] = [:]
    var metadata: T3SessionCacheMetadata?
    var coldDirty = false
    var hotDirty = false
    var forceColdWrite = false
    var cachedIndexedSessions: [IndexedSession]?

    init(
        cacheName: String?,
        cacheDir: URL = ReaderDiskCache.cacheDir,
        coldThrottleInterval: TimeInterval = ReaderDiskCache.defaultColdThrottleInterval,
        hotWindow: TimeInterval = ReaderDiskCache.defaultHotWindow,
        maxTurnsPerSession: Int = SessionIndexScanner.defaultMaxTurnsPerSession
    ) {
        self.cacheName = cacheName
        self.cacheDir = cacheDir
        self.maxTurnsPerSession = max(1, maxTurnsPerSession)
        self.hotWindow = hotWindow
        coldThrottle = ReaderDiskCache.ColdWriteThrottle(interval: coldThrottleInterval)
    }

    static func derivedCacheName(from scannerCacheName: String?) -> String? {
        guard let scannerCacheName else { return nil }
        return "\(ReaderDiskCache.baseName(for: scannerCacheName))-t3.json"
    }

    mutating func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let cacheName else { return }

        let result = ReaderDiskCache.loadPartitioned(
            coldType: T3SessionColdCache.self,
            hotType: T3SessionHotCache.self,
            name: cacheName,
            in: cacheDir
        )
        guard result.hasPartitionedFiles,
              let coldPayload = result.cold,
              let hotPayload = result.hot else { return }

        var loadedCold = coldPayload.sessions
        let loadedHot = hotPayload.sessions
        for key in loadedHot.keys {
            loadedCold.removeValue(forKey: key)
        }
        cold = loadedCold
        hot = loadedHot
        metadata = T3SessionCacheMetadata(
            totalTurnCount: hotPayload.totalTurnCount,
            finalizedUpToRowID: hotPayload.finalizedUpToRowID,
            pendingRowIDs: hotPayload.pendingRowIDs,
            supportsRowID: hotPayload.supportsRowID,
            fileSignature: hotPayload.fileSignature,
            timeZoneID: hotPayload.timeZoneID,
            maxTurnsPerSession: hotPayload.maxTurnsPerSession,
            pricingFingerprint: hotPayload.pricingFingerprint
        )
        cachedIndexedSessions = nil
    }

    mutating func clearIfNeeded() {
        let hadState = metadata != nil || !cold.isEmpty || !hot.isEmpty
        cold.removeAll()
        hot.removeAll()
        metadata = nil
        coldDirty = false
        hotDirty = false
        forceColdWrite = false
        cachedIndexedSessions = nil
        if hadState, let cacheName {
            ReaderDiskCache.removePartitioned(name: cacheName, in: cacheDir)
        }
    }

    mutating func cachedSessionsIfIdle(
        signature: SQLiteFileSignature?,
        request: T3SessionSyncRequest,
        dates: ReaderDateParsers
    ) -> [IndexedSession]? {
        guard !request.forceFullScan,
              let signature,
              let meta = metadata,
              meta.fileSignature == signature,
              matchesConfig(meta, request: request) else { return nil }
        return materializeAll(dates: dates, pricingResolver: request.pricingResolver)
    }

    func isWatermarkUnchanged(
        _ watermark: T3SessionWatermark,
        request: T3SessionSyncRequest
    ) -> Bool {
        guard !request.forceFullScan,
              watermark.supportsRowID,
              let meta = metadata,
              meta.supportsRowID,
              matchesConfig(meta, request: request) else { return false }
        return meta.totalTurnCount == watermark.totalTurnCount
            && meta.finalizedUpToRowID == watermark.maxRowID
            && meta.pendingRowIDs.isEmpty
    }

    mutating func updateSignatureOnly(
        _ signature: SQLiteFileSignature?,
        now: Date
    ) -> (coldWritten: Bool, hotWritten: Bool) {
        guard metadata != nil else { return (false, false) }
        metadata?.fileSignature = signature
        hotDirty = true
        return persistIfNeeded(now: now)
    }

    func incrementalCursor(
        watermark: T3SessionWatermark,
        request: T3SessionSyncRequest
    ) -> (lastRowID: Int64, pendingRowIDs: [Int64])? {
        guard !request.forceFullScan,
              watermark.supportsRowID,
              let meta = metadata,
              meta.supportsRowID,
              matchesConfig(meta, request: request) else { return nil }
        let withinBounds = watermark.totalTurnCount >= meta.totalTurnCount
            && watermark.maxRowID >= meta.finalizedUpToRowID
            && meta.pendingRowIDs.count <= Self.maxPendingBindParams
        guard withinBounds else { return nil }
        let hasBaseline = meta.finalizedUpToRowID > 0 || meta.totalTurnCount == 0
        guard hasBaseline else { return nil }
        return (meta.finalizedUpToRowID, meta.pendingRowIDs)
    }
}
