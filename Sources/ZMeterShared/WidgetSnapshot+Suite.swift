import Foundation

public extension WidgetSnapshot {
    /// Maximum number of daily usage history bars persisted in `WidgetSnapshot`.
    static let maxDailyUsageHistoryDays = 30

    /// Maximum number of provider cards displayed in `.systemExtraLarge` before collapsing into `+N more`.
    static let maxExtraLargeWidgetProviders = 8

    /// Returns the bounded visible cards and overflow count for `.systemExtraLarge` widgets.
    func extraLargeWidgetDisplaySlice(
        forProviderKey rawKey: String?,
        maxVisible: Int = WidgetSnapshot.maxExtraLargeWidgetProviders
    ) -> WidgetLargeDisplaySlice {
        largeWidgetDisplaySlice(forProviderKey: rawKey, maxVisible: maxVisible)
    }

    /// Returns the downsampled burndown series for `providerKey` (accountKey or canonicalKey)
    /// and `window`, falling back to canonicalKey only for legacy single-account series.
    func burndownSeries(
        forProviderKey rawKey: String,
        window: QuotaHistoryWindow
    ) -> WidgetQuotaBurndownSeries? {
        let normalizedAccount = QuotaParser.accountKey(for: rawKey)
        let lookupKey = normalizedAccount.isEmpty ? rawKey.lowercased() : normalizedAccount
        if let exact = quotaBurndown?.first(where: {
            $0.providerKey == lookupKey && $0.window == window
        }) {
            return exact
        }
        let canonicalFallback = QuotaParser.providerKey(fromAccountKey: lookupKey)
        guard !canonicalFallback.isEmpty,
              canonicalFallback != lookupKey,
              !quotas.contains(where: { $0.accountKey == canonicalFallback }) else { return nil }
        return quotaBurndown?.first {
            $0.providerKey == canonicalFallback && $0.window == window
        }
    }

    /// Sanitizes and caps daily usage history bars to the most recent 30 days.
    static func sanitizedDailyUsageHistory(_ raw: [WidgetDailyUsageBar]?) -> [WidgetDailyUsageBar]? {
        guard let raw else { return nil }
        let sorted = raw.sorted { $0.date < $1.date }
        if sorted.count <= maxDailyUsageHistoryDays {
            return sorted
        }
        return Array(sorted.suffix(maxDailyUsageHistoryDays))
    }

    /// Sanitizes, caps each series to 48 points, and deterministically sorts burndown series.
    static func sanitizedQuotaBurndown(_ raw: [WidgetQuotaBurndownSeries]?) -> [WidgetQuotaBurndownSeries]? {
        guard let raw else { return nil }
        return raw
            .filter { !$0.providerKey.isEmpty }
            .map { series in
                WidgetQuotaBurndownSeries(
                    providerKey: series.providerKey,
                    window: series.window,
                    resetsAt: series.resetsAt,
                    windowDuration: series.windowDuration,
                    samples: series.samples,
                    lastCapturedAt: series.lastCapturedAt
                )
            }
            .sorted { lhs, rhs in
                if lhs.providerKey != rhs.providerKey {
                    return lhs.providerKey < rhs.providerKey
                }
                return lhs.window.rawValue < rhs.window.rawValue
            }
    }

    static func makePlaceholderDailyUsageHistory(now: Date) -> [WidgetDailyUsageBar] {
        let dailyTokens: [Int] = [
            12_000_000, 18_000_000, 14_500_000, 23_500_000, 20_500_000, 10_200_000, 16_300_000,
            26_500_000, 21_800_000, 29_100_000, 19_200_000, 25_200_000, 32_500_000, 42_800_000
        ]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let todayStart = calendar.startOfDay(for: now)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"

        let totalCount = dailyTokens.count
        return dailyTokens.enumerated().map { index, tokens in
            let offset = index - (totalCount - 1)
            let dayDate = calendar.date(byAdding: .day, value: offset, to: todayStart) ?? todayStart
            return WidgetDailyUsageBar(
                date: formatter.string(from: dayDate),
                totalTokens: tokens
            )
        }
    }

    static func makePlaceholderSpendBudget() -> WidgetSpendBudgetSummary {
        let dailyEval = WidgetSpendBudgetEvaluation(
            period: .day,
            spentUSD: 14.80,
            capUSD: 25.00,
            clampedProgress: 14.80 / 25.00,
            percentUsed: 59,
            remainingUSD: 10.20,
            overageUSD: 0,
            severity: .normal,
            pace: .onPace,
            hasPartialCostCoverage: false
        )
        let monthlyEval = WidgetSpendBudgetEvaluation(
            period: .month,
            spentUSD: 186.40,
            capUSD: 300.00,
            clampedProgress: 186.40 / 300.00,
            percentUsed: 62,
            remainingUSD: 113.60,
            overageUSD: 0,
            severity: .normal,
            pace: .onPace,
            hasPartialCostCoverage: false
        )
        return WidgetSpendBudgetSummary(
            dailySpentUSD: 14.80,
            monthlySpentUSD: 186.40,
            dailyEvaluation: dailyEval,
            monthlyEvaluation: monthlyEval,
            hasPartialCostCoverage: false
        )
    }

    static func makePlaceholderQuotaBurndown(now: Date) -> [WidgetQuotaBurndownSeries] {
        let sessionDuration = QuotaWindowDuration.session
        let resetsAt = now.addingTimeInterval(2 * 3600 + 25 * 60)
        let start = resetsAt.addingTimeInterval(-sessionDuration)
        let fractions: [(Double, Double)] = [
            (0.02, 100.0),
            (0.14, 96.5),
            (0.26, 91.0),
            (0.38, 84.0),
            (0.49, 80.5),
            (0.58, 76.0)
        ]
        let samples = fractions.map { frac, remaining in
            QuotaHistorySample(
                capturedAt: start.addingTimeInterval(sessionDuration * frac),
                remainingPercent: remaining,
                resetsAt: resetsAt,
                windowDuration: sessionDuration
            )
        }
        return [
            WidgetQuotaBurndownSeries(
                providerKey: "z.ai",
                window: .session,
                resetsAt: resetsAt,
                windowDuration: sessionDuration,
                samples: samples,
                lastCapturedAt: samples.last?.capturedAt
            )
        ]
    }

    /// Sample snapshot used for Widget Gallery previews and placeholders.
    static func placeholder(now: Date = Date()) -> WidgetSnapshot {
        WidgetSnapshot(
            generatedAt: now,
            tokenTotals: WidgetTokenTotals(
                todayTokens: 42_800_000,
                weekTokens: 312_400_000,
                todayInputTokens: 9_200_000,
                todayOutputTokens: 2_600_000,
                todayCacheTokens: 31_000_000
            ),
            quotas: placeholderSpecs.map { makePlaceholderQuota($0, now: now) },
            displaySettings: QuotaDisplaySettings(
                statusBarStyle: .rings,
                ringStyle: .rainbowSegments,
                statusBarProviderKeys: ["z.ai", "google-one"],
                hasCustomized: true
            ),
            isQuotaStale: false,
            lastSuccessfulQuotaFetch: now,
            dailyUsageHistory: makePlaceholderDailyUsageHistory(now: now),
            spendBudget: makePlaceholderSpendBudget(),
            currencyContext: .usdFallback,
            quotaBurndown: makePlaceholderQuotaBurndown(now: now)
        )
    }

    private struct PlaceholderQuotaSpec {
        let provider: String
        let canonicalKey: String
        let plan: String
        let session: Double
        let sessionOffset: TimeInterval
        let weekly: Double
        let weeklyOffset: TimeInterval
    }

    private static let placeholderSpecs: [PlaceholderQuotaSpec] = [
        PlaceholderQuotaSpec(
            provider: "Z.ai",
            canonicalKey: "z.ai",
            plan: "GLM Coding Plan",
            session: 76,
            sessionOffset: 2 * 3600 + 25 * 60,
            weekly: 54,
            weeklyOffset: 3 * 86400
        ),
        PlaceholderQuotaSpec(
            provider: "Google One",
            canonicalKey: "google-one",
            plan: "AI Pro",
            session: 88,
            sessionOffset: 3 * 3600,
            weekly: 68,
            weeklyOffset: 5 * 86400
        ),
        PlaceholderQuotaSpec(
            provider: "Claude",
            canonicalKey: "claude",
            plan: "Max",
            session: 82,
            sessionOffset: 3 * 3600 + 15 * 60,
            weekly: 61,
            weeklyOffset: 4 * 86400
        ),
        PlaceholderQuotaSpec(
            provider: "Codex",
            canonicalKey: "codex",
            plan: "Pro",
            session: 45,
            sessionOffset: 4 * 3600,
            weekly: 39,
            weeklyOffset: 6 * 86400
        )
    ]

    private static func makePlaceholderQuota(_ spec: PlaceholderQuotaSpec, now: Date) -> ProviderQuota {
        let sessionReset = now.addingTimeInterval(spec.sessionOffset)
        let weeklyReset = now.addingTimeInterval(spec.weeklyOffset)
        return ProviderQuota(
            provider: spec.provider,
            canonicalKey: spec.canonicalKey,
            plan: spec.plan,
            sessionRemainingPercent: spec.session,
            sessionResetsAt: sessionReset,
            sessionWindowDuration: QuotaWindowDuration.session,
            weeklyRemainingPercent: spec.weekly,
            weeklyResetsAt: weeklyReset,
            weeklyWindowDuration: QuotaWindowDuration.weekly,
            metrics: [
                QuotaMetricItem(
                    label: "5h",
                    remainingPercent: spec.session,
                    remainingLabel: nil,
                    resetsAt: sessionReset,
                    windowDuration: QuotaWindowDuration.session
                ),
                QuotaMetricItem(
                    label: "Weekly",
                    remainingPercent: spec.weekly,
                    remainingLabel: nil,
                    resetsAt: weeklyReset,
                    windowDuration: QuotaWindowDuration.weekly
                )
            ]
        )
    }
}
