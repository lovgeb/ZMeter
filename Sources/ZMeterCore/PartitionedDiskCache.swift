import Foundation

public extension ReaderDiskCache {
    /// Default minimum interval between non-forced cold partition rewrites (5 minutes).
    static let defaultColdThrottleInterval: TimeInterval = 5 * 60

    /// Default recency window (24 hours) for classifying entries as hot vs cold.
    static let defaultHotWindow: TimeInterval = 24 * 60 * 60

    /// Bounded write throttle for cold-partition rewrites.
    struct ColdWriteThrottle {
        public let interval: TimeInterval
        public private(set) var lastColdWrite: Date?
        public private(set) var pendingColdWrite = false

        public init(interval: TimeInterval = ReaderDiskCache.defaultColdThrottleInterval) {
            self.interval = interval
        }

        public func canWriteCold(now: Date = Date()) -> Bool {
            guard let lastColdWrite else { return true }
            return now.timeIntervalSince(lastColdWrite) >= interval
        }

        public mutating func shouldWriteCold(
            coldDirty: Bool,
            forceColdWrite: Bool = false,
            now: Date = Date()
        ) -> Bool {
            if forceColdWrite {
                return true
            }
            if coldDirty {
                pendingColdWrite = true
            }
            guard pendingColdWrite else { return false }
            return canWriteCold(now: now)
        }

        public mutating func recordColdWrite(at date: Date = Date()) {
            lastColdWrite = date
            pendingColdWrite = false
        }
    }

    struct PartitionedLoadResult<Cold, Hot> {
        public let cold: Cold?
        public let hot: Hot?
        public let hasPartitionedFiles: Bool
    }

    struct PartitionedSaveResult: Equatable {
        public let coldSaved: Bool
        public let hotSaved: Bool
        public let legacyRemoved: Bool
    }

    static func baseName(for name: String) -> String {
        if name.hasSuffix(".json") {
            return String(name.dropLast(5))
        }
        return name
    }

    static func coldFileName(for name: String) -> String {
        "\(baseName(for: name))-cold.json"
    }

    static func hotFileName(for name: String) -> String {
        "\(baseName(for: name))-hot.json"
    }

    static func coldURL(for name: String, in directory: URL = ReaderDiskCache.cacheDir) -> URL {
        directory.appending(component: coldFileName(for: name))
    }

    static func hotURL(for name: String, in directory: URL = ReaderDiskCache.cacheDir) -> URL {
        directory.appending(component: hotFileName(for: name))
    }

    static func legacyURL(for name: String, in directory: URL = ReaderDiskCache.cacheDir) -> URL {
        directory.appending(component: name)
    }

    static func loadPartitioned<Cold: Decodable, Hot: Decodable>(
        coldType: Cold.Type,
        hotType: Hot.Type,
        name: String,
        in directory: URL = ReaderDiskCache.cacheDir,
        maxBytes: Int = ReaderDiskCache.maxCacheBytes
    ) -> PartitionedLoadResult<Cold, Hot> {
        let fileManager = FileManager.default
        let coldPath = coldURL(for: name, in: directory).path(percentEncoded: false)
        let hotPath = hotURL(for: name, in: directory).path(percentEncoded: false)
        let hasCold = fileManager.fileExists(atPath: coldPath)
        let hasHot = fileManager.fileExists(atPath: hotPath)
        guard hasCold || hasHot else {
            return PartitionedLoadResult(cold: nil, hot: nil, hasPartitionedFiles: false)
        }
        let cold = hasCold
            ? load(coldType, name: coldFileName(for: name), in: directory, maxBytes: maxBytes)
            : nil
        let hot = hasHot
            ? load(hotType, name: hotFileName(for: name), in: directory, maxBytes: maxBytes)
            : nil
        return PartitionedLoadResult(cold: cold, hot: hot, hasPartitionedFiles: true)
    }

    /// Writes the cold and/or hot partition files atomically. Cold is written
    /// before hot so promoted or finalized records are durable before the hot
    /// file drops them. Removes `legacyName` (defaulting to `name`) only when
    /// `removeLegacyIfMigrated` is true and every requested write succeeded.
    @discardableResult
    static func savePartitioned(
        cold: (some Encodable)?,
        hot: (some Encodable)?,
        name: String,
        in directory: URL = ReaderDiskCache.cacheDir,
        legacyName: String? = nil,
        removeLegacyIfMigrated: Bool = false
    ) -> PartitionedSaveResult {
        var coldSaved = false
        var hotSaved = false

        if let cold {
            coldSaved = save(cold, name: coldFileName(for: name), in: directory)
        }
        if let hot {
            hotSaved = save(hot, name: hotFileName(for: name), in: directory)
        }

        let allRequestedSucceeded = (cold == nil || coldSaved) && (hot == nil || hotSaved)
        var legacyRemoved = false
        if removeLegacyIfMigrated, allRequestedSucceeded {
            let targetLegacy = legacyURL(for: legacyName ?? name, in: directory)
            if FileManager.default.fileExists(atPath: targetLegacy.path(percentEncoded: false)) {
                do {
                    try FileManager.default.removeItem(at: targetLegacy)
                    legacyRemoved = true
                } catch {
                    legacyRemoved = false
                }
            }
        }

        return PartitionedSaveResult(coldSaved: coldSaved, hotSaved: hotSaved, legacyRemoved: legacyRemoved)
    }

    static func removePartitioned(
        name: String,
        in directory: URL = ReaderDiskCache.cacheDir,
        extraLegacyNames: [String] = []
    ) {
        let targets = [
            coldURL(for: name, in: directory),
            hotURL(for: name, in: directory),
            legacyURL(for: name, in: directory)
        ] + extraLegacyNames.map { legacyURL(for: $0, in: directory) }
        for target in targets { try? FileManager.default.removeItem(at: target) }
    }
}

/// Manages a disjoint cold + hot dictionary in memory with 24h hot classification,
/// periodic compaction, bounded cold write throttling, and legacy single-file migration.
struct PartitionedDictionaryCache<Entry: Codable> {
    var cold: [String: Entry] = [:]
    var hot: [String: Entry] = [:]
    private(set) var coldGeneration: UInt64 = 0
    private var throttle: ReaderDiskCache.ColdWriteThrottle
    private let hotWindow: TimeInterval
    var coldDirty = false
    var hotDirty = false
    var forceColdWrite = false
    var loaded = false
    private var pendingLegacyName: String?

    init(
        hotWindow: TimeInterval = ReaderDiskCache.defaultHotWindow,
        coldThrottleInterval: TimeInterval = ReaderDiskCache.defaultColdThrottleInterval
    ) {
        self.hotWindow = hotWindow
        throttle = ReaderDiskCache.ColdWriteThrottle(interval: coldThrottleInterval)
    }

    var isEmpty: Bool {
        cold.isEmpty && hot.isEmpty
    }

    var hasPendingLegacyMigration: Bool {
        pendingLegacyName != nil
    }

    subscript(key: String) -> Entry? {
        hot[key] ?? cold[key]
    }

    func forEachEntry(_ body: (String, Entry) -> Void) {
        for (key, entry) in cold { body(key, entry) }
        for (key, entry) in hot { body(key, entry) }
    }

    mutating func advanceColdGeneration() {
        coldGeneration &+= 1
    }

    mutating func loadPartitioned(cold: [String: Entry], hot: [String: Entry]) {
        self.cold = cold
        self.hot = hot
        for key in self.hot.keys {
            self.cold.removeValue(forKey: key)
        }
        advanceColdGeneration()
    }

    mutating func loadLegacy(
        _ entries: [String: Entry],
        legacyName: String,
        now: Date = Date(),
        activityDate: (Entry) -> Date?
    ) {
        partitionEntries(entries, now: now, activityDate: activityDate)
        pendingLegacyName = legacyName
        coldDirty = true
        hotDirty = true
        forceColdWrite = true
    }

    mutating func replaceAll(
        _ entries: [String: Entry],
        now: Date = Date(),
        activityDate: (Entry) -> Date?
    ) {
        partitionEntries(entries, now: now, activityDate: activityDate)
        coldDirty = true
        hotDirty = true
        forceColdWrite = true
    }

    mutating func load(
        name: String,
        in directory: URL,
        now: Date = Date(),
        activityDate: (Entry) -> Date?
    ) {
        let loaded = ReaderDiskCache.loadPartitioned(
            coldType: [String: Entry].self,
            hotType: [String: Entry].self,
            name: name,
            in: directory
        )
        if loaded.hasPartitionedFiles {
            loadPartitioned(cold: loaded.cold ?? [:], hot: loaded.hot ?? [:])
            return
        }

        guard let legacy = ReaderDiskCache.load([String: Entry].self, name: name, in: directory) else { return }
        loadLegacy(legacy, legacyName: name, now: now, activityDate: activityDate)
    }

    mutating func set(
        _ entry: Entry,
        forKey key: String,
        wasCached: Bool,
        now: Date,
        activityDate: (Entry) -> Date?
    ) {
        if wasCached || isHot(entry, now: now, activityDate: activityDate) {
            hot[key] = entry
            hotDirty = true
            if cold.removeValue(forKey: key) != nil {
                coldDirty = true
                advanceColdGeneration()
            }
        } else {
            cold[key] = entry
            coldDirty = true
            advanceColdGeneration()
            if hot.removeValue(forKey: key) != nil {
                hotDirty = true
            }
        }
    }

    mutating func prune(keeping activeKeys: Set<String>) {
        for key in Array(hot.keys) where !activeKeys.contains(key) {
            hot.removeValue(forKey: key)
            hotDirty = true
        }
        var coldChanged = false
        for key in Array(cold.keys) where !activeKeys.contains(key) {
            cold.removeValue(forKey: key)
            coldDirty = true
            forceColdWrite = true
            coldChanged = true
        }
        if coldChanged { advanceColdGeneration() }
    }

    mutating func removeAll(forceWriteWhenEmpty: Bool = false) {
        guard forceWriteWhenEmpty || !isEmpty else { return }
        cold.removeAll()
        hot.removeAll()
        coldDirty = true
        hotDirty = true
        forceColdWrite = true
        advanceColdGeneration()
    }

    mutating func markHotDirty() {
        hotDirty = true
    }

    /// Promotes unchanged hot entries older than `hotWindow` to the cold partition
    /// only when the cold write throttle allows a cold rewrite, preserving crash safety.
    mutating func compactStaleHot(
        now: Date,
        recentlyUpdated: Set<String>,
        activityDate: (Entry) -> Date?
    ) {
        guard throttle.canWriteCold(now: now) || forceColdWrite else { return }
        var staleKeys: [String] = []
        for (key, entry) in hot where !recentlyUpdated.contains(key) {
            if !isHot(entry, now: now, activityDate: activityDate) {
                staleKeys.append(key)
            }
        }
        guard !staleKeys.isEmpty else { return }
        for key in staleKeys {
            if let entry = hot.removeValue(forKey: key) {
                cold[key] = entry
            }
        }
        coldDirty = true
        hotDirty = true
        advanceColdGeneration()
    }

    mutating func persistIfNeeded(
        name: String,
        in directory: URL,
        now: Date = Date(),
        coldPayload: ([String: Entry]) -> some Encodable,
        hotPayload: ([String: Entry]) -> some Encodable
    ) {
        let migrating = pendingLegacyName != nil
        let writeCold = throttle.shouldWriteCold(
            coldDirty: coldDirty,
            forceColdWrite: forceColdWrite || migrating,
            now: now
        )
        let writeHot = hotDirty || migrating
        guard writeCold || writeHot else { return }

        let result = ReaderDiskCache.savePartitioned(
            cold: writeCold ? coldPayload(cold) : nil,
            hot: writeHot ? hotPayload(hot) : nil,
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

    private mutating func partitionEntries(
        _ entries: [String: Entry],
        now: Date,
        activityDate: (Entry) -> Date?
    ) {
        cold = [:]
        hot = [:]
        for (key, entry) in entries {
            if isHot(entry, now: now, activityDate: activityDate) {
                hot[key] = entry
            } else {
                cold[key] = entry
            }
        }
        advanceColdGeneration()
    }

    private func isHot(_ entry: Entry, now: Date, activityDate: (Entry) -> Date?) -> Bool {
        guard let date = activityDate(entry) else { return false }
        return now.timeIntervalSince(date) <= hotWindow
    }
}
