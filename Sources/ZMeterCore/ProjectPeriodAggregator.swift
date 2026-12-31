import Foundation

/// Pure period-level aggregator that projects `ProjectUsageSummary` onto a
/// `PeriodSnapshot` window, allocates estimated costs from `NormalizedDay` rows,
/// resolves collision-safe display names, and reconciles `Unattributed` usage.
enum ProjectPeriodAggregator {
    private struct CostRateAccumulator {
        var tokens = 0
        var costUSD: Double = 0

        var rate: Double? {
            guard tokens > 0, costUSD.isFinite, costUSD > 0 else { return nil }
            return costUSD / Double(tokens)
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
        var byDayClientModel: [String: CostRateAccumulator] = [:]
        var byClientModel: [String: CostRateAccumulator] = [:]
        var byModel: [String: CostRateAccumulator] = [:]

        mutating func record(date: String, client: String, model: String, tokens: Int, cost: Double) {
            guard tokens > 0, cost.isFinite, cost > 0 else { return }
            let dayKey = "\(date)|\(client)|\(model)"
            byDayClientModel[dayKey, default: CostRateAccumulator()].tokens =
                byDayClientModel[dayKey, default: CostRateAccumulator()].tokens.addingSaturating(tokens)
            byDayClientModel[dayKey, default: CostRateAccumulator()].costUSD += cost

            let clientKey = "\(client)|\(model)"
            byClientModel[clientKey, default: CostRateAccumulator()].tokens =
                byClientModel[clientKey, default: CostRateAccumulator()].tokens.addingSaturating(tokens)
            byClientModel[clientKey, default: CostRateAccumulator()].costUSD += cost

            byModel[model, default: CostRateAccumulator()].tokens =
                byModel[model, default: CostRateAccumulator()].tokens.addingSaturating(tokens)
            byModel[model, default: CostRateAccumulator()].costUSD += cost
        }

        func unitCost(date: String, client: String, model: String) -> Double? {
            if let rate = byDayClientModel["\(date)|\(client)|\(model)"]?.rate {
                return rate
            }
            if let rate = byClientModel["\(client)|\(model)"]?.rate {
                return rate
            }
            return byModel[model]?.rate
        }
    }

    struct FoldedProjects {
        let totals: [String: UsageAccumulator]
        let breakdowns: [String: [String: UsageAccumulator]]
        let branchBreakdowns: [String: [String: UsageAccumulator]]
        let attributedByPair: [String: UsageAccumulator]
    }

    static func aggregate(
        projectUsage: ProjectUsageSummary?,
        days: [NormalizedDay],
        periodBucket: Bucket,
        includesDate: (String) -> Bool
    ) -> [ProjectPeriodUsage] {
        guard let projectUsage, !projectUsage.isEmpty else { return [] }
        let rates = buildCostRates(from: days, includesDate: includesDate)
        let periodPairs = buildPeriodPairs(from: days, includesDate: includesDate)
        let folded = foldProjects(projectUsage: projectUsage, rates: rates, includesDate: includesDate)
        guard !folded.totals.isEmpty || periodBucket.tokens > 0 else { return [] }
        return finalizeProjects(
            folded: folded,
            periodPairs: periodPairs,
            identities: projectUsage.identities,
            periodBucket: periodBucket
        )
    }

    private static func buildPeriodPairs(
        from days: [NormalizedDay],
        includesDate: (String) -> Bool
    ) -> [String: UsageAccumulator] {
        var pairs: [String: UsageAccumulator] = [:]
        for day in days where includesDate(day.date) {
            for row in day.rows {
                let tokens = row.tokens
                guard tokens.total > 0 else { continue }
                let usage = ProjectDayUsage(
                    input: tokens.input,
                    output: tokens.output,
                    cacheRead: tokens.cacheRead,
                    cacheWrite: tokens.cacheWrite,
                    reasoning: tokens.reasoning
                )
                let cost = row.asClientRow.validCostUSD ?? 0
                let pricedTokens = cost > 0 ? tokens.total : 0
                let pairKey = "\(row.client)|\(row.canonicalModel)"
                pairs[pairKey, default: UsageAccumulator()].add(
                    usage,
                    costUSD: cost,
                    pricedTokens: pricedTokens
                )
            }
        }
        return pairs
    }

    private static func buildCostRates(
        from days: [NormalizedDay],
        includesDate: (String) -> Bool
    ) -> CostRates {
        var rates = CostRates()
        for day in days where includesDate(day.date) {
            for row in day.rows {
                guard let cost = row.asClientRow.validCostUSD else { continue }
                rates.record(
                    date: day.date,
                    client: row.client,
                    model: row.canonicalModel,
                    tokens: row.tokens.total,
                    cost: cost
                )
            }
        }
        return rates
    }

    private static func foldProjects(
        projectUsage: ProjectUsageSummary,
        rates: CostRates,
        includesDate: (String) -> Bool
    ) -> FoldedProjects {
        var totals: [String: UsageAccumulator] = [:]
        var breakdowns: [String: [String: UsageAccumulator]] = [:]
        var attributedByPair: [String: UsageAccumulator] = [:]
        var canonicalCache: [String: String] = [:]

        for (date, byProject) in projectUsage.daily where includesDate(date) {
            for (projectKey, byClient) in byProject {
                for (client, byModel) in byClient {
                    for (rawModel, usage) in byModel where usage.tokens > 0 {
                        let canonical = resolveCanonicalModel(rawModel, cache: &canonicalCache)
                        let (costUSD, pricedTokens) = resolveCost(
                            usage: usage,
                            date: date,
                            client: client,
                            canonicalModel: canonical,
                            rates: rates
                        )
                        totals[projectKey, default: UsageAccumulator()]
                            .add(usage, costUSD: costUSD, pricedTokens: pricedTokens)
                        let pairKey = "\(client)|\(canonical)"
                        breakdowns[projectKey, default: [:]][pairKey, default: UsageAccumulator()]
                            .add(usage, costUSD: costUSD, pricedTokens: pricedTokens)
                        attributedByPair[pairKey, default: UsageAccumulator()]
                            .add(usage, costUSD: costUSD, pricedTokens: pricedTokens)
                    }
                }
            }
        }
        let branchBreakdowns = foldProjectBranches(
            dailyByBranch: projectUsage.dailyByBranch,
            rates: rates,
            includesDate: includesDate,
            canonicalCache: &canonicalCache
        )
        return FoldedProjects(
            totals: totals,
            breakdowns: breakdowns,
            branchBreakdowns: branchBreakdowns,
            attributedByPair: attributedByPair
        )
    }

    private static func foldProjectBranches(
        dailyByBranch: ProjectDailyBranchUsageTable,
        rates: CostRates,
        includesDate: (String) -> Bool,
        canonicalCache: inout [String: String]
    ) -> [String: [String: UsageAccumulator]] {
        var branchBreakdowns: [String: [String: UsageAccumulator]] = [:]
        for (date, byProject) in dailyByBranch where includesDate(date) {
            for (projectKey, byBranch) in byProject {
                for (branch, byClient) in byBranch {
                    for (client, byModel) in byClient {
                        for (rawModel, usage) in byModel where usage.tokens > 0 {
                            let canonical = resolveCanonicalModel(rawModel, cache: &canonicalCache)
                            let (costUSD, pricedTokens) = resolveCost(
                                usage: usage,
                                date: date,
                                client: client,
                                canonicalModel: canonical,
                                rates: rates
                            )
                            branchBreakdowns[projectKey, default: [:]][branch, default: UsageAccumulator()]
                                .add(usage, costUSD: costUSD, pricedTokens: pricedTokens)
                        }
                    }
                }
            }
        }
        return branchBreakdowns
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

    private static func resolveCost(
        usage: ProjectDayUsage,
        date: String,
        client: String,
        canonicalModel: String,
        rates: CostRates
    ) -> (Double, Int) {
        if usage.explicitCostUSD.isFinite, usage.explicitCostUSD > 0 {
            let priced = usage.explicitPricedTokens > 0 ? usage.explicitPricedTokens : usage.tokens
            return (usage.explicitCostUSD, priced)
        }
        if let unitRate = rates.unitCost(date: date, client: client, model: canonicalModel) {
            let estimated = unitRate * Double(usage.tokens)
            if estimated.isFinite, estimated > 0 {
                return (estimated, usage.tokens)
            }
        }
        return (0, 0)
    }
}
