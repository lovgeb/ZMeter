import AppKit
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class SubscriptionLedgerHeatmapCacheTests: XCTestCase {
    private func makeUTCCalendar(
        identifier: Calendar.Identifier = .gregorian,
        firstWeekday: Int = 2
    ) throws -> Calendar {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    private func makeSampleSubscriptions() -> [String: [AgentSubscription]] {
        [
            "claude": [
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-03-10"),
                AgentSubscription(amount: -15, currency: .usd, cycle: .monthly, startDate: "2026-08-20"),
                AgentSubscription(amount: 50, currency: .cny, cycle: .daily)
            ],
            "codex": [
                AgentSubscription(amount: 30, currency: .usd, cycle: .monthly, startDate: "2026-08-20")
            ]
        ]
    }

    func testHeatmapCacheReusesModelAndInvalidatesOnKeyChanges() throws {
        let utcCalendar = try makeUTCCalendar()
        let subscriptions = makeSampleSubscriptions()
        let cache = SubscriptionLedgerHeatmapCache(maxEntries: 3)

        let first = cache.yearModel(year: 2026, subscriptions: subscriptions, calendar: utcCalendar, chinese: false)
        let second = cache.yearModel(year: 2026, subscriptions: subscriptions, calendar: utcCalendar, chinese: false)
        XCTAssertEqual(first, second)
        XCTAssertEqual(cache.missCount, 1)
        XCTAssertEqual(cache.hitCount, 1)

        _ = cache.yearModel(year: 2025, subscriptions: subscriptions, calendar: utcCalendar, chinese: false)
        XCTAssertEqual(cache.missCount, 2)

        var updatedSubscriptions = subscriptions
        updatedSubscriptions["cursor"] = [
            AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-05-01")
        ]
        let afterAdd = cache.yearModel(
            year: 2026, subscriptions: updatedSubscriptions, calendar: utcCalendar, chinese: false
        )
        XCTAssertEqual(cache.missCount, 3)
        XCTAssertNotEqual(afterAdd.entries.count, first.entries.count)

        var tokyoCalendar = try makeUTCCalendar()
        tokyoCalendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        _ = cache.yearModel(year: 2026, subscriptions: updatedSubscriptions, calendar: tokyoCalendar, chinese: false)
        XCTAssertEqual(cache.missCount, 4)
        XCTAssertEqual(cache.count, 3)

        let sundayCalendar = try makeUTCCalendar(firstWeekday: 1)
        _ = cache.yearModel(year: 2026, subscriptions: updatedSubscriptions, calendar: sundayCalendar, chinese: false)
        XCTAssertEqual(cache.missCount, 5)

        let isoCalendar = try makeUTCCalendar(identifier: .iso8601)
        _ = cache.yearModel(year: 2026, subscriptions: updatedSubscriptions, calendar: isoCalendar, chinese: false)
        XCTAssertEqual(cache.missCount, 6)
        XCTAssertEqual(cache.count, 3)
    }

    func testHeatmapCacheBypassesNonFiniteAmountsAndSupportsInvalidation() throws {
        let utcCalendar = try makeUTCCalendar()
        let subscriptions = makeSampleSubscriptions()
        let cache = SubscriptionLedgerHeatmapCache()

        _ = cache.yearModel(year: 2026, subscriptions: subscriptions, calendar: utcCalendar, chinese: false)
        XCTAssertEqual(cache.count, 1)

        cache.invalidate()
        XCTAssertEqual(cache.count, 0)

        let nanSubscriptions: [String: [AgentSubscription]] = [
            "claude": [
                AgentSubscription(amount: .nan, currency: .usd, cycle: .monthly, startDate: "2026-03-10")
            ]
        ]
        _ = cache.yearModel(year: 2026, subscriptions: nanSubscriptions, calendar: utcCalendar, chinese: false)
        _ = cache.yearModel(year: 2026, subscriptions: nanSubscriptions, calendar: utcCalendar, chinese: false)
        XCTAssertEqual(cache.count, 0)
        XCTAssertEqual(cache.hitCount, 0)
        XCTAssertEqual(cache.missCount, 3)
    }

    @MainActor
    func testHeatmapCacheUsesIncludeAgentSummariesFalseParityAndPreservesPNGExport() throws {
        let utcCalendar = try makeUTCCalendar()
        let subscriptions = makeSampleSubscriptions()
        let cache = SubscriptionLedgerHeatmapCache()

        let cached = cache.yearModel(year: 2026, subscriptions: subscriptions, calendar: utcCalendar)
        let full = SubscriptionLedgerBuilder.buildYear(
            2026, from: subscriptions, calendar: utcCalendar, includeAgentSummaries: true
        )

        XCTAssertTrue(cached.agentSummaries.isEmpty)
        XCTAssertEqual(full.agentSummaries.count, 2)
        XCTAssertEqual(cached.year, full.year)
        XCTAssertEqual(cached.weeks, full.weeks)
        XCTAssertEqual(cached.monthLabels, full.monthLabels)
        XCTAssertEqual(cached.dayByKey, full.dayByKey)
        XCTAssertEqual(cached.columnIndexByDayKey, full.columnIndexByDayKey)
        XCTAssertEqual(cached.entries, full.entries)
        XCTAssertEqual(cached.undatedEntries, full.undatedEntries)
        XCTAssertEqual(cached.expenseTotal, full.expenseTotal)
        XCTAssertEqual(cached.rentalTotal, full.rentalTotal)
        XCTAssertEqual(cached.netTotal, full.netTotal)
        XCTAssertEqual(cached.isNetIncome, full.isNetIncome)
        XCTAssertEqual(cached.expenseCount, full.expenseCount)
        XCTAssertEqual(cached.rentalCount, full.rentalCount)

        let pngData = SubscriptionLedgerExporter.imageData(
            year: 2026, subscriptions: subscriptions, calendar: utcCalendar
        )
        XCTAssertNotNil(pngData)
    }

    func testHeatmapCacheBenchmarkConstantTimeReuse() throws {
        let utcCalendar = try makeUTCCalendar()
        let subscriptions: [String: [AgentSubscription]] = [
            "claude": [
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-01-15"),
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-06-15"),
                AgentSubscription(amount: -12, currency: .usd, cycle: .monthly, startDate: "2026-09-10")
            ],
            "codex": [
                AgentSubscription(amount: 30, currency: .usd, cycle: .monthly, startDate: "2026-03-01"),
                AgentSubscription(amount: 140, currency: .cny, cycle: .monthly, startDate: "2026-11-20")
            ],
            "cursor": [
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-04-05")
            ]
        ]

        let iterations = 200
        let uncachedStart = CFAbsoluteTimeGetCurrent()
        var uncachedTotal: String?
        for _ in 0 ..< iterations {
            uncachedTotal = SubscriptionLedgerBuilder.buildYear(
                2026, from: subscriptions, calendar: utcCalendar, includeAgentSummaries: false
            ).netTotal
        }
        let uncachedElapsed = CFAbsoluteTimeGetCurrent() - uncachedStart

        let cache = SubscriptionLedgerHeatmapCache()
        let cachedStart = CFAbsoluteTimeGetCurrent()
        var cachedTotal: String?
        for _ in 0 ..< iterations {
            cachedTotal = cache.yearModel(
                year: 2026, subscriptions: subscriptions, calendar: utcCalendar, chinese: false
            ).netTotal
        }
        let cachedElapsed = CFAbsoluteTimeGetCurrent() - cachedStart

        XCTAssertEqual(cachedTotal, uncachedTotal)
        XCTAssertEqual(cache.missCount, 1)
        XCTAssertEqual(cache.hitCount, iterations - 1)
        XCTAssertLessThan(cachedElapsed, uncachedElapsed)
    }

    @MainActor
    func testLedgerWindowStateReusesCacheAcrossUnrelatedStoreUpdates() throws {
        let utcCalendar = try makeUTCCalendar()
        let store = Store()
        store.subscriptions = makeSampleSubscriptions()
        let state = SubscriptionLedgerWindowState(year: 2026)

        let initial = state.heatmapYear(for: store.subscriptions, calendar: utcCalendar)
        XCTAssertEqual(state.heatmapCache.missCount, 1)
        XCTAssertEqual(state.heatmapCache.hitCount, 0)

        store.loading = true
        store.showQuotaSettings.toggle()
        _ = state.heatmapYear(for: store.subscriptions, calendar: utcCalendar)
        _ = state.heatmapYear(for: store.subscriptions, calendar: utcCalendar)
        XCTAssertEqual(state.heatmapCache.missCount, 1)
        XCTAssertEqual(state.heatmapCache.hitCount, 2)

        state.year = 2025
        let previousYear = state.heatmapYear(for: store.subscriptions, calendar: utcCalendar)
        XCTAssertEqual(previousYear.year, 2025)
        XCTAssertEqual(state.heatmapCache.missCount, 2)

        state.year = 2026
        store.subscriptions["cursor"] = [
            AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-07-01")
        ]
        let updated = state.heatmapYear(for: store.subscriptions, calendar: utcCalendar)
        XCTAssertEqual(updated.entries.count, initial.entries.count + 1)
        XCTAssertEqual(state.heatmapCache.missCount, 3)
    }

    @MainActor
    func testLedgerWindowControllerDetachesOnCloseAndWindowWillClose() {
        var buildCount = 0
        let cache = SubscriptionLedgerHeatmapCache { year, subscriptions, calendar in
            buildCount += 1
            return SubscriptionLedgerBuilder.buildYear(
                year, from: subscriptions, calendar: calendar, includeAgentSummaries: false
            )
        }
        let store = Store()
        let controller = SubscriptionLedgerWindowController(store: store, heatmapCache: cache)

        controller.show(year: 2026)
        guard let firstWindow = controller.window else {
            XCTFail("Expected ledger window to be created")
            return
        }
        XCTAssertTrue(controller.isRootViewAttached)
        XCTAssertFalse(firstWindow.isReleasedWhenClosed)
        firstWindow.contentViewController?.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertGreaterThanOrEqual(buildCount, 1)

        controller.close()
        XCTAssertFalse(controller.isRootViewAttached)
        let buildsAfterClose = buildCount

        store.subscriptions = makeSampleSubscriptions()
        store.loading = true
        firstWindow.contentViewController?.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(buildCount, buildsAfterClose)

        controller.show(year: 2025)
        XCTAssertTrue(controller.window === firstWindow)
        XCTAssertTrue(controller.isRootViewAttached)
        firstWindow.contentViewController?.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertGreaterThan(buildCount, buildsAfterClose)

        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: firstWindow))
        XCTAssertFalse(controller.isRootViewAttached)
        let buildsAfterWillClose = buildCount

        store.subscriptions["codex"] = [
            AgentSubscription(amount: 45, currency: .usd, cycle: .monthly, startDate: "2025-02-01")
        ]
        firstWindow.contentViewController?.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(buildCount, buildsAfterWillClose)

        controller.close()
    }
}
