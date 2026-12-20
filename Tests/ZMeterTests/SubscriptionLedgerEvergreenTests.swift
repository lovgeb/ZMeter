import XCTest
@testable import ZMeter
import ZMeterCore

final class SubscriptionLedgerEvergreenTests: XCTestCase {
    private func utcCalendar() throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        calendar.firstWeekday = 2
        return calendar
    }

    func testUndatedOnlyWorkspaceIncludesEvergreenTotalsAndKeepsHeatmapEmpty() throws {
        let calendar = try utcCalendar()
        let subscriptions: [String: [AgentSubscription]] = [
            "claude": [
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly),
                AgentSubscription(amount: -50, currency: .cny, cycle: .weekly)
            ]
        ]

        let model = SubscriptionLedgerBuilder.buildYear(2026, from: subscriptions, calendar: calendar)
        XCTAssertTrue(model.entries.isEmpty)
        XCTAssertEqual(model.undatedEntries.count, 2)
        XCTAssertTrue(model.dayByKey.values.allSatisfy { $0.kind == .empty && $0.entries.isEmpty })

        XCTAssertEqual(model.expenseCount, 1)
        XCTAssertEqual(model.datedExpenseCount, 0)
        XCTAssertEqual(model.evergreenExpenseCount, 1)
        XCTAssertEqual(model.rentalCount, 1)
        XCTAssertEqual(model.datedRentalCount, 0)
        XCTAssertEqual(model.evergreenRentalCount, 1)
        XCTAssertEqual(model.expenseTotal, "$20")
        XCTAssertEqual(model.rentalTotal, "¥50")
        XCTAssertEqual(model.agentSummaries.count, 1)
        XCTAssertEqual(model.agentSummaries.first?.entryCount, 2)
        XCTAssertEqual(model.agentSummaries.first?.expenseTotal, "$20")
        XCTAssertEqual(model.agentSummaries.first?.rentalTotal, "¥50")
        XCTAssertTrue(model.hasExportableEntries)
        XCTAssertTrue(SubscriptionLedgerWindowView.canExport(model: model))
        XCTAssertTrue(
            SubscriptionLedgerWindowView.shouldShowUndatedNotice(showAllLedgerRows: false, model: model)
        )
        XCTAssertFalse(
            SubscriptionLedgerWindowView.shouldShowUndatedNotice(showAllLedgerRows: true, model: model)
        )
    }

    func testEmptyYearWithoutUndatedEntriesDisablesExports() throws {
        let calendar = try utcCalendar()
        let subscriptions: [String: [AgentSubscription]] = [
            "claude": [
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2025-05-10")
            ]
        ]

        let model = SubscriptionLedgerBuilder.buildYear(2026, from: subscriptions, calendar: calendar)
        XCTAssertTrue(model.entries.isEmpty)
        XCTAssertTrue(model.undatedEntries.isEmpty)
        XCTAssertFalse(model.hasExportableEntries)
        XCTAssertFalse(SubscriptionLedgerWindowView.canExport(model: model))
        XCTAssertFalse(
            SubscriptionLedgerWindowView.shouldShowUndatedNotice(showAllLedgerRows: false, model: model)
        )
    }

    func testKPISubtitleBreakdownInEnglishAndChinese() {
        XCTAssertEqual(
            SubscriptionHeatmapYear.entryCountSubtitle(dated: 2, evergreen: 1, hasAnyUndated: true, chinese: false),
            "2 dated · 1 evergreen"
        )
        XCTAssertEqual(
            SubscriptionHeatmapYear.entryCountSubtitle(dated: 2, evergreen: 1, hasAnyUndated: true, chinese: true),
            "2 笔按日 · 1 笔常驻"
        )
        XCTAssertEqual(
            SubscriptionHeatmapYear.entryCountSubtitle(dated: 2, evergreen: 0, hasAnyUndated: true, chinese: false),
            "2 dated"
        )
        XCTAssertEqual(
            SubscriptionHeatmapYear.entryCountSubtitle(dated: 2, evergreen: 0, hasAnyUndated: true, chinese: true),
            "2 笔按日"
        )
        XCTAssertEqual(
            SubscriptionHeatmapYear.entryCountSubtitle(dated: 0, evergreen: 1, hasAnyUndated: true, chinese: false),
            "1 evergreen"
        )
        XCTAssertEqual(
            SubscriptionHeatmapYear.entryCountSubtitle(dated: 0, evergreen: 1, hasAnyUndated: true, chinese: true),
            "1 笔常驻"
        )
        XCTAssertEqual(
            SubscriptionHeatmapYear.entryCountSubtitle(dated: 1, evergreen: 0, hasAnyUndated: false, chinese: false),
            "1 entry"
        )
        XCTAssertEqual(
            SubscriptionHeatmapYear.entryCountSubtitle(dated: 0, evergreen: 0, hasAnyUndated: true, chinese: false),
            "0 entries"
        )
    }

    @MainActor
    func testYearScopedCSVAndPNGExportIncludeUndatedEvergreenEntries() throws {
        let calendar = try utcCalendar()
        let subscriptions: [String: [AgentSubscription]] = [
            "claude": [
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly),
                AgentSubscription(amount: 140, currency: .cny, cycle: .monthly, startDate: "2026-06-01")
            ],
            "codex": [
                AgentSubscription(amount: 30, currency: .usd, cycle: .monthly, startDate: "2025-03-01")
            ]
        ]

        let csvData = SubscriptionLedgerExporter.csvData(year: 2026, subscriptions: subscriptions, calendar: calendar)
        let csv = try XCTUnwrap(String(bytes: csvData, encoding: .utf8))
        let undatedLabel = prefersChinese ? "未设日期" : "Undated"
        let claudeName = AgentStyle.displayName(for: "claude")
        XCTAssertTrue(csv.contains("\(undatedLabel),USD,20,0,20,1,0"))
        XCTAssertTrue(csv.contains("2026,CNY,140,0,140,1,0"))
        XCTAssertTrue(csv.contains("\(claudeName),USD,20,0,20,1"))
        XCTAssertTrue(csv.contains("\(undatedLabel),\(claudeName),"))
        XCTAssertFalse(csv.contains("2025-03-01"))

        let undatedOnly: [String: [AgentSubscription]] = [
            "claude": [AgentSubscription(amount: 20, currency: .usd, cycle: .monthly)]
        ]
        let undatedCSVData = SubscriptionLedgerExporter.csvData(
            year: 2026,
            subscriptions: undatedOnly,
            calendar: calendar
        )
        let undatedCSV = try XCTUnwrap(String(bytes: undatedCSVData, encoding: .utf8))
        XCTAssertTrue(undatedCSV.contains("\(undatedLabel),USD,20,0,20,1,0"))
        XCTAssertTrue(undatedCSV.contains("\(claudeName),USD,20,0,20,1"))
        XCTAssertTrue(undatedCSV.contains("\(undatedLabel),\(claudeName),"))

        let pngData = SubscriptionLedgerExporter.imageData(year: 2026, subscriptions: undatedOnly, calendar: calendar)
        XCTAssertNotNil(pngData)
        if let pngData {
            XCTAssertGreaterThan(pngData.count, 1000)
            XCTAssertEqual(Array(pngData.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        }
    }
}
