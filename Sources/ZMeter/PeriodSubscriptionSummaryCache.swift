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
        chinese: Bool = prefersChinese,
        currencyContext: CurrencyDisplayContext = .usdFallback
    ) -> PeriodSubscriptionSummary {
        let activeEntries = SubscriptionFmt.activeEntries(subscriptions, in: period, calendar: calendar)
        let allocatedItems = activeEntries.flatMap(\.items)
        let periodTotal = SubscriptionFmt.periodTotal(for: allocatedItems, preferredCurrency: currencyContext.currency)
        let dailyAvg = period.period == .day
            ? nil
            : SubscriptionFmt.periodDailyAverage(
                for: allocatedItems, in: period, calendar: calendar, preferredCurrency: currencyContext.currency
            )
        let isNetIncome = SubscriptionFmt.isNetIncome(for: allocatedItems)
        let roi = SubscriptionROI.evaluate(
            items: allocatedItems, estimatedAPIUSD: period.estimatedCostUSD,
            exchangeRates: currencyContext.exchangeRates
        )
        let precomputed = DashboardView.PrecomputedPeriodAllocation(
            activeEntries: activeEntries, periodTotal: periodTotal, dailyAvg: dailyAvg, isNetIncome: isNetIncome
        )
        let dockSummary = DashboardView.dockPeriodCostSummary(
            subscriptions, precomputed: precomputed, in: period,
            calendar: calendar, chinese: chinese, currencyContext: currencyContext
        )
        let rangeLabel = DashboardView.formatPeriodRangeLabel(
            period, referenceDate: referenceDate, calendar: calendar, chinese: chinese
        )
        let dockTooltip = DashboardView.formatDockCostTooltip(
            dockSummary, activePeriod: period, rangeLabel: rangeLabel,
            roi: roi, chinese: chinese, currencyContext: currencyContext
        )
        return PeriodSubscriptionSummary(
            activeEntries: activeEntries, allocatedItems: allocatedItems, periodTotal: periodTotal,
            dailyAvg: dailyAvg, isNetIncome: isNetIncome, roi: roi,
            dockSummary: dockSummary, dockTooltip: dockTooltip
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
        let pricedTokens: Int
        let hasPartialCostCoverage: Bool
        let unpricedAgentCount: Int
        let bucketTokens: Int
        let calendarIdentifier: Calendar.Identifier
        let timeZone: TimeZone
        let referenceDateDayKey: String
        let chinese: Bool
        let currencyContext: CurrencyDisplayContext

        init(
            subscriptions: [String: [AgentSubscription]],
            period: PeriodSnapshot,
            referenceDate: Date,
            calendar: Calendar,
            chinese: Bool,
            currencyContext: CurrencyDisplayContext = .usdFallback
        ) {
            self.subscriptions = subscriptions
            self.period = period.period
            offset = period.offset
            startKey = period.startKey
            endKey = period.endKey
            calendarStartDate = period.calendarStartDate
            calendarEndDate = period.calendarEndDate
            estimatedCostUSD = period.estimatedCostUSD
            pricedTokens = period.pricedTokens
            hasPartialCostCoverage = period.hasPartialCostCoverage
            unpricedAgentCount = period.unpricedAgentCount
            bucketTokens = period.bucket.tokens
            calendarIdentifier = calendar.identifier
            timeZone = calendar.timeZone
            referenceDateDayKey = SubscriptionFmt.dateKey(from: referenceDate, calendar: calendar)
            self.chinese = chinese
            self.currencyContext = currencyContext
        }
    }

    typealias ComputeHandler = (
        [String: [AgentSubscription]],
        PeriodSnapshot,
        Date,
        Calendar,
        Bool
    ) -> PeriodSubscriptionSummary

    typealias CurrencyComputeHandler = (
        [String: [AgentSubscription]],
        PeriodSnapshot,
        Date,
        Calendar,
        Bool,
        CurrencyDisplayContext
    ) -> PeriodSubscriptionSummary

    private let computeHandler: CurrencyComputeHandler
    private let cache: BoundedFIFOCache<Key, PeriodSubscriptionSummary>

    var maxEntries: Int {
        cache.maxEntries
    }

    var hitCount: Int {
        cache.hitCount
    }

    var missCount: Int {
        cache.missCount
    }

    var count: Int {
        cache.count
    }

    init(
        maxEntries: Int = 8,
        compute: @escaping CurrencyComputeHandler = { subscriptions, period, referenceDate, calendar, chinese, ctx in
            PeriodSubscriptionSummary.compute(
                subscriptions: subscriptions,
                in: period,
                referenceDate: referenceDate,
                calendar: calendar,
                chinese: chinese,
                currencyContext: ctx
            )
        }
    ) {
        cache = BoundedFIFOCache(maxEntries: maxEntries)
        computeHandler = compute
    }

    convenience init(
        maxEntries: Int = 8,
        compute: @escaping ComputeHandler
    ) {
        self.init(maxEntries: maxEntries) { subscriptions, period, referenceDate, calendar, chinese, _ in
            compute(subscriptions, period, referenceDate, calendar, chinese)
        }
    }

    func summary(
        subscriptions: [String: [AgentSubscription]],
        in period: PeriodSnapshot,
        referenceDate: Date,
        calendar: Calendar = .current,
        chinese: Bool = prefersChinese,
        currencyContext: CurrencyDisplayContext = .usdFallback
    ) -> PeriodSubscriptionSummary {
        let hasNonFiniteValue = !period.estimatedCostUSD.isFinite
            || hasNonFiniteSubscriptionAmount(subscriptions)
        return cache.value(
            bypassingCache: hasNonFiniteValue,
            key: {
                Key(
                    subscriptions: subscriptions,
                    period: period,
                    referenceDate: referenceDate,
                    calendar: calendar,
                    chinese: chinese,
                    currencyContext: currencyContext
                )
            },
            compute: {
                computeHandler(subscriptions, period, referenceDate, calendar, chinese, currencyContext)
            }
        )
    }

    func invalidate() {
        cache.invalidate()
    }
}
