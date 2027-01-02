import Foundation

struct ColdAutoClawAggregate {
    let generation: UInt64
    let hourStamp: String
    let summary: AutoClawSummary
    let coldHourStamps: Set<String>
    let includedColdCurrentHour: Bool

    func isValid(forHourStamp nowHourStamp: String) -> Bool {
        hourStamp == nowHourStamp
            || (!includedColdCurrentHour && !coldHourStamps.contains(nowHourStamp))
    }
}

extension AutoClawReader {
    func rebuildCachedSummary(nowHourStamp: String, stats: inout AutoClawScanStats) {
        let cold = coldAggregateBase(nowHourStamp: nowHourStamp)
        var merged = cold.summary
        cache.forEachHotEntry { _, entry in
            merged.merge(
                entry,
                mtime: Date(timeIntervalSince1970: entry.mtime),
                nowHourStamp: nowHourStamp
            )
        }
        dailyRevision &+= 1
        merged.dailyRevision = dailyRevision
        cachedSummary = merged
        cachedSummaryHourStamp = nowHourStamp
        stats.summaryMerges += 1
        summaryMergeCount += 1
    }

    func computeCurrentHourStats(nowHourStamp: String) -> ReaderHourStats? {
        var current: ReaderHourStats?
        for entry in cache.hot.values where entry.hourStamp == nowHourStamp && entry.hourTokens > 0 {
            var next = current ?? ReaderHourStats()
            next.add(ReaderHourStats(tokens: entry.hourTokens, messages: entry.hourMessages))
            current = next
        }
        let checkCold = cachedColdAggregate == nil
            || cachedColdAggregate?.coldHourStamps.contains(nowHourStamp) == true
        if checkCold {
            cache.forEachColdEntry { _, entry in
                guard entry.hourStamp == nowHourStamp, entry.hourTokens > 0 else { return }
                var next = current ?? ReaderHourStats()
                next.add(ReaderHourStats(tokens: entry.hourTokens, messages: entry.hourMessages))
                current = next
            }
        }
        return current
    }

    private func coldAggregateBase(nowHourStamp: String) -> ColdAutoClawAggregate {
        let currentGeneration = cache.coldGeneration
        if let cachedColdAggregate,
           cachedColdAggregate.generation == currentGeneration,
           cachedColdAggregate.isValid(forHourStamp: nowHourStamp)
        {
            return cachedColdAggregate
        }
        var summary = AutoClawSummary()
        var coldHourStamps = Set<String>()
        cache.forEachColdEntry { _, entry in
            summary.merge(
                entry,
                mtime: Date(timeIntervalSince1970: entry.mtime),
                nowHourStamp: nowHourStamp
            )
            if entry.hourTokens > 0 {
                coldHourStamps.insert(entry.hourStamp)
            }
        }
        let rebuilt = ColdAutoClawAggregate(
            generation: currentGeneration,
            hourStamp: nowHourStamp,
            summary: summary,
            coldHourStamps: coldHourStamps,
            includedColdCurrentHour: summary.currentHour != nil
        )
        cachedColdAggregate = rebuilt
        coldSummaryRebuildCount += 1
        return rebuilt
    }
}
