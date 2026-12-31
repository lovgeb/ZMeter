import Foundation

/// Pure, synchronous engine that slices in-memory `UsageSnapshot` daily history and
/// project usage across two custom inclusive date ranges (`rangeA` baseline vs `rangeB` target).
public enum PeriodComparisonEngine {
    public static let maxMovers = 5

    public static func compare(
        snapshot: UsageSnapshot,
        rangeA: ComparisonDateRange,
        rangeB: ComparisonDateRange,
        calendar: Calendar? = nil
    ) -> PeriodComparisonResult {
        compare(
            dailyContributions: snapshot.dailyContributions,
            projectUsage: snapshot.projectUsage,
            rangeA: rangeA,
            rangeB: rangeB,
            calendar: calendar ?? snapshot.calendar
        )
    }

    public static func compare(
        dailyContributions: [NormalizedDay],
        projectUsage: ProjectUsageSummary?,
        rangeA: ComparisonDateRange,
        rangeB: ComparisonDateRange,
        calendar: Calendar = .current
    ) -> PeriodComparisonResult {
        let sliceA = buildSlice(
            days: dailyContributions,
            projectUsage: projectUsage,
            range: rangeA,
            calendar: calendar
        )
        let sliceB = buildSlice(
            days: dailyContributions,
            projectUsage: projectUsage,
            range: rangeB,
            calendar: calendar
        )
        return makeResult(rangeA: rangeA, rangeB: rangeB, sliceA: sliceA, sliceB: sliceB)
    }

    private static func makeResult(
        rangeA: ComparisonDateRange,
        rangeB: ComparisonDateRange,
        sliceA: RangeSlice,
        sliceB: RangeSlice
    ) -> PeriodComparisonResult {
        let overlapSet = Set(sliceA.dayKeys).intersection(sliceB.dayKeys)
        return PeriodComparisonResult(
            rangeA: rangeA,
            rangeB: rangeB,
            metricsA: sliceA.metrics,
            metricsB: sliceB.metrics,
            totalCostDelta: ComparisonMetricDelta(
                valueA: sliceA.metrics.totalCostUSD,
                valueB: sliceB.metrics.totalCostUSD
            ),
            totalTokensDelta: ComparisonMetricDelta(
                valueA: Double(sliceA.metrics.totalTokens),
                valueB: Double(sliceB.metrics.totalTokens)
            ),
            messageCountDelta: ComparisonMetricDelta(
                valueA: Double(sliceA.metrics.messageCount),
                valueB: Double(sliceB.metrics.messageCount)
            ),
            activeDaysDelta: ComparisonMetricDelta(
                valueA: Double(sliceA.metrics.activeDays),
                valueB: Double(sliceB.metrics.activeDays)
            ),
            costPerDayDelta: ComparisonMetricDelta(
                valueA: sliceA.metrics.costPerCalendarDay,
                valueB: sliceB.metrics.costPerCalendarDay
            ),
            tokensPerDayDelta: ComparisonMetricDelta(
                valueA: sliceA.metrics.tokensPerCalendarDay,
                valueB: sliceB.metrics.tokensPerCalendarDay
            ),
            costPer100MessagesDelta: ComparisonMetricDelta.optional(
                valueA: sliceA.metrics.costPer100Messages,
                valueB: sliceB.metrics.costPer100Messages
            ),
            tokensPer100MessagesDelta: ComparisonMetricDelta.optional(
                valueA: sliceA.metrics.tokensPer100Messages,
                valueB: sliceB.metrics.tokensPer100Messages
            ),
            hasDurationMismatch: sliceA.dayKeys.count != sliceB.dayKeys.count,
            hasDateOverlap: !overlapSet.isEmpty,
            overlapDayCount: overlapSet.count,
            pairedDays: buildPairedDays(sliceA: sliceA, sliceB: sliceB),
            topModelMovers: rankMovers(baseline: sliceA.models, current: sliceB.models),
            topProjectMovers: rankMovers(baseline: sliceA.projects, current: sliceB.projects)
        )
    }
}

private extension PeriodComparisonEngine {
    struct DayTotals {
        var costUSD: Double = 0
        var tokens = 0
        var messages = 0
    }

    struct EntityTotals {
        var displayName: String
        var costUSD: Double = 0
        var tokens = 0
    }

    struct RangeSlice {
        let dayKeys: [String]
        let metrics: ComparisonPeriodMetrics
        let dayByKey: [String: DayTotals]
        let models: [String: EntityTotals]
        let projects: [String: EntityTotals]
    }

    static func buildSlice(
        days: [NormalizedDay],
        projectUsage: ProjectUsageSummary?,
        range: ComparisonDateRange,
        calendar: Calendar
    ) -> RangeSlice {
        let keys = range.dayKeys(calendar: calendar)
        var dayByKey: [String: DayTotals] = [:]
        var models: [String: EntityTotals] = [:]
        var periodBucket = Bucket()

        for day in days where range.contains(day.date) {
            let (dayCost, rowTokens) = foldRows(day.rows, models: &models, bucket: &periodBucket)
            let resolvedDayCost = resolveDayCost(dayCost: dayCost, totalsCost: day.totals.cost)
            let resolvedDayTokens = day.totals.tokens > 0 ? day.totals.tokens : rowTokens
            let messages = SafeNumerics.clampNonNegative(day.totals.messages)

            var entry = dayByKey[day.date] ?? DayTotals()
            entry.costUSD += resolvedDayCost
            entry.tokens = entry.tokens.addingSaturating(resolvedDayTokens)
            entry.messages = entry.messages.addingSaturating(messages)
            dayByKey[day.date] = entry

            periodBucket.messages = periodBucket.messages.addingSaturating(messages)
            if dayCost == 0, resolvedDayCost > 0 {
                periodBucket.estimatedCostUSD += resolvedDayCost
                periodBucket.pricedTokens = periodBucket.pricedTokens.addingSaturating(resolvedDayTokens)
            }
            if day.rows.isEmpty, resolvedDayTokens > 0 {
                periodBucket.tokens = periodBucket.tokens.addingSaturating(resolvedDayTokens)
            }
        }

        let metrics = finalizeMetrics(dayByKey: dayByKey, calendarDays: keys.count)
        let projects = foldProjects(
            projectUsage: projectUsage,
            days: days,
            periodBucket: periodBucket,
            range: range
        )
        return RangeSlice(
            dayKeys: keys,
            metrics: metrics,
            dayByKey: dayByKey,
            models: models,
            projects: projects
        )
    }

    private static func foldRows(
        _ rows: [NormalizedClientRow],
        models: inout [String: EntityTotals],
        bucket: inout Bucket
    ) -> (costUSD: Double, tokens: Int) {
        var dayCost: Double = 0
        var dayTokens = 0
        for row in rows {
            let tokens = row.tokens.total
            let cost = row.asClientRow.validCostUSD ?? 0
            dayCost += cost
            dayTokens = dayTokens.addingSaturating(tokens)

            bucket.tokens = bucket.tokens.addingSaturating(tokens)
            bucket.input = bucket.input.addingSaturating(row.tokens.input)
            bucket.output = bucket.output.addingSaturating(row.tokens.output)
            bucket.cacheRead = bucket.cacheRead.addingSaturating(row.tokens.cacheRead)
            bucket.cacheWrite = bucket.cacheWrite.addingSaturating(row.tokens.cacheWrite)
            bucket.reasoning = bucket.reasoning.addingSaturating(row.tokens.reasoning)
            if cost > 0 {
                bucket.estimatedCostUSD += cost
                bucket.pricedTokens = bucket.pricedTokens.addingSaturating(tokens)
            }

            guard tokens > 0 || cost > 0 else { continue }
            var modelEntry = models[row.canonicalModel] ?? EntityTotals(displayName: row.canonicalModel)
            modelEntry.costUSD += cost
            modelEntry.tokens = modelEntry.tokens.addingSaturating(tokens)
            models[row.canonicalModel] = modelEntry
        }
        return (dayCost, dayTokens)
    }

    private static func resolveDayCost(dayCost: Double, totalsCost: Double?) -> Double {
        if dayCost > 0 {
            return dayCost
        }
        if let totalsCost, totalsCost.isFinite, totalsCost > 0 {
            return totalsCost
        }
        return 0
    }

    private static func finalizeMetrics(
        dayByKey: [String: DayTotals],
        calendarDays: Int
    ) -> ComparisonPeriodMetrics {
        var totalCost: Double = 0
        var totalTokens = 0
        var totalMessages = 0
        var activeDays = 0
        for totals in dayByKey.values {
            totalCost += totals.costUSD
            totalTokens = totalTokens.addingSaturating(totals.tokens)
            totalMessages = totalMessages.addingSaturating(totals.messages)
            if totals.tokens > 0 || totals.messages > 0 || totals.costUSD > 0 {
                activeDays += 1
            }
        }
        return ComparisonPeriodMetrics(
            totalCostUSD: totalCost,
            totalTokens: totalTokens,
            messageCount: totalMessages,
            activeDays: activeDays,
            calendarDays: calendarDays
        )
    }

    private static func foldProjects(
        projectUsage: ProjectUsageSummary?,
        days: [NormalizedDay],
        periodBucket: Bucket,
        range: ComparisonDateRange
    ) -> [String: EntityTotals] {
        let aggregated = ProjectPeriodAggregator.aggregate(
            projectUsage: projectUsage,
            days: days,
            periodBucket: periodBucket,
            includesDate: { range.contains($0) }
        )
        var projects: [String: EntityTotals] = [:]
        for item in aggregated where !item.isUnattributed {
            guard item.tokens > 0 || item.estimatedCostUSD > 0 else { continue }
            projects[item.id] = EntityTotals(
                displayName: item.name,
                costUSD: item.estimatedCostUSD,
                tokens: item.tokens
            )
        }
        return projects
    }

    private static func buildPairedDays(
        sliceA: RangeSlice,
        sliceB: RangeSlice
    ) -> [ComparisonPairedDay] {
        let maxCount = max(sliceA.dayKeys.count, sliceB.dayKeys.count)
        var paired: [ComparisonPairedDay] = []
        paired.reserveCapacity(maxCount)

        for idx in 0 ..< maxCount {
            let slotA: ComparisonDaySlot? = idx < sliceA.dayKeys.count
                ? makeDaySlot(dateKey: sliceA.dayKeys[idx], totals: sliceA.dayByKey[sliceA.dayKeys[idx]])
                : nil
            let slotB: ComparisonDaySlot? = idx < sliceB.dayKeys.count
                ? makeDaySlot(dateKey: sliceB.dayKeys[idx], totals: sliceB.dayByKey[sliceB.dayKeys[idx]])
                : nil
            paired.append(ComparisonPairedDay(dayIndex: idx + 1, slotA: slotA, slotB: slotB))
        }
        return paired
    }

    private static func makeDaySlot(dateKey: String, totals: DayTotals?) -> ComparisonDaySlot {
        ComparisonDaySlot(
            dateKey: dateKey,
            costUSD: totals?.costUSD ?? 0,
            tokens: totals?.tokens ?? 0,
            messages: totals?.messages ?? 0
        )
    }

    private static func rankMovers(
        baseline: [String: EntityTotals],
        current: [String: EntityTotals]
    ) -> [ComparisonMover] {
        let allIDs = Set(baseline.keys).union(current.keys)
        var movers: [ComparisonMover] = []
        movers.reserveCapacity(allIDs.count)

        for entityID in allIDs {
            let entryA = baseline[entityID]
            let entryB = current[entityID]
            let name = entryB?.displayName ?? entryA?.displayName ?? entityID
            let mover = ComparisonMover(
                id: entityID,
                displayName: name,
                costA: entryA?.costUSD ?? 0,
                costB: entryB?.costUSD ?? 0,
                tokensA: entryA?.tokens ?? 0,
                tokensB: entryB?.tokens ?? 0
            )
            if mover.costA > 0 || mover.costB > 0 || mover.tokensA > 0 || mover.tokensB > 0 {
                movers.append(mover)
            }
        }

        movers.sort { lhs, rhs in
            let absCostL = abs(lhs.costDelta)
            let absCostR = abs(rhs.costDelta)
            if abs(absCostL - absCostR) > 1e-9 {
                return absCostL > absCostR
            }
            let absTokL = abs(lhs.tokenDelta)
            let absTokR = abs(rhs.tokenDelta)
            if absTokL != absTokR {
                return absTokL > absTokR
            }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }

        return Array(movers.prefix(maxMovers))
    }
}
