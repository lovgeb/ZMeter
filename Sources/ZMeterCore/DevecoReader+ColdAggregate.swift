import Foundation

struct ColdDevecoAggregate {
    let generation: UInt64
    let daily: DailyUsageTable
    let lastActivity: Date?
}

extension DevecoReader {
    func merged() -> DevecoSummary {
        mergeCount += 1
        let cold = coldAggregateBase()
        var daily = cold.daily
        var last = cold.lastActivity
        store.forEachHotSession { _, entry in
            DayModelUsage.merge(entry.daily, into: &daily)
            if let entryLastSec = entry.last {
                let entryLast = Date(timeIntervalSince1970: entryLastSec)
                if entryLast > (last ?? .distantPast) { last = entryLast }
            }
        }
        return DevecoSummary(daily: daily, lastActivity: last, revision: UUID())
    }

    private func coldAggregateBase() -> ColdDevecoAggregate {
        let currentGeneration = store.coldGeneration
        if let cachedColdAggregate, cachedColdAggregate.generation == currentGeneration {
            return cachedColdAggregate
        }
        var daily: DailyUsageTable = [:]
        var last: Date?
        store.forEachColdSession { _, entry in
            DayModelUsage.merge(entry.daily, into: &daily)
            if let entryLastSec = entry.last {
                let entryLast = Date(timeIntervalSince1970: entryLastSec)
                if entryLast > (last ?? .distantPast) { last = entryLast }
            }
        }
        let rebuilt = ColdDevecoAggregate(
            generation: currentGeneration,
            daily: daily,
            lastActivity: last
        )
        cachedColdAggregate = rebuilt
        coldMergeCount += 1
        return rebuilt
    }
}
