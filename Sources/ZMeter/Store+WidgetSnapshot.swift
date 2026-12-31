import Foundation
import ZMeterCore
import ZMeterShared

extension Store {
    func makeWidgetDailyUsageHistory() -> [WidgetDailyUsageBar]? {
        guard let snap = snapshot, !snap.recentDays.isEmpty else { return nil }
        let bars = snap.recentDays.suffix(WidgetSnapshot.maxDailyUsageHistoryDays).map { day in
            WidgetDailyUsageBar(date: day.date, totalTokens: day.totalTokens)
        }
        return bars.isEmpty ? nil : bars
    }

    func makeWidgetSpendBudget(at timestamp: Date) -> WidgetSpendBudgetSummary? {
        guard let snap = snapshot else { return nil }
        let dayPeriod = snap.period(.day, offset: 0)
        let monthPeriod = snap.period(.month, offset: 0)
        let dailyEval = SpendBudgetEvaluator.evaluatePeriod(
            dayPeriod,
            settings: quotaSettings,
            referenceDate: timestamp,
            calendar: snap.calendar
        ).map(WidgetSpendBudgetEvaluation.init)
        let monthlyEval = SpendBudgetEvaluator.evaluatePeriod(
            monthPeriod,
            settings: quotaSettings,
            referenceDate: timestamp,
            calendar: snap.calendar
        ).map(WidgetSpendBudgetEvaluation.init)
        let hasSpendData = dayPeriod.estimatedCostUSD > 0
            || monthPeriod.estimatedCostUSD > 0
            || dailyEval != nil
            || monthlyEval != nil
        guard hasSpendData else { return nil }
        return WidgetSpendBudgetSummary(
            dailySpentUSD: dayPeriod.estimatedCostUSD,
            monthlySpentUSD: monthPeriod.estimatedCostUSD,
            dailyEvaluation: dailyEval,
            monthlyEvaluation: monthlyEval,
            hasPartialCostCoverage: dayPeriod.hasPartialCostCoverage || monthPeriod.hasPartialCostCoverage
        )
    }

    func makeWidgetQuotaBurndown() -> [WidgetQuotaBurndownSeries]? {
        var seenKeys: Set<String> = []
        let allAccountKeys = Set(quotas.map(\.accountKey))
        var result: [WidgetQuotaBurndownSeries] = []
        for quota in quotas {
            let key = quota.accountKey.isEmpty ? quota.canonicalKey : quota.accountKey
            guard !key.isEmpty, seenKeys.insert(key).inserted else { continue }
            for window in QuotaHistoryWindow.allCases {
                let series = resolvedQuotaHistorySeries(
                    for: quota,
                    accountKey: key,
                    window: window,
                    allAccountKeys: allAccountKeys
                )
                guard let series,
                      let activeCycle = series.activeCycle,
                      !activeCycle.samples.isEmpty else { continue }
                let resetsAt = window == .session
                    ? (quota.sessionResetsAt ?? activeCycle.resetsAt)
                    : (quota.weeklyResetsAt ?? activeCycle.resetsAt)
                let windowDuration = window == .session
                    ? (quota.sessionWindowDuration ?? activeCycle.windowDuration)
                    : (quota.weeklyWindowDuration ?? activeCycle.windowDuration)
                result.append(
                    WidgetQuotaBurndownSeries(
                        providerKey: key,
                        window: window,
                        resetsAt: resetsAt,
                        windowDuration: windowDuration,
                        samples: activeCycle.samples,
                        lastCapturedAt: activeCycle.lastCapturedAt
                    )
                )
            }
        }
        return result.isEmpty ? nil : result
    }

    private func resolvedQuotaHistorySeries(
        for quota: ProviderQuota,
        accountKey: String,
        window: QuotaHistoryWindow,
        allAccountKeys: Set<String>
    ) -> QuotaWindowSeries? {
        if let exact = quotaHistorySeries(providerKey: accountKey, window: window) {
            return exact
        }
        if accountKey != quota.canonicalKey, !allAccountKeys.contains(quota.canonicalKey) {
            return quotaHistorySeries(providerKey: quota.canonicalKey, window: window)
        }
        return nil
    }
}
