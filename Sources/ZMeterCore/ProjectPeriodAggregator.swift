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

    private struct UsageAccumulator {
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

    static func aggregate(
        projectUsage: ProjectUsageSummary?,
        days: [NormalizedDay],
        periodBucket: Bucket,
        includesDate: (String) -> Bool
    ) -> [ProjectPeriodUsage] {
        guard let projectUsage, !projectUsage.isEmpty else { return [] }
        let rates = buildCostRates(from: days, includesDate: includesDate)
        let folded = foldProjects(projectUsage: projectUsage, rates: rates, includesDate: includesDate)
        guard !folded.totals.isEmpty || periodBucket.tokens > 0 else { return [] }
        return finalizeProjects(
            totals: folded.totals,
            breakdowns: folded.breakdowns,
            identities: projectUsage.identities,
            periodBucket: periodBucket
        )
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
    ) -> (totals: [String: UsageAccumulator], breakdowns: [String: [String: UsageAccumulator]]) {
        var totals: [String: UsageAccumulator] = [:]
        var breakdowns: [String: [String: UsageAccumulator]] = [:]
        var canonicalCache: [String: String] = [:]

        for (date, byProject) in projectUsage.daily where includesDate(date) {
            for (projectKey, byClient) in byProject {
                for (client, byModel) in byClient {
                    for (rawModel, usage) in byModel where usage.tokens > 0 {
                        let canonical: String
                        if let cached = canonicalCache[rawModel] {
                            canonical = cached
                        } else {
                            let computed = ModelName.canonical(rawModel)
                            canonicalCache[rawModel] = computed
                            canonical = computed
                        }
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
                    }
                }
            }
        }
        return (totals, breakdowns)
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

    private static func finalizeProjects(
        totals: [String: UsageAccumulator],
        breakdowns: [String: [String: UsageAccumulator]],
        identities: [String: ProjectIdentity],
        periodBucket: Bucket
    ) -> [ProjectPeriodUsage] {
        let displayNames = resolvedDisplayNames(for: Array(totals.keys), identities: identities)

        var attributed = UsageAccumulator()
        for acc in totals.values {
            attributed.merge(acc)
        }

        let unattributedTokens = periodBucket.tokens.subtractingClampedToZero(attributed.tokens)
        let denominator = max(periodBucket.tokens, SafeNumerics.sumSaturating(attributed.tokens, unattributedTokens))
        guard denominator > 0 else { return [] }

        var rows = buildAttributedRows(
            totals: totals,
            breakdowns: breakdowns,
            displayNames: displayNames,
            denominator: denominator
        )
        if unattributedTokens > 0 {
            rows.append(
                buildUnattributedRow(
                    periodBucket: periodBucket,
                    attributed: attributed,
                    unattributedTokens: unattributedTokens,
                    denominator: denominator
                )
            )
        }
        return rows
    }
}

private extension ProjectPeriodAggregator {
    static func resolvedDisplayNames(
        for keys: [String],
        identities: [String: ProjectIdentity]
    ) -> [String: String] {
        let activeIdentities: [ProjectIdentity] = keys.map { key in
            if let known = identities[key] {
                return known
            }
            let leaf = key.split(separator: "#", maxSplits: 1).first.map(String.init) ?? key
            let suffix = key.split(separator: "#", maxSplits: 1).dropFirst().first.map { String($0.prefix(4)) } ?? ""
            return ProjectIdentity(projectKey: key, leafName: leaf, shortHash: suffix)
        }
        return ProjectPathSanitizer.displayNames(for: activeIdentities)
    }

    private static func buildAttributedRows(
        totals: [String: UsageAccumulator],
        breakdowns: [String: [String: UsageAccumulator]],
        displayNames: [String: String],
        denominator: Int
    ) -> [ProjectPeriodUsage] {
        totals.compactMap { projectKey, acc in
            guard acc.tokens > 0 else { return nil }
            let name = displayNames[projectKey] ?? projectKey
            let pairs = buildBreakdown(from: breakdowns[projectKey] ?? [:])
            return ProjectPeriodUsage(
                id: projectKey,
                name: name,
                isUnattributed: false,
                tokens: acc.tokens,
                input: acc.input,
                output: acc.output,
                cacheRead: acc.cacheRead,
                cacheWrite: acc.cacheWrite,
                reasoning: acc.reasoning,
                estimatedCostUSD: acc.costUSD,
                pricedTokens: acc.pricedTokens,
                share: Double(acc.tokens) / Double(denominator),
                breakdown: pairs
            )
        }
        .sorted {
            if $0.tokens != $1.tokens { return $0.tokens > $1.tokens }
            let cmp = $0.name.localizedCaseInsensitiveCompare($1.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return $0.id < $1.id
        }
    }

    private static func buildUnattributedRow(
        periodBucket: Bucket,
        attributed: UsageAccumulator,
        unattributedTokens: Int,
        denominator: Int
    ) -> ProjectPeriodUsage {
        let unattributedCost = max(0, periodBucket.estimatedCostUSD - attributed.costUSD)
        return ProjectPeriodUsage(
            id: ProjectPeriodUsage.unattributedID,
            name: "Unattributed",
            isUnattributed: true,
            tokens: unattributedTokens,
            input: periodBucket.input.subtractingClampedToZero(attributed.input),
            output: periodBucket.output.subtractingClampedToZero(attributed.output),
            cacheRead: periodBucket.cacheRead.subtractingClampedToZero(attributed.cacheRead),
            cacheWrite: periodBucket.cacheWrite.subtractingClampedToZero(attributed.cacheWrite),
            reasoning: periodBucket.reasoning.subtractingClampedToZero(attributed.reasoning),
            estimatedCostUSD: unattributedCost,
            pricedTokens: periodBucket.pricedTokens.subtractingClampedToZero(attributed.pricedTokens),
            share: Double(unattributedTokens) / Double(denominator),
            breakdown: []
        )
    }

    private static func buildBreakdown(
        from pairs: [String: UsageAccumulator]
    ) -> [ProjectAgentModelUsage] {
        pairs.compactMap { key, acc -> ProjectAgentModelUsage? in
            guard acc.tokens > 0 else { return nil }
            let parts = key.split(separator: "|", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            return ProjectAgentModelUsage(
                client: String(parts[0]),
                model: String(parts[1]),
                tokens: acc.tokens,
                input: acc.input,
                output: acc.output,
                cacheRead: acc.cacheRead,
                cacheWrite: acc.cacheWrite,
                reasoning: acc.reasoning,
                estimatedCostUSD: acc.costUSD,
                pricedTokens: acc.pricedTokens
            )
        }
        .sorted {
            if $0.tokens != $1.tokens { return $0.tokens > $1.tokens }
            if $0.client != $1.client { return $0.client < $1.client }
            return $0.model < $1.model
        }
    }
}
