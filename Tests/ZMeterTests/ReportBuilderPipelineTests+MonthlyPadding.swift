import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

extension ReportBuilderPipelineTests {
    @MainActor
    func testReportCardViewMonthlyPaddingCapsAtMonthLengthAndHandlesInvalidDayKeys() throws {
        let generatedAt = try XCTUnwrap(
            Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 15))
        )
        let entries = [
            DayContribution(date: "2026-10-01", segments: [], totalTokens: 100),
            DayContribution(date: "2026-10-15", segments: [], totalTokens: 200),
            DayContribution(date: "2026-10-00", segments: [], totalTokens: 50),
            DayContribution(date: "2026-10-32", segments: [], totalTokens: 900),
            DayContribution(date: "2026-10-999999999", segments: [], totalTokens: 75),
            DayContribution(date: "2026-10--1", segments: [], totalTokens: 25)
        ]

        let monthReport = MonthReport(key: "2026-10", tokens: 1350, days: entries)
        let card = ReportCardView(data: monthReport, generatedAt: generatedAt)

        let padded = card.paddedChart
        XCTAssertEqual(padded.count, 31)
        XCTAssertEqual(padded.first?.date, "2026-10-01")
        XCTAssertEqual(padded.last?.date, "2026-10-31")
        XCTAssertEqual(
            padded.map(\.date),
            (1 ... 31).map { String(format: "2026-10-%02d", $0) }
        )
        XCTAssertFalse(padded.contains { $0.date == "2026-10-00" })
        XCTAssertFalse(padded.contains { $0.date == "2026-10-32" })
        XCTAssertFalse(padded.contains { $0.date == "2026-10-999999999" })
        XCTAssertFalse(padded.contains { $0.date == "2026-10--1" })
    }

    @MainActor
    func testReportCardViewMonthlyPaddingRespectsLeapYearAndRunningMonthSpan() throws {
        let afterFeb = try XCTUnwrap(
            Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 10))
        )
        let leapFeb = MonthReport(
            key: "2024-02",
            tokens: 200,
            days: [
                DayContribution(date: "2024-02-29", segments: [], totalTokens: 100),
                DayContribution(date: "2024-02-30", segments: [], totalTokens: 100)
            ]
        )
        let leapPadded = ReportCardView(data: leapFeb, generatedAt: afterFeb).paddedChart
        XCTAssertEqual(leapPadded.count, 29)
        XCTAssertEqual(leapPadded.last?.date, "2024-02-29")

        let commonFeb = MonthReport(
            key: "2026-02",
            tokens: 200,
            days: [
                DayContribution(date: "2026-02-28", segments: [], totalTokens: 100),
                DayContribution(date: "2026-02-29", segments: [], totalTokens: 50),
                DayContribution(date: "2026-02-999999999", segments: [], totalTokens: 50)
            ]
        )
        let commonPadded = ReportCardView(data: commonFeb, generatedAt: afterFeb).paddedChart
        XCTAssertEqual(commonPadded.count, 28)
        XCTAssertEqual(commonPadded.last?.date, "2026-02-28")

        let midOct = try XCTUnwrap(
            Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 10))
        )
        let runningOct = MonthReport(
            key: "2026-10",
            tokens: 300,
            days: [
                DayContribution(date: "2026-10-15", segments: [], totalTokens: 100),
                DayContribution(date: "2026-10-999999999", segments: [], totalTokens: 200)
            ]
        )
        let runningPadded = ReportCardView(data: runningOct, generatedAt: midOct).paddedChart
        XCTAssertEqual(runningPadded.count, 15)
        XCTAssertEqual(runningPadded.last?.date, "2026-10-15")
    }

    func testSnapshotBuilderMonthlyRollupIgnoresMalformedDateKeys() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1)))

        func makeContribution(date: String, tokens: Int, messages: Int = 1) -> GraphJSON.Contribution {
            let breakdown = GraphJSON.TokenBreakdown(
                input: tokens, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0
            )
            return GraphJSON.Contribution(
                date: date,
                totals: GraphJSON.Totals(tokens: tokens, messages: messages),
                clients: [
                    GraphJSON.ClientRow(client: "claude", modelId: "claude-sonnet-4", tokens: breakdown)
                ]
            )
        }

        let json = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 1000),
            contributions: [
                makeContribution(date: "2026-10-01", tokens: 300, messages: 3),
                makeContribution(date: "2026-10-00", tokens: 100, messages: 2),
                makeContribution(date: "2026-10-32", tokens: 100, messages: 2),
                makeContribution(date: "2026-10-999999999", tokens: 100, messages: 2),
                makeContribution(date: "2026-10--1", tokens: 100, messages: 2),
                makeContribution(date: "2026-02-29", tokens: 100, messages: 2),
                makeContribution(date: "2024-02-29", tokens: 200, messages: 4),
                makeContribution(date: "not-a-date", tokens: 100, messages: 2)
            ]
        )

        let snapshot = SnapshotBuilder.build(from: json, now: now, calendar: calendar)
        let byKey = Dictionary(uniqueKeysWithValues: snapshot.months.map { ($0.key, $0) })

        XCTAssertEqual(Set(byKey.keys), ["2026-10", "2024-02"])
        let oct = try XCTUnwrap(byKey["2026-10"])
        XCTAssertEqual(oct.days.map(\.date), ["2026-10-01"])
        XCTAssertEqual(oct.tokens, 300)
        XCTAssertEqual(oct.messages, 3)

        let leapFeb = try XCTUnwrap(byKey["2024-02"])
        XCTAssertEqual(leapFeb.days.map(\.date), ["2024-02-29"])
        XCTAssertEqual(leapFeb.tokens, 200)
        XCTAssertEqual(leapFeb.messages, 4)
    }
}
