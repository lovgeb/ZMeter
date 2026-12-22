import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class PeriodSubscriptionSummaryCacheTests: XCTestCase {
    private struct ParityCase {
        let subs: [String: [AgentSubscription]]
        let period: PeriodSnapshot
        let chinese: Bool
    }

    private func makePeriodSummaryTestSnapshot(calendar: Calendar, now: Date) -> UsageSnapshot {
        let json = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 22_800_000, totalCost: 96.40),
            contributions: [
                GraphJSON.Contribution(
                    date: "2026-12-15",
                    totals: GraphJSON.Totals(tokens: 22_800_000, messages: 120, cost: 96.40),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "claude",
                            modelId: "claude-sonnet-4",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 4_200_000, output: 1_000_000, cacheRead: 9_000_000, cacheWrite: 0, reasoning: 0
                            ),
                            cost: 64.20
                        ),
                        GraphJSON.ClientRow(
                            client: "codex",
                            modelId: "gpt-5-codex",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 2_600_000, output: 1_000_000, cacheRead: 5_000_000, cacheWrite: 0, reasoning: 0
                            ),
                            cost: 32.20
                        )
                    ]
                )
            ]
        )
        var autoclaw = AutoClawSummary()
        autoclaw.daily["2026-12-15"] = [
            "zai_auto": DayModelUsage(
                messages: 2, input: 100_000, output: 50000, cacheRead: 0, cacheWrite: 0, reasoning: 0
            )
        ]
        return SnapshotBuilder.build(from: json, autoclaw: autoclaw, now: now, calendar: calendar)
    }

    private func assertParity(
        _ item: ParityCase,
        referenceDate: Date,
        calendar: Calendar,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let summary = PeriodSubscriptionSummary.compute(
            subscriptions: item.subs,
            in: item.period,
            referenceDate: referenceDate,
            calendar: calendar,
            chinese: item.chinese
        )
        let expectedDock = DashboardView.dockPeriodCostSummary(
            item.subs, in: item.period, calendar: calendar, chinese: item.chinese
        )
        let expectedRange = DashboardView.formatPeriodRangeLabel(
            item.period, referenceDate: referenceDate, calendar: calendar, chinese: item.chinese
        )
        let expectedTooltip = DashboardView.formatDockCostTooltip(
            expectedDock, activePeriod: item.period, rangeLabel: expectedRange, chinese: item.chinese
        )
        XCTAssertEqual(summary.dockSummary.tag, expectedDock.tag, file: file, line: line)
        XCTAssertEqual(summary.dockSummary.amount, expectedDock.amount, file: file, line: line)
        XCTAssertEqual(summary.dockSummary.isNetIncome, expectedDock.isNetIncome, file: file, line: line)
        XCTAssertEqual(summary.dockSummary.isZero, expectedDock.isZero, file: file, line: line)
        XCTAssertEqual(summary.dockSummary.isEstimatedAPI, expectedDock.isEstimatedAPI, file: file, line: line)
        XCTAssertEqual(summary.dockSummary.dailyAvg, expectedDock.dailyAvg, file: file, line: line)
        XCTAssertEqual(
            summary.dockSummary.entries.map(\.key), expectedDock.entries.map(\.key), file: file, line: line
        )
        XCTAssertEqual(summary.dockTooltip, expectedTooltip, file: file, line: line)
    }

    func testPeriodSubscriptionSummaryParity() throws {
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let noon = try XCTUnwrap(utcCal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 12)))
        let snapshot = makePeriodSummaryTestSnapshot(calendar: utcCal, now: noon)
        let month = snapshot.period(.month)
        let usdSubs: [String: [AgentSubscription]] = [
            "claude": [AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-12-01")],
            "codex": [AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-12-01")]
        ]
        let cnySubs: [String: [AgentSubscription]] = [
            "claude": [AgentSubscription(amount: 140, currency: .cny, cycle: .monthly, startDate: "2026-12-01")]
        ]
        let rentalSubs: [String: [AgentSubscription]] = [
            "claude": [AgentSubscription(amount: -35, currency: .usd, cycle: .monthly, startDate: "2026-12-01")]
        ]
        let cases = [
            ParityCase(subs: usdSubs, period: month, chinese: false),
            ParityCase(subs: usdSubs, period: month, chinese: true),
            ParityCase(subs: usdSubs, period: snapshot.period(.day), chinese: false),
            ParityCase(subs: cnySubs, period: month, chinese: false),
            ParityCase(subs: rentalSubs, period: month, chinese: false),
            ParityCase(subs: [:], period: month, chinese: false),
            ParityCase(subs: [:], period: snapshot.period(.month, offset: -1), chinese: false)
        ]
        for item in cases {
            assertParity(item, referenceDate: noon, calendar: utcCal)
        }
    }

    func testPeriodSubscriptionSummaryCacheHitsAndInvalidation() throws {
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let noon = try XCTUnwrap(utcCal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 12)))
        let evening = try XCTUnwrap(utcCal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 23)))
        let nextDay = try XCTUnwrap(utcCal.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 8)))
        let snapshot = makePeriodSummaryTestSnapshot(calendar: utcCal, now: noon)
        let month = snapshot.period(.month)
        let day = snapshot.period(.day)

        let usdSubs: [String: [AgentSubscription]] = [
            "claude": [AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-12-01")]
        ]
        let cnySubs: [String: [AgentSubscription]] = [
            "claude": [AgentSubscription(amount: 140, currency: .cny, cycle: .monthly, startDate: "2026-12-01")]
        ]

        let cache = PeriodSubscriptionSummaryCache(maxEntries: 3)
        let first = cache.summary(
            subscriptions: usdSubs, in: month, referenceDate: noon, calendar: utcCal, chinese: false
        )
        let second = cache.summary(
            subscriptions: usdSubs, in: month, referenceDate: evening, calendar: utcCal, chinese: false
        )
        XCTAssertEqual(cache.missCount, 1)
        XCTAssertEqual(cache.hitCount, 1)
        XCTAssertEqual(second.dockTooltip, first.dockTooltip)

        _ = cache.summary(subscriptions: usdSubs, in: month, referenceDate: noon, calendar: utcCal, chinese: true)
        _ = cache.summary(subscriptions: usdSubs, in: day, referenceDate: noon, calendar: utcCal, chinese: false)
        _ = cache.summary(subscriptions: cnySubs, in: month, referenceDate: noon, calendar: utcCal, chinese: false)
        XCTAssertEqual(cache.missCount, 4)
        XCTAssertEqual(cache.count, 3)

        _ = cache.summary(subscriptions: cnySubs, in: month, referenceDate: nextDay, calendar: utcCal, chinese: false)
        var tokyoCal = Calendar(identifier: .gregorian)
        tokyoCal.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        _ = cache.summary(subscriptions: cnySubs, in: month, referenceDate: nextDay, calendar: tokyoCal, chinese: false)
        XCTAssertEqual(cache.missCount, 6)
        XCTAssertEqual(cache.count, 3)
    }

    @MainActor
    func testStorePeriodSubscriptionSummaryReusesCacheAcrossUnrelatedUpdates() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 12)))
        let snapshot = makePeriodSummaryTestSnapshot(calendar: cal, now: now)
        let month = snapshot.period(.month)
        let week = snapshot.period(.week)

        let store = Store()
        store.snapshot = snapshot
        store.subscriptions = [
            "claude": [AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-12-01")]
        ]

        let initial = store.periodSubscriptionSummary(for: month, chinese: false)
        XCTAssertEqual(initial.periodTotal, "$20")
        XCTAssertEqual(store.periodSubscriptionSummaryCache.missCount, 1)
        XCTAssertEqual(store.periodSubscriptionSummaryCache.hitCount, 0)

        store.statusBarNow = now.addingTimeInterval(30)
        _ = store.periodSubscriptionSummary(for: month, chinese: false)
        store.liveAgents = [
            LiveAgent(id: "claude", hour: nil, lastActivity: now, today: Bucket(), models: ["claude-sonnet-4"])
        ]
        _ = store.periodSubscriptionSummary(for: month, chinese: false)
        store.loading = true
        _ = store.periodSubscriptionSummary(for: month, chinese: false)
        store.isCheckingPrerequisites.toggle()
        _ = store.periodSubscriptionSummary(for: month, chinese: false)
        XCTAssertEqual(store.periodSubscriptionSummaryCache.missCount, 1)
        XCTAssertEqual(store.periodSubscriptionSummaryCache.hitCount, 4)

        store.subscriptions["codex"] = [
            AgentSubscription(amount: 30, currency: .usd, cycle: .monthly, startDate: "2026-12-01")
        ]
        let afterEdit = store.periodSubscriptionSummary(for: month, chinese: false)
        XCTAssertEqual(afterEdit.periodTotal, "$50")
        XCTAssertEqual(afterEdit.dockSummary.amount, "$50")
        XCTAssertEqual(store.periodSubscriptionSummaryCache.missCount, 2)

        let weekSummary = store.periodSubscriptionSummary(for: week, chinese: false)
        XCTAssertEqual(weekSummary.dockSummary.tag, "Wk")
        _ = store.periodSubscriptionSummary(for: week, chinese: false)
        XCTAssertEqual(store.periodSubscriptionSummaryCache.missCount, 3)
        XCTAssertEqual(store.periodSubscriptionSummaryCache.hitCount, 5)
    }

    func testPeriodSubscriptionSummaryCacheBenchmark() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 12)))
        let snapshot = makePeriodSummaryTestSnapshot(calendar: cal, now: now)
        let month = snapshot.period(.month)
        let subscriptions: [String: [AgentSubscription]] = [
            "claude": [
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-12-01"),
                AgentSubscription(amount: 100, currency: .usd, cycle: .yearly, startDate: "2026-01-01")
            ],
            "codex": [AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-12-01")],
            "cursor": [AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-11-20")],
            "copilot": [AgentSubscription(amount: 10, currency: .usd, cycle: .monthly, startDate: "2026-12-01")],
            "zcode": [AgentSubscription(amount: 7, currency: .usd, cycle: .weekly, startDate: "2026-12-08")],
            "kimi": [AgentSubscription(amount: 2, currency: .usd, cycle: .daily, startDate: "2026-12-10")],
            "antigravity": [AgentSubscription(amount: 15, currency: .usd, cycle: .monthly, startDate: "2026-12-01")],
            "opencode": [AgentSubscription(amount: 12, currency: .usd, cycle: .monthly, startDate: "2026-12-01")],
            "cline": [AgentSubscription(amount: 8, currency: .usd, cycle: .monthly, startDate: "2026-12-01")],
            "deveco": [AgentSubscription(amount: 5, currency: .usd, cycle: .monthly, startDate: "2026-12-01")],
            "hermes": [AgentSubscription(amount: 18, currency: .usd, cycle: .monthly, startDate: "2026-12-01")],
            "autoclaw": [AgentSubscription(amount: -10, currency: .usd, cycle: .monthly, startDate: "2026-12-01")]
        ]

        let iterations = 500
        let uncachedStart = CFAbsoluteTimeGetCurrent()
        var uncachedTooltip = ""
        for _ in 0 ..< iterations {
            uncachedTooltip = PeriodSubscriptionSummary.compute(
                subscriptions: subscriptions, in: month, referenceDate: now, calendar: cal, chinese: false
            ).dockTooltip
        }
        let uncachedElapsed = CFAbsoluteTimeGetCurrent() - uncachedStart

        let cache = PeriodSubscriptionSummaryCache()
        let cachedStart = CFAbsoluteTimeGetCurrent()
        var cachedTooltip = ""
        for _ in 0 ..< iterations {
            cachedTooltip = cache.summary(
                subscriptions: subscriptions, in: month, referenceDate: now, calendar: cal, chinese: false
            ).dockTooltip
        }
        let cachedElapsed = CFAbsoluteTimeGetCurrent() - cachedStart

        XCTAssertEqual(cachedTooltip, uncachedTooltip)
        XCTAssertEqual(cache.missCount, 1)
        XCTAssertEqual(cache.hitCount, iterations - 1)
        XCTAssertLessThan(cachedElapsed, uncachedElapsed)
    }
}
