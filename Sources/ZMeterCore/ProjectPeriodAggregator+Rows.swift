import Foundation

extension ProjectPeriodAggregator {
    static func finalizeProjects(
        folded: FoldedProjects,
        periodPairs: [String: UsageAccumulator],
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

    private static func resolvedDisplayNames(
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
        periodPairs: [String: UsageAccumulator],
        attributedPairs: [String: UsageAccumulator]
    ) -> [ProjectAgentModelUsage] {
        var residuals: [String: UsageAccumulator] = [:]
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
