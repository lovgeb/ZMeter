import Foundation

extension ProjectPeriodAggregator {
    struct ProjectTotalSummary: Equatable, Sendable {
        let id: String
        let name: String
        let estimatedCostUSD: Double
        let tokens: Int
    }

    static func aggregateProjectTotals(
        projectUsage: ProjectUsageSummary?,
        days: [NormalizedDay],
        includesDate: (String) -> Bool
    ) -> [String: ProjectTotalSummary] {
        guard let projectUsage, !projectUsage.isEmpty else { return [:] }

        let rates = buildProjectTotalRates(from: days, includesDate: includesDate)
        let totals = foldProjectDailyTotals(
            daily: projectUsage.daily,
            rates: rates,
            includesDate: includesDate
        )
        guard !totals.isEmpty else { return [:] }

        let displayNames = resolvedDisplayNames(for: Array(totals.keys), identities: projectUsage.identities)
        var result: [String: ProjectTotalSummary] = [:]
        result.reserveCapacity(totals.count)
        for (projectKey, total) in totals where total.tokens > 0 || total.costUSD > 0 {
            result[projectKey] = ProjectTotalSummary(
                id: projectKey,
                name: displayNames[projectKey] ?? projectKey,
                estimatedCostUSD: total.costUSD,
                tokens: total.tokens
            )
        }
        return result
    }

    private static func buildProjectTotalRates(
        from days: [NormalizedDay],
        includesDate: (String) -> Bool
    ) -> CostRates {
        var rates = CostRates()
        for day in days where includesDate(day.date) {
            for row in day.rows {
                let totalTokens = row.tokens.total
                guard totalTokens > 0 else { continue }
                guard let cost = row.asClientRow.validCostUSD, cost.isFinite, cost > 0 else { continue }
                let dayKey = DayClientModelKey(date: day.date, client: row.client, model: row.canonicalModel)
                let pairKey = ClientModelKey(client: row.client, model: row.canonicalModel)
                rates.recordSharedDay(dayKey: dayKey, tokens: totalTokens, cost: cost)
                rates.recordWindowFallback(pairKey: pairKey, tokens: totalTokens, cost: cost)
            }
        }
        return rates
    }

    private static func foldProjectDailyTotals(
        daily: ProjectDailyUsageTable,
        rates: CostRates,
        includesDate: (String) -> Bool
    ) -> [String: (tokens: Int, costUSD: Double)] {
        var totals: [String: (tokens: Int, costUSD: Double)] = [:]
        var canonicalCache: [String: String] = [:]
        for (date, byProject) in daily where includesDate(date) {
            for (projectKey, byClient) in byProject {
                var entry = totals[projectKey] ?? (tokens: 0, costUSD: 0)
                for (client, byModel) in byClient {
                    for (rawModel, usage) in byModel where usage.tokens > 0 {
                        let canonical = resolveCanonicalModel(rawModel, cache: &canonicalCache)
                        let pairKey = ClientModelKey(client: client, model: canonical)
                        let (costUSD, _) = resolveSharedCost(
                            usage: usage,
                            date: date,
                            pairKey: pairKey,
                            sharedDayRates: rates
                        ) ?? resolveFallbackCost(
                            usage: usage,
                            pairKey: pairKey,
                            rates: rates
                        )
                        entry.tokens = entry.tokens.addingSaturating(usage.tokens)
                        if costUSD.isFinite, costUSD > 0 {
                            entry.costUSD += costUSD
                        }
                    }
                }
                if entry.tokens > 0 || entry.costUSD > 0 {
                    totals[projectKey] = entry
                }
            }
        }
        return totals
    }

    static func finalizeProjects(
        folded: FoldedProjects,
        periodPairs: [ClientModelKey: UsageAccumulator],
        identities: [String: ProjectIdentity],
        periodBucket: Bucket
    ) -> [ProjectPeriodUsage] {
        let displayNames = resolvedDisplayNames(for: Array(folded.totals.keys), identities: identities)

        var attributed = UsageAccumulator()
        for acc in folded.totals.values {
            attributed.merge(acc)
        }

        let unattributedTokens = periodBucket.tokens.subtractingClampedToZero(attributed.tokens)
        let denominator = max(periodBucket.tokens, SafeNumerics.sumSaturating(attributed.tokens, unattributedTokens))
        guard denominator > 0 else { return [] }

        var rows = buildAttributedRows(
            folded: folded,
            displayNames: displayNames,
            denominator: denominator
        )
        if unattributedTokens > 0 {
            let residualBreakdown = buildResidualBreakdown(
                periodPairs: periodPairs,
                attributedPairs: folded.attributedByPair
            )
            rows.append(
                buildUnattributedRow(
                    periodBucket: periodBucket,
                    attributed: attributed,
                    unattributedTokens: unattributedTokens,
                    denominator: denominator,
                    breakdown: residualBreakdown
                )
            )
        }
        return rows
    }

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
        folded: FoldedProjects,
        displayNames: [String: String],
        denominator: Int
    ) -> [ProjectPeriodUsage] {
        folded.totals.compactMap { projectKey, acc in
            guard acc.tokens > 0 else { return nil }
            let name = displayNames[projectKey] ?? projectKey
            let pairs = buildBreakdown(from: folded.breakdowns[projectKey] ?? [:])
            let branches = buildBranchBreakdown(
                from: folded.branchBreakdowns[projectKey] ?? [:],
                projectTokens: acc.tokens
            )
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
                breakdown: pairs,
                branchBreakdown: branches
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
        denominator: Int,
        breakdown: [ProjectAgentModelUsage]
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
            breakdown: breakdown,
            branchBreakdown: []
        )
    }

    private static func buildResidualBreakdown(
        periodPairs: [ClientModelKey: UsageAccumulator],
        attributedPairs: [ClientModelKey: UsageAccumulator]
    ) -> [ProjectAgentModelUsage] {
        var residuals: [ClientModelKey: UsageAccumulator] = [:]
        for (pairKey, totalAcc) in periodPairs {
            let attrAcc = attributedPairs[pairKey] ?? UsageAccumulator()
            let residualTokens = totalAcc.tokens.subtractingClampedToZero(attrAcc.tokens)
            guard residualTokens > 0 else { continue }
            var residual = UsageAccumulator()
            residual.tokens = residualTokens
            residual.input = totalAcc.input.subtractingClampedToZero(attrAcc.input)
            residual.output = totalAcc.output.subtractingClampedToZero(attrAcc.output)
            residual.cacheRead = totalAcc.cacheRead.subtractingClampedToZero(attrAcc.cacheRead)
            residual.cacheWrite = totalAcc.cacheWrite.subtractingClampedToZero(attrAcc.cacheWrite)
            residual.reasoning = totalAcc.reasoning.subtractingClampedToZero(attrAcc.reasoning)
            let residualCost = max(0, totalAcc.costUSD - attrAcc.costUSD)
            if residualCost.isFinite, residualCost > 0 {
                residual.costUSD = residualCost
                residual.pricedTokens = totalAcc.pricedTokens.subtractingClampedToZero(attrAcc.pricedTokens)
            }
            residuals[pairKey] = residual
        }
        return buildBreakdown(from: residuals)
    }

    private static func buildBranchBreakdown(
        from branches: [String: UsageAccumulator],
        projectTokens: Int
    ) -> [ProjectBranchUsage] {
        let denom = max(projectTokens, 1)
        return branches.compactMap { branch, acc -> ProjectBranchUsage? in
            guard acc.tokens > 0 else { return nil }
            return ProjectBranchUsage(
                branch: branch,
                tokens: acc.tokens,
                input: acc.input,
                output: acc.output,
                cacheRead: acc.cacheRead,
                cacheWrite: acc.cacheWrite,
                reasoning: acc.reasoning,
                estimatedCostUSD: acc.costUSD,
                pricedTokens: acc.pricedTokens,
                share: min(1.0, Double(acc.tokens) / Double(denom))
            )
        }
        .sorted {
            if $0.tokens != $1.tokens { return $0.tokens > $1.tokens }
            return $0.branch.localizedCaseInsensitiveCompare($1.branch) == .orderedAscending
        }
    }

    private static func buildBreakdown(
        from pairs: [ClientModelKey: UsageAccumulator]
    ) -> [ProjectAgentModelUsage] {
        pairs.compactMap { key, acc -> ProjectAgentModelUsage? in
            guard acc.tokens > 0 else { return nil }
            return ProjectAgentModelUsage(
                client: key.client,
                model: key.model,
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
