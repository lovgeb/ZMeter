import Foundation
import ZMeterCore

/// Immutable, precomputed subscription summary shared between `DashboardView`,
/// `BottomDockBarView`, and `SubscriptionSectionView` for a single active period.
struct PeriodSubscriptionSummary {
    let activeEntries: [(key: String, items: [AllocatedSubscription])]
    let allocatedItems: [AllocatedSubscription]
    let periodTotal: String?
    let dailyAvg: String?
    let isNetIncome: Bool
    let roi: SubscriptionROI
    let dockSummary: DashboardView.DockPeriodCostSummary
    let dockTooltip: String

    static func compute(
        subscriptions: [String: [AgentSubscription]],
        in period: PeriodSnapshot,
        referenceDate: Date,
        calendar: Calendar = .current,
        chinese: Bool = prefersChinese
    ) -> PeriodSubscriptionSummary {
        let activeEntries = SubscriptionFmt.activeEntries(subscriptions, in: period, calendar: calendar)
        let allocatedItems = activeEntries.flatMap(\.items)
        let periodTotal = SubscriptionFmt.periodTotal(for: allocatedItems)
        let dailyAvg = period.period == .day
            ? nil
            : SubscriptionFmt.periodDailyAverage(for: allocatedItems, in: period, calendar: calendar)
        let isNetIncome = SubscriptionFmt.isNetIncome(for: allocatedItems)
        let roi = SubscriptionROI.evaluate(items: allocatedItems, estimatedAPIUSD: period.estimatedCostUSD)
        let precomputed = DashboardView.PrecomputedPeriodAllocation(
            activeEntries: activeEntries,
            periodTotal: periodTotal,
            dailyAvg: dailyAvg,
            isNetIncome: isNetIncome
        )
        let dockSummary = DashboardView.dockPeriodCostSummary(
            subscriptions, precomputed: precomputed, in: period, calendar: calendar, chinese: chinese
        )
        let rangeLabel = DashboardView.formatPeriodRangeLabel(
            period, referenceDate: referenceDate, calendar: calendar, chinese: chinese
        )
        let dockTooltip = DashboardView.formatDockCostTooltip(
            dockSummary, activePeriod: period, rangeLabel: rangeLabel, roi: roi, chinese: chinese
        )
        return PeriodSubscriptionSummary(
            activeEntries: activeEntries,
            allocatedItems: allocatedItems,
            periodTotal: periodTotal,
            dailyAvg: dailyAvg,
            isNetIncome: isNetIncome,
            roi: roi,
            dockSummary: dockSummary,
            dockTooltip: dockTooltip
        )
    }
}

/// Bounded, keyed cache for `PeriodSubscriptionSummary` so unrelated `Store` updates
/// (such as 30-second countdown ticks or live-agent refreshes) and hover interactions
/// reuse the active period summary in O(1) time without repeating calendar arithmetic.
final class PeriodSubscriptionSummaryCache {
    struct Key: Hashable {
        let subscriptions: [String: [AgentSubscription]]
        let period: TimePeriod
        let offset: Int
        let startKey: String
        let endKey: String
        let calendarStartDate: Date
        let calendarEndDate: Date
        let estimatedCostUSD: Double
        let hasPartialCostCoverage: Bool
        let unpricedAgentCount: Int
        let bucketTokens: Int
        let calendarIdentifier: Calendar.Identifier
        let timeZone: TimeZone
        let referenceDateDayKey: String
        let chinese: Bool

        init(
            subscriptions: [String: [AgentSubscription]],
            period: PeriodSnapshot,
            referenceDate: Date,
            calendar: Calendar,
            chinese: Bool
        ) {
            self.subscriptions = subscriptions
            self.period = period.period
            offset = period.offset
            startKey = period.startKey
            endKey = period.endKey
            calendarStartDate = period.calendarStartDate
            calendarEndDate = period.calendarEndDate
            estimatedCostUSD = period.estimatedCostUSD
            hasPartialCostCoverage = period.hasPartialCostCoverage
            unpricedAgentCount = period.unpricedAgentCount
            bucketTokens = period.bucket.tokens
            calendarIdentifier = calendar.identifier
            timeZone = calendar.timeZone
            referenceDateDayKey = SubscriptionFmt.dateKey(from: referenceDate, calendar: calendar)
            self.chinese = chinese
        }
    }

    typealias ComputeHandler = (
        [String: [AgentSubscription]],
        PeriodSnapshot,
        Date,
        Calendar,
        Bool
    ) -> PeriodSubscriptionSummary

    let maxEntries: Int
    private let computeHandler: ComputeHandler
    private var storage: [Key: PeriodSubscriptionSummary] = [:]
    private var insertionOrder: [Key] = []

    private(set) var hitCount = 0
    private(set) var missCount = 0

    var count: Int {
        storage.count
    }

    init(
        maxEntries: Int = 8,
        compute: @escaping ComputeHandler = { subscriptions, period, referenceDate, calendar, chinese in
            PeriodSubscriptionSummary.compute(
                subscriptions: subscriptions,
                in: period,
                referenceDate: referenceDate,
                calendar: calendar,
                chinese: chinese
            )
        }
    ) {
        self.maxEntries = max(1, maxEntries)
        computeHandler = compute
    }

    func summary(
        subscriptions: [String: [AgentSubscription]],
        in period: PeriodSnapshot,
        referenceDate: Date,
        calendar: Calendar = .current,
        chinese: Bool = prefersChinese
    ) -> PeriodSubscriptionSummary {
        let hasNonFiniteValue = !period.estimatedCostUSD.isFinite
            || subscriptions.values.contains { entries in entries.contains { !$0.amount.isFinite } }
        if hasNonFiniteValue {
            missCount += 1
            return computeHandler(subscriptions, period, referenceDate, calendar, chinese)
        }
        let key = Key(
            subscriptions: subscriptions,
            period: period,
            referenceDate: referenceDate,
            calendar: calendar,
            chinese: chinese
        )
        if let cached = storage[key] {
            hitCount += 1
            return cached
        }
        missCount += 1
        let computed = computeHandler(subscriptions, period, referenceDate, calendar, chinese)
        if storage.count >= maxEntries, !insertionOrder.isEmpty {
            let evicted = insertionOrder.removeFirst()
            storage.removeValue(forKey: evicted)
        }
        storage[key] = computed
        insertionOrder.append(key)
        return computed
    }

    func invalidate() {
        storage.removeAll(keepingCapacity: true)
        insertionOrder.removeAll(keepingCapacity: true)
    }
}
