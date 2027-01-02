import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class WeeklyRecapAndHTMLExportTests: XCTestCase {
    private func utcCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return cal
    }

    private func makeDate(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) throws -> Date {
        let cal = utcCalendar()
        let comps = DateComponents(year: year, month: month, day: day, hour: hour)
        return try XCTUnwrap(cal.date(from: comps))
    }

    private func makeContribution(
        date: String,
        agent: String,
        tokens: Int,
        input: Int = 0,
        cacheRead: Int = 0
    ) -> DayContribution {
        DayContribution(
            date: date,
            segments: [
                ModelSegment(
                    model: agent,
                    tokens: tokens,
                    input: input,
                    output: 0,
                    cacheRead: cacheRead,
                    cacheWrite: 0,
                    reasoning: 0
                )
            ],
            totalTokens: tokens
        )
    }

    func testWeeklyBuilderISOWeekBoundariesAcrossYearRollover() throws {
        let cal = utcCalendar()
        // 2025-12-29 (Mon) belongs to ISO week 2026-W01; 2025-12-28 (Sun) belongs to 2025-W52.
        // 2026-12-31 (Thu) and 2027-01-01 (Fri) both belong to ISO week 2026-W53.
        XCTAssertEqual(WeeklyBuilder.isoWeekKey(for: "2025-12-28", calendar: cal), "2025-W52")
        XCTAssertEqual(WeeklyBuilder.isoWeekKey(for: "2025-12-29", calendar: cal), "2026-W01")
        XCTAssertEqual(WeeklyBuilder.isoWeekKey(for: "2026-01-04", calendar: cal), "2026-W01")
        XCTAssertEqual(WeeklyBuilder.isoWeekKey(for: "2026-12-31", calendar: cal), "2026-W53")
        XCTAssertEqual(WeeklyBuilder.isoWeekKey(for: "2027-01-01", calendar: cal), "2026-W53")

        let days: [DayContribution] = [
            makeContribution(date: "2025-12-28", agent: "claude", tokens: 100),
            makeContribution(date: "2025-12-29", agent: "claude", tokens: 200),
            makeContribution(date: "2026-01-02", agent: "codex", tokens: 300),
            makeContribution(date: "2026-12-31", agent: "claude", tokens: 400),
            makeContribution(date: "2027-01-01", agent: "claude", tokens: 500)
        ]
        let weeks = WeeklyBuilder.build(
            from: days,
            messagesByDate: ["2025-12-29": 4, "2026-01-02": 6],
            calendar: cal
        )
        XCTAssertEqual(weeks.map(\.key), ["2026-W53", "2026-W01", "2025-W52"])

        let w53 = try XCTUnwrap(weeks.first { $0.key == "2026-W53" })
        XCTAssertEqual(w53.tokens, 900)
        XCTAssertEqual(w53.days.map(\.date), ["2026-12-31", "2027-01-01"])

        let w01 = try XCTUnwrap(weeks.first { $0.key == "2026-W01" })
        XCTAssertEqual(w01.tokens, 500)
        XCTAssertEqual(w01.messages, 10)
        XCTAssertEqual(w01.prev?.key, "2025-W52")

        XCTAssertEqual(ReportPeriodScope.previousPeriodKey(for: "2026-W01", calendar: cal), "2025-W52")
        XCTAssertEqual(ReportPeriodScope.previousPeriodKey(for: "2026-01", calendar: cal), "2025-12")
    }

    func testSamePointDeltaComparesRunningWeekDays1To3AndFinishedFullTotals() throws {
        let cal = utcCalendar()
        // 2026-W41: Oct 5 (Mon) - Oct 11 (Sun)
        // Mon-Wed = 1000 + 2000 + 3000 = 6000; Thu-Sun = 10000 (full week = 16000)
        let prevWeek = WeekReport(
            key: "2026-W41",
            tokens: 16000,
            days: [
                makeContribution(date: "2026-10-05", agent: "claude", tokens: 1000),
                makeContribution(date: "2026-10-06", agent: "claude", tokens: 2000),
                makeContribution(date: "2026-10-07", agent: "claude", tokens: 3000),
                makeContribution(date: "2026-10-08", agent: "claude", tokens: 10000)
            ]
        )
        // 2026-W42: Oct 12 (Mon) - Oct 18 (Sun)
        // Mon-Wed = 3000 + 3000 + 3000 = 9000 (+50% vs prior Mon-Wed 6000)
        let currentWeek = WeekReport(
            key: "2026-W42",
            tokens: 9000,
            days: [
                makeContribution(date: "2026-10-12", agent: "claude", tokens: 3000),
                makeContribution(date: "2026-10-13", agent: "claude", tokens: 3000),
                makeContribution(date: "2026-10-14", agent: "claude", tokens: 3000)
            ]
        )

        let wednesday = try makeDate(2026, 10, 14)
        let running = try XCTUnwrap(ReportPeriodScope.compareToPreviousPeriod(
            current: currentWeek,
            previous: prevWeek,
            at: wednesday,
            calendar: cal
        ))
        XCTAssertTrue(running.isSamePoint)
        XCTAssertEqual(running.elapsedDays, 3)
        XCTAssertEqual(running.currentTokens, 9000)
        XCTAssertEqual(running.previousTokens, 6000)
        XCTAssertEqual(try XCTUnwrap(running.deltaPercent), 50.0, accuracy: 0.01)
        XCTAssertEqual(running.formattedDeltaBadge(chinese: false), "Mon–Wed vs last Mon–Wed +50%")
        XCTAssertEqual(running.formattedDeltaBadge(chinese: true), "周一–周三 vs 上周同期 +50%")

        // After week ends (Oct 20), full totals are compared (9000 vs 16000 = -43.75%)
        let nextWeek = try makeDate(2026, 10, 20)
        let finished = try XCTUnwrap(ReportPeriodScope.compareToPreviousPeriod(
            current: currentWeek,
            previous: prevWeek,
            at: nextWeek,
            calendar: cal
        ))
        XCTAssertFalse(finished.isSamePoint)
        XCTAssertEqual(finished.currentTokens, 9000)
        XCTAssertEqual(finished.previousTokens, 16000)
        XCTAssertEqual(finished.formattedDeltaBadge(chinese: false), "vs last week −44%")
        XCTAssertEqual(finished.formattedDeltaBadge(chinese: true), "vs 上周 −44%")
    }

    func testReportHTMLExporterIsSelfContainedEscapedAndLocalized() throws {
        let cal = utcCalendar()
        let wednesday = try makeDate(2026, 10, 14)
        let xssModel = "claude</script><img src=x onerror=alert(1)>"
        let report = makeSampleWeekReport(modelName: xssModel)

        let htmlEN = ReportHTMLExporter.generateHTML(
            for: report,
            options: ReportHTMLOptions(
                hourlyPoints: [ReportHTMLHourlyPoint(date: "2026-10-14", hour: 14, tokens: 2_100_000)],
                generatedAt: wednesday,
                calendar: cal,
                chinese: false
            )
        )
        // Zero external links, scripts, fonts, or imports
        let withoutSVGNamespace = htmlEN.replacingOccurrences(of: "http://www.w3.org/2000/svg", with: "")
        XCTAssertFalse(withoutSVGNamespace.contains("http://"))
        XCTAssertFalse(withoutSVGNamespace.contains("https://"))
        XCTAssertFalse(htmlEN.contains("<link "))
        XCTAssertFalse(htmlEN.contains("<script src="))
        // Strict CSP meta tag pinned to the inline script hash
        let expectedHash = ReportHTMLExporter.inlineScriptSHA256Base64
        XCTAssertTrue(htmlEN.contains("http-equiv=\"Content-Security-Policy\""))
        XCTAssertTrue(htmlEN.contains("default-src 'none'"))
        XCTAssertTrue(htmlEN.contains("connect-src 'none'"))
        XCTAssertTrue(htmlEN.contains("script-src 'sha256-\(expectedHash)'"))
        XCTAssertTrue(htmlEN.contains("<script>\(ReportHTMLExporter.inlineScript)</script>"))
        // Strict escaping prevents script breakout (JSONEncoder escapes "/" as "\/" too)
        XCTAssertFalse(htmlEN.contains("</script><img"))
        XCTAssertFalse(htmlEN.contains("<img src=x"))
        XCTAssertTrue(htmlEN.contains("\\u003c\\/script\\u003e"))
        // Required interactive & fallback features present
        XCTAssertTrue(htmlEN.contains("prefers-color-scheme: dark"))
        XCTAssertTrue(htmlEN.contains("id=\"theme-switch\""))
        XCTAssertTrue(htmlEN.contains("data-metric=\"messages\""))
        XCTAssertTrue(htmlEN.contains("data-group=\"model\""))
        XCTAssertTrue(htmlEN.contains("<noscript>"))
        XCTAssertTrue(htmlEN.contains("WEEKLY USAGE REPORT"))

        let htmlZH = ReportHTMLExporter.generateHTML(
            for: report,
            options: ReportHTMLOptions(generatedAt: wednesday, calendar: cal, chinese: true)
        )
        XCTAssertTrue(htmlZH.contains("周度使用报告"))
        XCTAssertTrue(htmlZH.contains("lang=\"zh-CN\""))
    }

    private func makeSampleWeekReport(modelName: String) -> WeekReport {
        WeekReport(
            key: "2026-W42",
            tokens: 14_800_000,
            input: 4_000_000,
            output: 1_300_000,
            cacheRead: 9_500_000,
            messages: 240,
            agents: [
                MonthlyAgentRow(id: "claude", tokens: 8_580_000, messages: 150, activeDays: 3),
                MonthlyAgentRow(id: "codex", tokens: 6_220_000, messages: 90, activeDays: 3)
            ],
            models: [
                ModelSegment(
                    model: modelName,
                    tokens: 14_800_000,
                    input: 4_000_000,
                    output: 1_300_000,
                    cacheRead: 9_500_000,
                    cacheWrite: 0,
                    reasoning: 0
                )
            ],
            days: [
                makeContribution(date: "2026-10-12", agent: "claude", tokens: 4_100_000),
                makeContribution(date: "2026-10-13", agent: "claude", tokens: 4_500_000),
                makeContribution(date: "2026-10-14", agent: "codex", tokens: 6_200_000)
            ]
        )
    }

    @MainActor
    func testExportMenuAvailabilityIncludesWeeklyAndMonthlyHTML() {
        let weeksOnly = BottomDockBarView.exportMenuAvailability(
            weeksCount: 2,
            monthsCount: 0,
            yearsCount: 0,
            hasSubscriptions: false,
            isExporting: false
        )
        XCTAssertTrue(weeksOnly.showHTMLReport)
        XCTAssertTrue(weeksOnly.showWeeklyHTML)
        XCTAssertFalse(weeksOnly.showMonthlyHTML)
        XCTAssertFalse(weeksOnly.isDisabled)

        let monthsAndWeeks = BottomDockBarView.exportMenuAvailability(
            weeksCount: 4,
            monthsCount: 2,
            yearsCount: 1,
            hasSubscriptions: false,
            isExporting: false
        )
        XCTAssertTrue(monthsAndWeeks.showHTMLReport)
        XCTAssertTrue(monthsAndWeeks.showWeeklyHTML)
        XCTAssertTrue(monthsAndWeeks.showMonthlyHTML)
    }

    @MainActor
    func testSaveHTMLOffloadsEncodingAndTracksExportState() async {
        let report = WeekReport(key: "2026-W42", tokens: 1000)
        let targetURL = URL(filePath: "/tmp/zmeter-2026-W42-test.html")
        var states: [Bool] = []
        var writtenBytes: Data?

        let saved = await ReportExporter.saveHTML(
            report,
            chooseURL: { targetURL },
            writeData: { data, _ in writtenBytes = data },
            onError: { XCTFail("Unexpected error: \($0)") },
            onExportStateChange: { states.append($0) }
        )
        XCTAssertEqual(saved, targetURL)
        XCTAssertEqual(states, [true, false])
        XCTAssertNotNil(writtenBytes)
        let text = writtenBytes.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        XCTAssertTrue(text.contains("<!DOCTYPE html>"))
    }
}
