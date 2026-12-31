import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class PeriodComparisonEngineTests: XCTestCase {
    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .current
        return cal
    }

    func testTotalsDeltasAndNormalizedRates() throws {
        let result = PeriodComparisonEngine.compare(
            dailyContributions: makeBasicComparisonDays(),
            projectUsage: nil,
            rangeA: ComparisonDateRange(startKey: "2026-12-17", endKey: "2026-12-18"),
            rangeB: ComparisonDateRange(startKey: "2026-12-24", endKey: "2026-12-25"),
            calendar: utcCalendar
        )

        XCTAssertEqual(result.metricsA.totalCostUSD, 40.0, accuracy: 0.001)
        XCTAssertEqual(result.metricsB.totalCostUSD, 30.0, accuracy: 0.001)
        XCTAssertEqual(result.totalCostDelta.delta, -10.0, accuracy: 0.001)
        XCTAssertEqual(result.totalCostDelta.deltaPercent.formatted(chinese: false), "-25%")
        XCTAssertEqual(result.metricsA.totalTokens, 25000)
        XCTAssertEqual(result.metricsB.totalTokens, 20000)
        XCTAssertEqual(result.totalTokensDelta.delta, -5000, accuracy: 0.001)
        XCTAssertEqual(result.metricsA.messageCount, 200)
        XCTAssertEqual(result.metricsB.messageCount, 50)
        XCTAssertEqual(result.metricsA.activeDays, 2)
        XCTAssertEqual(result.metricsB.activeDays, 1)
        XCTAssertEqual(result.metricsA.costPerCalendarDay, 20.0, accuracy: 0.001)
        XCTAssertEqual(result.metricsB.costPerCalendarDay, 15.0, accuracy: 0.001)
        XCTAssertEqual(result.costPerDayDelta.delta, -5.0, accuracy: 0.001)

        let per100A = try XCTUnwrap(result.metricsA.costPer100Messages)
        let per100B = try XCTUnwrap(result.metricsB.costPer100Messages)
        XCTAssertEqual(per100A, 20.0, accuracy: 0.001)
        XCTAssertEqual(per100B, 60.0, accuracy: 0.001)
        XCTAssertEqual(result.costPer100MessagesDelta?.delta ?? 0, 40.0, accuracy: 0.001)
        XCTAssertFalse(result.hasDurationMismatch)
        XCTAssertFalse(result.hasDateOverlap)
        XCTAssertEqual(result.pairedDays.count, 2)
    }

    func testZeroBaselineHandledSafelyWithoutDivisionByZero() {
        let days = [
            makeDay(
                date: "2026-12-24",
                messages: 40,
                rows: [makeRow(model: "gpt-5", tokens: 8000, cost: 12.0)]
            )
        ]

        let rangeA = ComparisonDateRange(startKey: "2026-12-17", endKey: "2026-12-18")
        let rangeB = ComparisonDateRange(startKey: "2026-12-24", endKey: "2026-12-25")

        let result = PeriodComparisonEngine.compare(
            dailyContributions: days,
            projectUsage: nil,
            rangeA: rangeA,
            rangeB: rangeB,
            calendar: utcCalendar
        )

        XCTAssertEqual(result.totalCostDelta.deltaPercent, .new)
        XCTAssertEqual(result.totalCostDelta.deltaPercent.formatted(chinese: false), "New")
        XCTAssertEqual(result.totalTokensDelta.deltaPercent, .new)
        XCTAssertNil(result.metricsA.costPer100Messages)
        XCTAssertEqual(result.costPer100MessagesDelta?.deltaPercent, .new)

        let emptyResult = PeriodComparisonEngine.compare(
            dailyContributions: [],
            projectUsage: nil,
            rangeA: rangeA,
            rangeB: rangeB,
            calendar: utcCalendar
        )
        XCTAssertEqual(emptyResult.totalCostDelta.deltaPercent, .notApplicable)
        XCTAssertEqual(emptyResult.totalCostDelta.deltaPercent.formatted(chinese: false), "N/A")
        XCTAssertNil(emptyResult.costPer100MessagesDelta)
    }

    func testDurationMismatchOverlapAndEmptyTrailingSlots() {
        let days = [
            makeDay(
                date: "2026-12-20",
                messages: 10,
                rows: [makeRow(model: "claude-sonnet-4", tokens: 1000, cost: 2.0)]
            ),
            makeDay(
                date: "2026-12-26",
                messages: 20,
                rows: [makeRow(model: "claude-sonnet-4", tokens: 2000, cost: 4.0)]
            )
        ]

        let rangeA = ComparisonDateRange(startKey: "2026-12-18", endKey: "2026-12-22")
        let rangeB = ComparisonDateRange(startKey: "2026-12-21", endKey: "2026-12-27")

        let result = PeriodComparisonEngine.compare(
            dailyContributions: days,
            projectUsage: nil,
            rangeA: rangeA,
            rangeB: rangeB,
            calendar: utcCalendar
        )

        XCTAssertTrue(result.hasDurationMismatch)
        XCTAssertTrue(result.hasDateOverlap)
        XCTAssertEqual(result.overlapDayCount, 2)
        XCTAssertEqual(result.metricsA.calendarDays, 5)
        XCTAssertEqual(result.metricsB.calendarDays, 7)
        XCTAssertEqual(result.pairedDays.count, 7)

        XCTAssertNotNil(result.pairedDays[4].slotA)
        XCTAssertNotNil(result.pairedDays[4].slotB)
        XCTAssertNil(result.pairedDays[5].slotA)
        XCTAssertNotNil(result.pairedDays[5].slotB)
        XCTAssertNil(result.pairedDays[6].slotA)
        XCTAssertNotNil(result.pairedDays[6].slotB)
    }

    func testTopFiveModelAndProjectMoversRankingWithTiebreaker() throws {
        let projA = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/dev/work/proj-a"))
        let projB = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/dev/work/proj-b"))
        let result = PeriodComparisonEngine.compare(
            dailyContributions: makeMoverDays(),
            projectUsage: makeMoverProjectUsage(projA: projA, projB: projB),
            rangeA: ComparisonDateRange(startKey: "2026-12-17", endKey: "2026-12-17"),
            rangeB: ComparisonDateRange(startKey: "2026-12-24", endKey: "2026-12-24"),
            calendar: utcCalendar
        )

        XCTAssertEqual(result.topModelMovers.count, 5)
        XCTAssertEqual(
            result.topModelMovers.map(\.id),
            ["model-beta", "model-alpha", "model-gamma", "model-delta", "model-epsilon"]
        )
        XCTAssertEqual(result.topModelMovers[0].costA, 10.0, accuracy: 0.001)
        XCTAssertEqual(result.topModelMovers[0].costB, 20.0, accuracy: 0.001)
        XCTAssertEqual(result.topModelMovers[0].costDelta, 10.0, accuracy: 0.001)
        XCTAssertEqual(result.topModelMovers[0].tokenDelta, 8000)

        XCTAssertEqual(result.topProjectMovers.map(\.id), [projA.projectKey, projB.projectKey])
        XCTAssertEqual(result.topProjectMovers[0].costDelta, -25.0, accuracy: 0.001)
        XCTAssertEqual(result.topProjectMovers[1].costDelta, 12.0, accuracy: 0.001)
    }

    func testPresetsAndReversedDateRangeNormalization() throws {
        let parsers = ReaderDateParsers()
        parsers.syncTimeZone(utcCalendar.timeZone)
        let ref = try XCTUnwrap(parsers.parseISO8601OrDay("2026-12-30"))

        let last7 = ComparisonPreset.last7VsPrior7.resolveRanges(referenceDate: ref, calendar: utcCalendar)
        XCTAssertEqual(last7.rangeA, ComparisonDateRange(startKey: "2026-12-17", endKey: "2026-12-23"))
        XCTAssertEqual(last7.rangeB, ComparisonDateRange(startKey: "2026-12-24", endKey: "2026-12-30"))

        let monthPair = ComparisonPreset.thisMonthVsLastMonth.resolveRanges(referenceDate: ref, calendar: utcCalendar)
        XCTAssertEqual(monthPair.rangeA, ComparisonDateRange(startKey: "2026-11-01", endKey: "2026-11-30"))
        XCTAssertEqual(monthPair.rangeB, ComparisonDateRange(startKey: "2026-12-01", endKey: "2026-12-30"))

        let normalized = ComparisonDateRange(startKey: "2026-12-30", endKey: "2026-12-24")
        XCTAssertEqual(normalized.startKey, "2026-12-24")
        XCTAssertEqual(normalized.endKey, "2026-12-30")
    }

    @MainActor
    func testWindowStateSwapAndDrillDownTransitions() throws {
        let parsers = ReaderDateParsers()
        parsers.syncTimeZone(utcCalendar.timeZone)
        let ref = try XCTUnwrap(parsers.parseISO8601OrDay("2026-12-30"))

        let state = SessionExplorerWindowState(referenceDate: ref, calendar: utcCalendar)
        state.configureForCompare(referenceDate: ref, calendar: utcCalendar)
        state.compareMetric = .tokens

        let originalA = state.compareRangeA
        let originalB = state.compareRangeB
        state.swapCompareRanges()
        XCTAssertEqual(state.compareRangeA, originalB)
        XCTAssertEqual(state.compareRangeB, originalA)
        XCTAssertEqual(state.compareMetric, .tokens)
        XCTAssertEqual(state.comparePreset, .custom)

        state.drillDownFromModelMover("claude-opus-4")
        XCTAssertEqual(state.mode, .sessions)
        XCTAssertEqual(state.selectedModelID, "claude-opus-4")
        XCTAssertEqual(
            state.datePreset,
            .customRange(startKey: originalA.startKey, endKey: originalA.endKey)
        )
        XCTAssertEqual(state.sortField, .cost)
        XCTAssertFalse(state.sortAscending)

        state.mode = .compare
        state.drillDownFromProjectMover(projectKey: "ZMeter#1234", projectName: "ZMeter")
        XCTAssertEqual(state.mode, .sessions)
        XCTAssertNil(state.selectedModelID)
        XCTAssertEqual(state.selectedProjectKey, "ZMeter#1234")
        XCTAssertEqual(state.selectedProjectName, "ZMeter")
        XCTAssertEqual(
            state.datePreset,
            .customRange(startKey: originalA.startKey, endKey: originalA.endKey)
        )
        XCTAssertEqual(state.sortField, .cost)
        XCTAssertFalse(state.sortAscending)
    }
}

private extension PeriodComparisonEngineTests {
    func makeBasicComparisonDays() -> [NormalizedDay] {
        [
            makeDay(
                date: "2026-12-17",
                messages: 100,
                rows: [
                    makeRow(model: "claude-opus-4", tokens: 10000, cost: 20.0),
                    makeRow(model: "claude-sonnet-4", tokens: 5000, cost: 5.0)
                ]
            ),
            makeDay(
                date: "2026-12-18",
                messages: 100,
                rows: [makeRow(model: "claude-opus-4", tokens: 10000, cost: 15.0)]
            ),
            makeDay(
                date: "2026-12-24",
                messages: 50,
                rows: [
                    makeRow(model: "claude-opus-4", tokens: 4000, cost: 10.0),
                    makeRow(model: "claude-sonnet-4", tokens: 16000, cost: 20.0)
                ]
            )
        ]
    }

    func makeMoverDays() -> [NormalizedDay] {
        [
            makeDay(
                date: "2026-12-17",
                messages: 100,
                rows: [
                    makeRow(model: "model-alpha", tokens: 1000, cost: 10.0),
                    makeRow(model: "model-beta", tokens: 1000, cost: 10.0),
                    makeRow(model: "model-gamma", tokens: 1000, cost: 5.0),
                    makeRow(model: "model-delta", tokens: 1000, cost: 4.0),
                    makeRow(model: "model-epsilon", tokens: 1000, cost: 3.0),
                    makeRow(model: "model-zeta", tokens: 1000, cost: 1.0)
                ]
            ),
            makeDay(
                date: "2026-12-24",
                messages: 100,
                rows: [
                    makeRow(model: "model-alpha", tokens: 2000, cost: 20.0),
                    makeRow(model: "model-beta", tokens: 9000, cost: 20.0),
                    makeRow(model: "model-gamma", tokens: 1500, cost: 1.0),
                    makeRow(model: "model-delta", tokens: 1200, cost: 2.0),
                    makeRow(model: "model-epsilon", tokens: 1100, cost: 4.5),
                    makeRow(model: "model-zeta", tokens: 1050, cost: 1.5)
                ]
            )
        ]
    }

    func makeMoverProjectUsage(projA: ProjectIdentity, projB: ProjectIdentity) -> ProjectUsageSummary {
        var projectUsage = ProjectUsageSummary()
        projectUsage.record(
            identity: projA,
            date: "2026-12-17",
            client: "claude",
            model: "model-alpha",
            usage: ProjectDayUsage(input: 1000, explicitCostUSD: 30.0, explicitPricedTokens: 1000)
        )
        projectUsage.record(
            identity: projA,
            date: "2026-12-24",
            client: "claude",
            model: "model-alpha",
            usage: ProjectDayUsage(input: 500, explicitCostUSD: 5.0, explicitPricedTokens: 500)
        )
        projectUsage.record(
            identity: projB,
            date: "2026-12-24",
            client: "claude",
            model: "model-beta",
            usage: ProjectDayUsage(input: 4000, explicitCostUSD: 12.0, explicitPricedTokens: 4000)
        )
        return projectUsage
    }

    func makeDay(date: String, messages: Int, rows: [NormalizedClientRow]) -> NormalizedDay {
        let totalTokens = rows.reduce(0) { $0 + $1.tokens.total }
        let totalCost = rows.reduce(0.0) { $0 + ($1.cost ?? 0) }
        return NormalizedDay(
            date: date,
            totals: GraphJSON.Totals(tokens: totalTokens, messages: messages, cost: totalCost),
            rows: rows
        )
    }

    func makeRow(model: String, tokens: Int, cost: Double?) -> NormalizedClientRow {
        NormalizedClientRow(
            client: "claude",
            canonicalModel: model,
            rawModelId: model,
            providerId: "anthropic",
            tokens: GraphJSON.TokenBreakdown(
                input: tokens,
                output: 0,
                cacheRead: 0,
                cacheWrite: 0,
                reasoning: 0
            ),
            cost: cost
        )
    }
}
