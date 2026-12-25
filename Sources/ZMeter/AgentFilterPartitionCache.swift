import Foundation
import ZMeterCore

struct AgentFilterPartitionCacheKey: Hashable {
    let agentIDs: [String]
    let activeAgent: String?
    let allLabel: String
    let availableWidth: CGFloat
}

struct AgentFilterPartitionDecision {
    let promotedIndex: Int?
    let visibleCount: Int

    func apply(to agentTotals: [ModelSegment]) -> AgentFilterLayout.Partition {
        guard let promotedIndex else {
            return AgentFilterLayout.Partition(
                visible: Array(agentTotals.prefix(visibleCount)),
                overflow: Array(agentTotals.dropFirst(visibleCount))
            )
        }
        var ordered = agentTotals
        let chosen = ordered.remove(at: promotedIndex)
        ordered.insert(chosen, at: 0)
        return AgentFilterLayout.Partition(
            visible: Array(ordered.prefix(visibleCount)),
            overflow: Array(ordered.dropFirst(visibleCount))
        )
    }
}

/// Bounded main-thread cache for `AgentFilterLayout.partition` split decisions so unchanged
/// `DashboardView` updates reuse the layout without repeating AppKit text measurement.
final class AgentFilterPartitionCache: @unchecked Sendable {
    static let shared = AgentFilterPartitionCache()
    static let defaultMaxEntries = 64

    let maxEntries: Int
    private let lock = NSLock()
    private var entries: [AgentFilterPartitionCacheKey: AgentFilterPartitionDecision] = [:]
    private var insertionOrder: [AgentFilterPartitionCacheKey] = []
    private var hits = 0
    private var misses = 0

    init(maxEntries: Int = defaultMaxEntries) {
        self.maxEntries = max(1, maxEntries)
    }

    var count: Int {
        lock.withLock { entries.count }
    }

    var hitCount: Int {
        lock.withLock { hits }
    }

    var missCount: Int {
        lock.withLock { misses }
    }

    func decision(for key: AgentFilterPartitionCacheKey) -> AgentFilterPartitionDecision? {
        lock.withLock {
            guard let decision = entries[key] else {
                misses += 1
                return nil
            }
            hits += 1
            return decision
        }
    }

    func store(_ decision: AgentFilterPartitionDecision, for key: AgentFilterPartitionCacheKey) {
        lock.withLock {
            if entries[key] == nil {
                insertionOrder.append(key)
                if insertionOrder.count > maxEntries {
                    let evicted = insertionOrder.removeFirst()
                    entries.removeValue(forKey: evicted)
                }
            }
            entries[key] = decision
        }
    }

    func clear() {
        lock.withLock {
            entries.removeAll(keepingCapacity: false)
            insertionOrder.removeAll(keepingCapacity: false)
            hits = 0
            misses = 0
        }
    }
}

extension AgentFilterLayout {
    static func partition(
        agentTotals: [ModelSegment],
        activeAgent: String?,
        allLabel: String = L("All"),
        availableWidth: CGFloat = defaultAvailableWidth,
        measureWidth: ((String) -> CGFloat)? = nil
    ) -> Partition {
        guard !agentTotals.isEmpty else {
            return Partition(visible: [], overflow: [])
        }
        if let measureWidth {
            let decision = computePartitionDecision(
                agentTotals: agentTotals,
                activeAgent: activeAgent,
                allLabel: allLabel,
                availableWidth: availableWidth,
                measureWidth: measureWidth
            )
            return decision.apply(to: agentTotals)
        }
        let defaultMeasure: (String) -> CGFloat = { measureTextWidth($0) }
        guard Thread.isMainThread, availableWidth.isFinite else {
            let decision = computePartitionDecision(
                agentTotals: agentTotals,
                activeAgent: activeAgent,
                allLabel: allLabel,
                availableWidth: availableWidth,
                measureWidth: defaultMeasure
            )
            return decision.apply(to: agentTotals)
        }
        let cacheKey = AgentFilterPartitionCacheKey(
            agentIDs: agentTotals.map(\.model),
            activeAgent: activeAgent,
            allLabel: allLabel,
            availableWidth: availableWidth
        )
        if let cached = AgentFilterPartitionCache.shared.decision(for: cacheKey) {
            return cached.apply(to: agentTotals)
        }
        let decision = computePartitionDecision(
            agentTotals: agentTotals,
            activeAgent: activeAgent,
            allLabel: allLabel,
            availableWidth: availableWidth,
            measureWidth: defaultMeasure
        )
        AgentFilterPartitionCache.shared.store(decision, for: cacheKey)
        return decision.apply(to: agentTotals)
    }

    private static func computePartitionDecision(
        agentTotals: [ModelSegment],
        activeAgent: String?,
        allLabel: String,
        availableWidth: CGFloat,
        measureWidth: (String) -> CGFloat
    ) -> AgentFilterPartitionDecision {
        let allWidth = allPillWidth(label: allLabel, measureWidth: measureWidth)
        let deltas = agentTotals.map {
            expansionDelta(for: AgentStyle.displayName(for: $0.model), measureWidth: measureWidth)
        }
        var overflowSlotCache: [Int: CGFloat] = [:]
        let initialCount = fitCount(
            deltas: deltas,
            allWidth: allWidth,
            availableWidth: availableWidth,
            overflowSlotCache: &overflowSlotCache,
            measureWidth: measureWidth
        )
        let activeIndex = activeAgent.flatMap { active in
            agentTotals.firstIndex { $0.model == active }
        }
        if let idx = activeIndex, idx >= initialCount {
            var reorderedDeltas = deltas
            let chosenDelta = reorderedDeltas.remove(at: idx)
            reorderedDeltas.insert(chosenDelta, at: 0)
            let finalCount = fitCount(
                deltas: reorderedDeltas,
                allWidth: allWidth,
                availableWidth: availableWidth,
                overflowSlotCache: &overflowSlotCache,
                measureWidth: measureWidth
            )
            return AgentFilterPartitionDecision(promotedIndex: idx, visibleCount: finalCount)
        }
        return AgentFilterPartitionDecision(promotedIndex: nil, visibleCount: initialCount)
    }

    /// Reserves static horizontal space for one expanded active chip within `availableWidth`
    /// so selecting any visible chip pins its label open without changing visible membership
    /// or reflowing on pointer hover.
    private static func fitCount(
        deltas: [CGFloat],
        allWidth: CGFloat,
        availableWidth: CGFloat,
        overflowSlotCache: inout [Int: CGFloat],
        measureWidth: (String) -> CGFloat
    ) -> Int {
        guard !deltas.isEmpty else { return 0 }
        var prefixMaxDeltas: [CGFloat] = []
        prefixMaxDeltas.reserveCapacity(deltas.count)
        var runningMax: CGFloat = 0
        for delta in deltas {
            runningMax = max(runningMax, delta)
            prefixMaxDeltas.append(runningMax)
        }
        for count in stride(from: deltas.count, through: 1, by: -1) {
            let overflowCount = deltas.count - count
            let overflowSlot: CGFloat
            if overflowCount > 0 {
                if let cachedSlot = overflowSlotCache[overflowCount] {
                    overflowSlot = cachedSlot
                } else {
                    let measured = itemSpacing + overflowPillWidth(count: overflowCount, measureWidth: measureWidth)
                    overflowSlotCache[overflowCount] = measured
                    overflowSlot = measured
                }
            } else {
                overflowSlot = 0
            }
            let collapsedTotal = allWidth + CGFloat(count) * (itemSpacing + collapsedChipWidth) + overflowSlot
            if collapsedTotal + prefixMaxDeltas[count - 1] <= availableWidth {
                return count
            }
        }
        return 1
    }
}
