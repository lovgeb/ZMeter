import Foundation

/// Pure period-level aggregator that projects `ProjectUsageSummary` onto one or
/// more `PeriodSnapshot` windows, allocates estimated costs from `NormalizedDay`
/// rows, resolves collision-safe display names, and reconciles `Unattributed` usage.
enum ProjectPeriodAggregator {
    struct PeriodWindow {
        let period: TimePeriod
        let bucket: Bucket
        let includesDate: (String) -> Bool
    }

    struct DayClientModelKey: Hashable {
        let date: String
        let client: String
        let model: String
    }

    struct ClientModelKey: Hashable {
        let client: String
        let model: String
    }

    private struct CostRateAccumulator {
        var tokens = 0
        var costUSD: Double = 0

        var rate: Double? {
            guard tokens > 0, costUSD.isFinite, costUSD > 0 else { return nil }
            return costUSD / Double(tokens)
        }

        mutating func add(tokens: Int, cost: Double) {
            self.tokens = self.tokens.addingSaturating(tokens)
            costUSD += cost
        }
    }

    struct UsageAccumulator {
        var tokens = 0
        var input = 0
        var output = 0
        var cacheRead = 0
        var cacheWrite = 0
        var reasoning = 0
        var costUSD: Double = 0
        var pricedTokens = 0

        mutating func add(_ usage: ProjectDayUsage, costUSD: Double, pricedTokens: Int) {
            tokens = tokens.addingSaturating(usage.tokens)
            input = input.addingSaturating(usage.input)
            output = output.addingSaturating(usage.output)
            cacheRead = cacheRead.addingSaturating(usage.cacheRead)
            cacheWrite = cacheWrite.addingSaturating(usage.cacheWrite)
            reasoning = reasoning.addingSaturating(usage.reasoning)
            if costUSD.isFinite, costUSD > 0 {
                self.costUSD += costUSD
                self.pricedTokens = self.pricedTokens.addingSaturating(pricedTokens)
            }
        }

        mutating func merge(_ other: UsageAccumulator) {
            tokens = tokens.addingSaturating(other.tokens)
            input = input.addingSaturating(other.input)
            output = output.addingSaturating(other.output)
            cacheRead = cacheRead.addingSaturating(other.cacheRead)
            cacheWrite = cacheWrite.addingSaturating(other.cacheWrite)
            reasoning = reasoning.addingSaturating(other.reasoning)
            if other.costUSD.isFinite, other.costUSD > 0 {
                costUSD += other.costUSD
                pricedTokens = pricedTokens.addingSaturating(other.pricedTokens)
            }
        }
    }

    private struct CostRates {
        var byDayClientModel: [DayClientModelKey: CostRateAccumulator] = [:]
        var byClientModel: [ClientModelKey: CostRateAccumulator] = [:]
        var byModel: [String: CostRateAccumulator] = [:]

        mutating func recordSharedDay(dayKey: DayClientModelKey, tokens: Int, cost: Double) {
            byDayClientModel[dayKey, default: CostRateAccumulator()].add(tokens: tokens, cost: cost)
        }

        mutating func recordWindowFallback(pairKey: ClientModelKey, tokens: Int, cost: Double) {
            byClientModel[pairKey, default: CostRateAccumulator()].add(tokens: tokens, cost: cost)
            byModel[pairKey.model, default: CostRateAccumulator()].add(tokens: tokens, cost: cost)
        }

        func fallbackUnitCost(pairKey: ClientModelKey) -> Double? {
            if let rate = byClientModel[pairKey]?.rate {
                return rate
            }
            return byModel[pairKey.model]?.rate
        }
    }

    private struct WindowState {
        var fallbackRates = CostRates()
        var periodPairs: [ClientModelKey: UsageAccumulator] = [:]
        var totals: [String: UsageAccumulator] = [:]
        var breakdowns: [String: [ClientModelKey: UsageAccumulator]] = [:]
        var branchBreakdowns: [String: [String: UsageAccumulator]] = [:]
        var attributedByPair: [ClientModelKey: UsageAccumulator] = [:]

        var folded: FoldedProjects {
            FoldedProjects(
                totals: totals,
                breakdowns: breakdowns,
                branchBreakdowns: branchBreakdowns,
                attributedByPair: attributedByPair
            )
        }
    }

    struct FoldedProjects {
        let totals: [String: UsageAccumulator]
        let breakdowns: [String: [ClientModelKey: UsageAccumulator]]
        let branchBreakdowns: [String: [String: UsageAccumulator]]
        let attributedByPair: [ClientModelKey: UsageAccumulator]
    }

    static func aggregate(
        projectUsage: ProjectUsageSummary?,
        days: [NormalizedDay],
        periodBucket: Bucket,
        includesDate: (String) -> Bool
    ) -> [ProjectPeriodUsage] {
        withoutActuallyEscaping(includesDate) { escapingIncludesDate in
            let window = PeriodWindow(period: .day, bucket: periodBucket, includesDate: escapingIncludesDate)
            return aggregateWindows(projectUsage: projectUsage, days: days, windows: [window]).first ?? []
        }
    }

    static func aggregate(
        projectUsage: ProjectUsageSummary?,
        days: [NormalizedDay],
        windows: [PeriodWindow]
    ) -> [TimePeriod: [ProjectPeriodUsage]] {
        let results = aggregateWindows(projectUsage: projectUsage, days: days, windows: windows)
        var byPeriod: [TimePeriod: [ProjectPeriodUsage]] = [:]
        byPeriod.reserveCapacity(windows.count)
        for (idx, window) in windows.enumerated() {
            byPeriod[window.period] = results[idx]
        }
        return byPeriod
    }

    private static func aggregateWindows(
        projectUsage: ProjectUsageSummary?,
        days: [NormalizedDay],
        windows: [PeriodWindow]
    ) -> [[ProjectPeriodUsage]] {
        guard !windows.isEmpty else { return [] }
        guard let projectUsage, !projectUsage.isEmpty else {
            return Array(repeating: [], count: windows.count)
        }

        var sharedDayRates = CostRates()
        var states = Array(repeating: WindowState(), count: windows.count)
        populateRatesAndPairs(
            from: days,
            windows: windows,
            sharedDayRates: &sharedDayRates,
            states: &states
        )

        var canonicalCache: [String: String] = [:]
        foldDailyUsage(
            daily: projectUsage.daily,
            windows: windows,
            sharedDayRates: sharedDayRates,
            canonicalCache: &canonicalCache,
            states: &states
        )
        foldBranchUsage(
            dailyByBranch: projectUsage.dailyByBranch,
            windows: windows,
            sharedDayRates: sharedDayRates,
            canonicalCache: &canonicalCache,
            states: &states
        )

        return windows.indices.map { idx in
            let state = states[idx]
            let bucket = windows[idx].bucket
            guard !state.totals.isEmpty || bucket.tokens > 0 else { return [] }
            return finalizeProjects(
                folded: state.folded,
                periodPairs: state.periodPairs,
                identities: projectUsage.identities,
                periodBucket: bucket
            )
        }
    }
}

extension ProjectPeriodAggregator {
    private static func populateRatesAndPairs(
        from days: [NormalizedDay],
        windows: [PeriodWindow],
        sharedDayRates: inout CostRates,
        states: inout [WindowState]
    ) {
        var matchingIndices: [Int] = []
        matchingIndices.reserveCapacity(windows.count)

        for day in days {
            collectMatchingWindows(for: day.date, windows: windows, into: &matchingIndices)
            guard !matchingIndices.isEmpty else { continue }
            for row in day.rows {
                let tokens = row.tokens
                let totalTokens = tokens.total
                guard totalTokens > 0 else { continue }
                let pairKey = ClientModelKey(client: row.client, model: row.canonicalModel)
                let validCost = row.asClientRow.validCostUSD

                if let cost = validCost, cost.isFinite, cost > 0 {
                    let dayKey = DayClientModelKey(date: day.date, client: row.client, model: row.canonicalModel)
                    sharedDayRates.recordSharedDay(dayKey: dayKey, tokens: totalTokens, cost: cost)
                    for idx in matchingIndices {
                        states[idx].fallbackRates.recordWindowFallback(
                            pairKey: pairKey,
                            tokens: totalTokens,
                            cost: cost
                        )
                    }
                }

                let usage = ProjectDayUsage(
                    input: tokens.input,
                    output: tokens.output,
                    cacheRead: tokens.cacheRead,
                    cacheWrite: tokens.cacheWrite,
                    reasoning: tokens.reasoning
                )
                let cost = validCost ?? 0
                let pricedTokens = cost > 0 ? totalTokens : 0
                for idx in matchingIndices {
                    states[idx].periodPairs[pairKey, default: UsageAccumulator()].add(
                        usage,
                        costUSD: cost,
                        pricedTokens: pricedTokens
                    )
                }
            }
        }
    }

    private static func foldDailyUsage(
        daily: ProjectDailyUsageTable,
        windows: [PeriodWindow],
        sharedDayRates: CostRates,
        canonicalCache: inout [String: String],
        states: inout [WindowState]
    ) {
        var matchingIndices: [Int] = []
        matchingIndices.reserveCapacity(windows.count)

        for (date, byProject) in daily {
            collectMatchingWindows(for: date, windows: windows, into: &matchingIndices)
            guard !matchingIndices.isEmpty else { continue }
            for (projectKey, byClient) in byProject {
                for (client, byModel) in byClient {
                    for (rawModel, usage) in byModel where usage.tokens > 0 {
                        let canonical = resolveCanonicalModel(rawModel, cache: &canonicalCache)
                        let pairKey = ClientModelKey(client: client, model: canonical)
                        let sharedCost = resolveSharedCost(
                            usage: usage,
                            date: date,
                            pairKey: pairKey,
                            sharedDayRates: sharedDayRates
                        )
                        for idx in matchingIndices {
                            let (costUSD, pricedTokens) = sharedCost ?? resolveFallbackCost(
                                usage: usage,
                                pairKey: pairKey,
                                rates: states[idx].fallbackRates
                            )
                            states[idx].totals[projectKey, default: UsageAccumulator()]
                                .add(usage, costUSD: costUSD, pricedTokens: pricedTokens)
                            states[idx].breakdowns[projectKey, default: [:]][
                                pairKey,
                                default: UsageAccumulator()
                            ].add(usage, costUSD: costUSD, pricedTokens: pricedTokens)
                            states[idx].attributedByPair[pairKey, default: UsageAccumulator()]
                                .add(usage, costUSD: costUSD, pricedTokens: pricedTokens)
                        }
                    }
                }
            }
        }
    }

    private static func foldBranchUsage(
        dailyByBranch: ProjectDailyBranchUsageTable,
        windows: [PeriodWindow],
        sharedDayRates: CostRates,
        canonicalCache: inout [String: String],
        states: inout [WindowState]
    ) {
        var matchingIndices: [Int] = []
        matchingIndices.reserveCapacity(windows.count)

        for (date, byProject) in dailyByBranch {
            collectMatchingWindows(for: date, windows: windows, into: &matchingIndices)
            guard !matchingIndices.isEmpty else { continue }
            for (projectKey, byBranch) in byProject {
                for (branch, byClient) in byBranch {
                    for (client, byModel) in byClient {
                        for (rawModel, usage) in byModel where usage.tokens > 0 {
                            let canonical = resolveCanonicalModel(rawModel, cache: &canonicalCache)
                            let pairKey = ClientModelKey(client: client, model: canonical)
                            let sharedCost = resolveSharedCost(
                                usage: usage,
                                date: date,
                                pairKey: pairKey,
                                sharedDayRates: sharedDayRates
                            )
                            for idx in matchingIndices {
                                let (costUSD, pricedTokens) = sharedCost ?? resolveFallbackCost(
                                    usage: usage,
                                    pairKey: pairKey,
                                    rates: states[idx].fallbackRates
                                )
                                states[idx].branchBreakdowns[projectKey, default: [:]][
                                    branch,
                                    default: UsageAccumulator()
                                ].add(usage, costUSD: costUSD, pricedTokens: pricedTokens)
                            }
                        }
                    }
                }
            }
        }
    }

    private static func collectMatchingWindows(
        for date: String,
        windows: [PeriodWindow],
        into matchingIndices: inout [Int]
    ) {
        matchingIndices.removeAll(keepingCapacity: true)
        for idx in windows.indices where windows[idx].includesDate(date) {
            matchingIndices.append(idx)
        }
    }

    private static func resolveCanonicalModel(
        _ rawModel: String,
        cache: inout [String: String]
    ) -> String {
        if let cached = cache[rawModel] {
            return cached
        }
        let computed = ModelName.canonical(rawModel)
        cache[rawModel] = computed
        return computed
    }

    private static func resolveSharedCost(
        usage: ProjectDayUsage,
        date: String,
        pairKey: ClientModelKey,
        sharedDayRates: CostRates
    ) -> (Double, Int)? {
        if usage.explicitCostUSD.isFinite, usage.explicitCostUSD > 0 {
            let priced = usage.explicitPricedTokens > 0 ? usage.explicitPricedTokens : usage.tokens
            return (usage.explicitCostUSD, priced)
        }
        let dayKey = DayClientModelKey(date: date, client: pairKey.client, model: pairKey.model)
        if let unitRate = sharedDayRates.byDayClientModel[dayKey]?.rate {
            let estimated = unitRate * Double(usage.tokens)
            if estimated.isFinite, estimated > 0 {
                return (estimated, usage.tokens)
            }
            return (0, 0)
        }
        return nil
    }

    private static func resolveFallbackCost(
        usage: ProjectDayUsage,
        pairKey: ClientModelKey,
        rates: CostRates
    ) -> (Double, Int) {
        if let unitRate = rates.fallbackUnitCost(pairKey: pairKey) {
            let estimated = unitRate * Double(usage.tokens)
            if estimated.isFinite, estimated > 0 {
                return (estimated, usage.tokens)
            }
        }
        return (0, 0)
    }
}
