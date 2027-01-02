import Foundation

extension PartitionedDictionaryCache {
    func forEachColdEntry(_ body: (String, Entry) -> Void) {
        for (key, entry) in cold { body(key, entry) }
    }

    func forEachHotEntry(_ body: (String, Entry) -> Void) {
        for (key, entry) in hot { body(key, entry) }
    }

    mutating func persistIfNeeded(name: String, in directory: URL, now: Date = Date()) {
        persistIfNeeded(name: name, in: directory, now: now, coldPayload: { $0 }, hotPayload: { $0 })
    }

    mutating func removeValue(forKey key: String) -> Bool {
        var removed = false
        if hot.removeValue(forKey: key) != nil {
            hotDirty = true
            removed = true
        }
        if cold.removeValue(forKey: key) != nil {
            coldDirty = true
            forceColdWrite = true
            advanceColdGeneration()
            removed = true
        }
        return removed
    }
}

extension PartitionedDictionaryCache where Entry: CachedTranscriptEntry {
    static func transcriptActivityDate(for entry: Entry) -> Date {
        Date(timeIntervalSince1970: max(entry.mtime, entry.last ?? entry.mtime))
    }

    mutating func loadTranscriptIfNeeded(name: String?, in directory: URL, now: Date) {
        guard !loaded else { return }
        loaded = true
        if let name { load(name: name, in: directory, now: now, activityDate: Self.transcriptActivityDate(for:)) }
    }

    mutating func clearAndPersist(name: String?, in directory: URL, now: Date) {
        guard !isEmpty else { return }
        removeAll()
        if let name { persistIfNeeded(name: name, in: directory, now: now) }
    }

    mutating func resolveTranscript(
        key: String,
        stat: TranscriptFileStat,
        window: TranscriptCacheWindow,
        updatedKeys: inout Set<String>,
        canReuse: (Entry) -> Bool = { _ in true },
        parse: (Entry?) -> Entry?
    ) -> Entry? {
        let existingEntry = self[key]
        guard let resolved = ReaderTranscriptCache.resolve(
            cached: existingEntry, stat: stat, window: window, canReuse: canReuse, parse: parse
        ) else { return nil }
        if resolved.updated {
            set(
                resolved.entry, forKey: key, wasCached: existingEntry != nil,
                now: window.now, activityDate: Self.transcriptActivityDate(for:)
            )
            updatedKeys.insert(key)
        }
        return resolved.entry
    }

    mutating func finishTranscriptSync(
        keeping activeKeys: Set<String>,
        updatedKeys: Set<String>,
        name: String?,
        in directory: URL,
        now: Date
    ) {
        prune(keeping: activeKeys)
        compactStaleHot(now: now, recentlyUpdated: updatedKeys, activityDate: Self.transcriptActivityDate(for:))
        if let name { persistIfNeeded(name: name, in: directory, now: now) }
    }
}
