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
        var result: [WidgetQuotaBurndownSeries] = []
        for quota in quotas {
            let key = quota.canonicalKey
            guard !key.isEmpty, seenKeys.insert(key).inserted else { continue }
            for window in QuotaHistoryWindow.allCases {
                guard let series = quotaHistorySeries(providerKey: key, window: window),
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
}
