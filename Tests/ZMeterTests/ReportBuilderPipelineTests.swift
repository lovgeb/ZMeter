import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class ReportBuilderPipelineTests: XCTestCase {
    private func makeModel(
        tokens: Int,
        input: Int = 0,
        output: Int = 0,
        cacheRead: Int = 0,
        cacheWrite: Int = 0,
        reasoning: Int = 0,
        days: Set<String> = []
    ) -> MonthlyModelAcc {
        MonthlyModelAcc(
            tokens: tokens,
            input: input,
            output: output,
            cacheRead: cacheRead,
            cacheWrite: cacheWrite,
            reasoning: reasoning,
            days: days
        )
    }

    private func makeAgent(
        tokens: Int,
        input: Int = 0,
        output: Int = 0,
        cacheRead: Int = 0,
        cacheWrite: Int = 0,
        reasoning: Int = 0,
        messages: Int = 0,
        hasMessages: Bool = false,
        dayTokens: [String: Int] = [:],
        models: [String: MonthlyModelAcc] = [:]
    ) -> MonthlyAgentAcc {
        var acc = MonthlyAgentAcc()
        acc.tokens = tokens
        acc.input = input
        acc.output = output
        acc.cacheRead = cacheRead
        acc.cacheWrite = cacheWrite
        acc.reasoning = reasoning
        acc.messages = messages
        acc.hasMessages = hasMessages
        acc.dayTokens = dayTokens
        acc.models = models
        return acc
    }

    func testMonthlyAndYearlyBuildersTieBreakingSortsAgentsAndModels() throws {
        let codex = makeAgent(
            tokens: 500,
            input: 300,
            output: 200,
            dayTokens: ["2026-04-01": 500],
            models: [
                "gpt-5": makeModel(tokens: 250, input: 150, output: 100, days: ["2026-04-01"]),
                "claude-opus-4": makeModel(tokens: 250, input: 150, output: 100, days: ["2026-04-01"])
            ]
        )
        let claude = makeAgent(
            tokens: 500,
            input: 300,
            output: 200,
            dayTokens: ["2026-04-02": 500],
            models: [
                "gpt-5": makeModel(tokens: 250, input: 150, output: 100, days: ["2026-04-02"]),
                "claude-opus-4": makeModel(tokens: 250, input: 150, output: 100, days: ["2026-04-02"])
            ]
        )

        let months = MonthlyBuilder.finalize(
            ["2026-04": ["codex": codex, "claude": claude]],
            monthMessages: ["2026-04": 12]
        )
        let month = try XCTUnwrap(months.first)
        XCTAssertEqual(month.agents.map(\.id), ["claude", "codex"])
        XCTAssertEqual(month.agents.first?.models.map(\.model), ["claude-opus-4", "gpt-5"])
        XCTAssertEqual(month.models.map(\.model), ["claude-opus-4", "gpt-5"])
        XCTAssertEqual(month.models.map(\.tokens), [500, 500])

        let years = YearlyBuilder.finalize(from: months)
        let year = try XCTUnwrap(years.first)
        XCTAssertEqual(year.agents.map(\.id), ["claude", "codex"])
        XCTAssertEqual(year.agents.first?.models.map(\.model), ["claude-opus-4", "gpt-5"])
        XCTAssertEqual(year.models.map(\.model), ["claude-opus-4", "gpt-5"])
        XCTAssertEqual(year.models.map(\.tokens), [500, 500])
    }

    func testMonthlyAndYearlyBuildersHasMessagesGating() throws {
        let janAgents: [String: MonthlyAgentAcc] = [
            "silent": makeAgent(tokens: 100, messages: 99, hasMessages: false, dayTokens: ["2026-01-01": 100]),
            "zero": makeAgent(tokens: 200, messages: 0, hasMessages: true, dayTokens: ["2026-01-01": 200]),
            "mixed": makeAgent(tokens: 300, messages: 0, hasMessages: false, dayTokens: ["2026-01-01": 300])
        ]
        let febAgents: [String: MonthlyAgentAcc] = [
            "silent": makeAgent(tokens: 100, messages: 50, hasMessages: false, dayTokens: ["2026-02-01": 100]),
            "zero": makeAgent(tokens: 200, messages: 0, hasMessages: true, dayTokens: ["2026-02-01": 200]),
            "mixed": makeAgent(tokens: 300, messages: 0, hasMessages: true, dayTokens: ["2026-02-01": 300])
        ]

        let months = MonthlyBuilder.finalize(
            ["2026-01": janAgents, "2026-02": febAgents],
            monthMessages: ["2026-01": 10, "2026-02": 20]
        )
        let byKey = Dictionary(uniqueKeysWithValues: months.map { ($0.key, $0) })
        let jan = try XCTUnwrap(byKey["2026-01"])
        let janByID = Dictionary(uniqueKeysWithValues: jan.agents.map { ($0.id, $0) })
        XCTAssertNil(janByID["silent"]?.messages)
        XCTAssertEqual(janByID["zero"]?.messages, 0)
        XCTAssertNil(janByID["mixed"]?.messages)

        let year = try XCTUnwrap(YearlyBuilder.finalize(from: months).first)
        let yearByID = Dictionary(uniqueKeysWithValues: year.agents.map { ($0.id, $0) })
        XCTAssertNil(yearByID["silent"]?.messages)
        XCTAssertEqual(yearByID["zero"]?.messages, 0)
        XCTAssertEqual(yearByID["mixed"]?.messages, 0)
    }

    func testMonthlyAndYearlyBuildersChartStackingAndActiveDays() throws {
        let janAgents: [String: MonthlyAgentAcc] = [
            "alpha": makeAgent(tokens: 100, dayTokens: ["2026-01-01": 100, "2026-01-02": 0]),
            "beta": makeAgent(tokens: 400, dayTokens: ["2026-01-01": 400])
        ]
        let febAgents: [String: MonthlyAgentAcc] = [
            "alpha": makeAgent(tokens: 900, dayTokens: ["2026-02-01": 400, "2026-02-02": 500]),
            "beta": makeAgent(tokens: 100, dayTokens: ["2026-02-01": 100])
        ]

        let months = MonthlyBuilder.finalize(["2026-01": janAgents, "2026-02": febAgents], monthMessages: [:])
        let byKey = Dictionary(uniqueKeysWithValues: months.map { ($0.key, $0) })
        let jan = try XCTUnwrap(byKey["2026-01"])
        XCTAssertEqual(jan.agents.first { $0.id == "alpha" }?.activeDays, 2)
        XCTAssertEqual(jan.activeDays, 1)
        XCTAssertEqual(jan.days.map(\.date), ["2026-01-01"])
        XCTAssertEqual(jan.days.first?.segments.map(\.model), ["beta", "alpha"])

        let year = try XCTUnwrap(YearlyBuilder.finalize(from: months).first)
        XCTAssertEqual(year.agents.map(\.id), ["alpha", "beta"])
        XCTAssertEqual(year.activeDays, 3)
        XCTAssertEqual(year.agents.first?.activeDays, 4)
        XCTAssertEqual(year.chart.map(\.date), ["2026-01", "2026-02"])
        XCTAssertEqual(year.chart[0].segments.map(\.model), ["alpha", "beta"])
        XCTAssertEqual(year.chart[1].segments.map(\.model), ["alpha", "beta"])

        let chart = ReportAggregation.buildChart(
            entries: [
                ReportChartEntry(
                    date: "2026-01-01",
                    agentTokens: [(id: "unranked", tokens: 50), (id: "alpha", tokens: 100)],
                    totalTokens: 150
                )
            ],
            rankedBy: [MonthlyAgentRow(id: "alpha", tokens: 100)]
        )
        XCTAssertEqual(chart.first?.segments.map(\.model), ["alpha", "unranked"])
    }

    func testMonthlyAndYearlyBuildersReportPrevChaining() {
        let months = MonthlyBuilder.finalize(
            [
                "2025-12": ["claude": makeAgent(tokens: 100, dayTokens: ["2025-12-10": 100])],
                "2026-01": ["claude": makeAgent(tokens: 200, dayTokens: ["2026-01-05": 200])],
                "2026-03": ["claude": makeAgent(tokens: 300, dayTokens: ["2026-03-01": 100, "2026-03-02": 200])]
            ],
            monthMessages: ["2025-12": 1, "2026-01": 2, "2026-03": 3]
        )

        XCTAssertEqual(months.map(\.key), ["2026-03", "2026-01", "2025-12"])
        XCTAssertEqual(months[0].prev?.key, "2026-01")
        XCTAssertEqual(months[0].prev?.tokens, 200)
        XCTAssertEqual(months[0].prev?.messages, 2)
        XCTAssertEqual(months[0].prev?.activeDays, 1)
        XCTAssertEqual(months[1].prev?.key, "2025-12")
        XCTAssertEqual(months[1].prev?.tokens, 100)
        XCTAssertNil(months[2].prev)

        let years = YearlyBuilder.finalize(from: months)
        XCTAssertEqual(years.map(\.key), ["2026", "2025"])
        XCTAssertEqual(years[0].prev?.key, "2025")
        XCTAssertEqual(years[0].prev?.tokens, 100)
        XCTAssertEqual(years[0].prev?.messages, 1)
        XCTAssertEqual(years[0].prev?.activeDays, 1)
        XCTAssertNil(years[1].prev)
    }

    func testMonthlyBuilderSaturatesAllTokenFields() throws {
        let modelMax = makeModel(
            tokens: Int.max, input: Int.max, output: Int.max,
            cacheRead: Int.max, cacheWrite: Int.max, reasoning: Int.max, days: ["2026-04-01"]
        )
        let modelOne = makeModel(
            tokens: 1, input: 1, output: 1,
            cacheRead: 1, cacheWrite: 1, reasoning: 1, days: ["2026-04-02"]
        )
        let agentMax = makeAgent(
            tokens: Int.max, input: Int.max, output: Int.max,
            cacheRead: Int.max, cacheWrite: Int.max, reasoning: Int.max,
            messages: Int.max, hasMessages: true,
            dayTokens: ["2026-04-01": Int.max], models: ["claude-opus-4": modelMax]
        )
        let agentOne = makeAgent(
            tokens: 1, input: 1, output: 1,
            cacheRead: 1, cacheWrite: 1, reasoning: 1,
            messages: 1, hasMessages: true,
            dayTokens: ["2026-04-01": 1], models: ["claude-opus-4": modelOne]
        )

        let month = try XCTUnwrap(
            MonthlyBuilder.finalize(
                ["2026-04": ["claude": agentMax, "codex": agentOne]],
                monthMessages: ["2026-04": Int.max]
            ).first
        )
        XCTAssertEqual(month.tokens, Int.max)
        XCTAssertEqual(month.input, Int.max)
        XCTAssertEqual(month.output, Int.max)
        XCTAssertEqual(month.cacheRead, Int.max)
        XCTAssertEqual(month.cacheWrite, Int.max)
        XCTAssertEqual(month.reasoning, Int.max)
        XCTAssertEqual(month.models.first?.reasoning, Int.max)
    }

    func testYearlyBuilderSaturatesTokensMessagesAndActiveDays() throws {
        let seg = ModelSegment(
            model: "claude-opus-4", tokens: Int.max, input: Int.max, output: Int.max,
            cacheRead: Int.max, cacheWrite: Int.max, reasoning: Int.max
        )
        let row = MonthlyAgentRow(
            id: "claude", tokens: Int.max, input: Int.max, output: Int.max,
            cacheRead: Int.max, cacheWrite: Int.max, reasoning: Int.max,
            messages: Int.max, activeDays: Int.max, models: [seg]
        )
        let month = MonthReport(
            key: "2026-04", tokens: Int.max, input: Int.max, output: Int.max,
            cacheRead: Int.max, cacheWrite: Int.max, reasoning: Int.max,
            messages: Int.max, agents: [row], models: [seg], days: []
        )

        let year = try XCTUnwrap(YearlyBuilder.finalize(from: [month, month]).first)
        XCTAssertEqual(year.tokens, Int.max)
        XCTAssertEqual(year.input, Int.max)
        XCTAssertEqual(year.output, Int.max)
        XCTAssertEqual(year.cacheRead, Int.max)
        XCTAssertEqual(year.cacheWrite, Int.max)
        XCTAssertEqual(year.reasoning, Int.max)
        XCTAssertEqual(year.messages, Int.max)
        XCTAssertEqual(year.agents.first?.messages, Int.max)
        XCTAssertEqual(year.agents.first?.activeDays, Int.max)
    }
}

extension ReportBuilderPipelineTests {
    func testReportCardPrevLabelValidAndOutOfRangeMonths() {
        XCTAssertEqual(ReportCardFormatting.prevLabel(for: nil, chinese: false), "")
        XCTAssertEqual(ReportCardFormatting.prevLabel(for: "2025", chinese: false), "vs 2025")
        XCTAssertEqual(ReportCardFormatting.prevLabel(for: "2025", chinese: true), "vs 2025")

        XCTAssertEqual(ReportCardFormatting.prevLabel(for: "2026-01", chinese: false), "vs Jan")
        XCTAssertEqual(ReportCardFormatting.prevLabel(for: "2026-10", chinese: false), "vs Oct")
        XCTAssertEqual(ReportCardFormatting.prevLabel(for: "2026-12", chinese: false), "vs Dec")
        XCTAssertEqual(ReportCardFormatting.prevLabel(for: "2026-01", chinese: true), "vs 1月")
        XCTAssertEqual(ReportCardFormatting.prevLabel(for: "2026-10", chinese: true), "vs 10月")
        XCTAssertEqual(ReportCardFormatting.prevLabel(for: "2026-12", chinese: true), "vs 12月")

        for invalidKey in ["2026-00", "2026-13", "2026-99", "2026--1"] {
            XCTAssertEqual(ReportCardFormatting.prevLabel(for: invalidKey, chinese: false), "vs \(invalidKey)")
            XCTAssertEqual(ReportCardFormatting.prevLabel(for: invalidKey, chinese: true), "vs \(invalidKey)")
        }
    }

    func testReportCardAxisLabelAndShortDateValidAndOutOfRangeMonths() {
        XCTAssertEqual(ReportCardFormatting.axisLabel(for: "2026-11-04", chinese: false), "4")
        XCTAssertEqual(ReportCardFormatting.shortDate("2026-11-04", chinese: false), "11/4")

        XCTAssertEqual(ReportCardFormatting.axisLabel(for: "2026-01", chinese: false), "Jan")
        XCTAssertEqual(ReportCardFormatting.axisLabel(for: "2026-10", chinese: false), "Oct")
        XCTAssertEqual(ReportCardFormatting.axisLabel(for: "2026-12", chinese: false), "Dec")
        XCTAssertEqual(ReportCardFormatting.axisLabel(for: "2026-01", chinese: true), "1月")
        XCTAssertEqual(ReportCardFormatting.axisLabel(for: "2026-10", chinese: true), "10月")
        XCTAssertEqual(ReportCardFormatting.axisLabel(for: "2026-12", chinese: true), "12月")

        for invalidKey in ["2026-00", "2026-13", "2026-99", "2026--1"] {
            XCTAssertEqual(ReportCardFormatting.axisLabel(for: invalidKey, chinese: false), invalidKey)
            XCTAssertEqual(ReportCardFormatting.axisLabel(for: invalidKey, chinese: true), invalidKey)
            XCTAssertEqual(ReportCardFormatting.shortDate(invalidKey, chinese: false), invalidKey)
            XCTAssertEqual(ReportCardFormatting.shortDate(invalidKey, chinese: true), invalidKey)
        }
    }

    func testReportCardShortMonthLabelBoundsCheck() {
        XCTAssertEqual(ReportCardFormatting.shortMonthLabel(for: 1, chinese: false), "Jan")
        XCTAssertEqual(ReportCardFormatting.shortMonthLabel(for: 12, chinese: false), "Dec")
        XCTAssertEqual(ReportCardFormatting.shortMonthLabel(for: 1, chinese: true), "1月")
        XCTAssertEqual(ReportCardFormatting.shortMonthLabel(for: 12, chinese: true), "12月")

        for outOfRange in [-1, 0, 13, 99] {
            XCTAssertNil(ReportCardFormatting.shortMonthLabel(for: outOfRange, chinese: false))
            XCTAssertNil(ReportCardFormatting.shortMonthLabel(for: outOfRange, chinese: true))
        }
    }

    @MainActor
    func testReportCardViewYearlyPaddingCapsAtTwelveAndHandlesInvalidMonthKeys() {
        var entries = (1 ... 12).map { month in
            DayContribution(
                date: String(format: "2026-%02d", month),
                segments: [],
                totalTokens: 100
            )
        }
        entries.append(DayContribution(date: "2026-00", segments: [], totalTokens: 50))
        entries.append(DayContribution(date: "2026-13", segments: [], totalTokens: 900))
        entries.append(DayContribution(date: "2026-99", segments: [], totalTokens: 75))
        entries.append(DayContribution(date: "2026--1", segments: [], totalTokens: 25))

        let yearReport = YearReport(
            key: "2026",
            tokens: 2250,
            chart: entries,
            prev: ReportPrev(key: "2026-13", tokens: 100, messages: 1, activeDays: 1)
        )
        let card = ReportCardView(data: yearReport, generatedAt: Date())

        let padded = card.paddedChart
        XCTAssertEqual(padded.count, 12)
        XCTAssertEqual(padded.first?.date, "2026-01")
        XCTAssertEqual(padded.last?.date, "2026-12")
        XCTAssertFalse(padded.contains { $0.date == "2026-13" })
        XCTAssertEqual(card.prevLabel, "vs 2026-13")
        XCTAssertNotNil(card.peakLabel)
        XCTAssertTrue(card.peakLabel?.contains("2026-13") == true)
    }
}

final class ReportExporterPeriodWindowTests: XCTestCase {
    private func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }

    func testPeriodWindowValidAndLeapYearKeys() throws {
        let calendar = utcCalendar()

        let april = try XCTUnwrap(ReportExporter.periodWindow(forReportKey: "2026-04", calendar: calendar))
        XCTAssertEqual(april.period, .month)
        XCTAssertEqual(april.granularity, .daily)
        XCTAssertEqual(april.startKey, "2026-04-01")
        XCTAssertEqual(april.endKey, "2026-04-30")
        XCTAssertEqual(april.spanDays, 30)
        XCTAssertEqual(april.activeDays, 0)
        XCTAssertEqual(april.calendarStartDate, calendar.date(from: DateComponents(year: 2026, month: 4, day: 1)))
        XCTAssertEqual(april.calendarEndDate, calendar.date(from: DateComponents(year: 2026, month: 4, day: 30)))

        let leapFeb = try XCTUnwrap(ReportExporter.periodWindow(forReportKey: "2024-02", calendar: calendar))
        XCTAssertEqual(leapFeb.startKey, "2024-02-01")
        XCTAssertEqual(leapFeb.endKey, "2024-02-29")
        XCTAssertEqual(leapFeb.spanDays, 29)

        let commonFeb = try XCTUnwrap(ReportExporter.periodWindow(forReportKey: "2025-02", calendar: calendar))
        XCTAssertEqual(commonFeb.startKey, "2025-02-01")
        XCTAssertEqual(commonFeb.endKey, "2025-02-28")
        XCTAssertEqual(commonFeb.spanDays, 28)

        let leapYear = try XCTUnwrap(ReportExporter.periodWindow(forReportKey: "2024", calendar: calendar))
        XCTAssertEqual(leapYear.period, .year)
        XCTAssertEqual(leapYear.startKey, "2024-01-01")
        XCTAssertEqual(leapYear.endKey, "2024-12-31")
        XCTAssertEqual(leapYear.spanDays, 366)

        let commonYear = try XCTUnwrap(ReportExporter.periodWindow(forReportKey: "2025", calendar: calendar))
        XCTAssertEqual(commonYear.period, .year)
        XCTAssertEqual(commonYear.startKey, "2025-01-01")
        XCTAssertEqual(commonYear.endKey, "2025-12-31")
        XCTAssertEqual(commonYear.spanDays, 365)
    }

    func testPeriodWindowInvalidKeys() {
        let calendar = utcCalendar()
        for invalidKey in ["", "abc", "2026-ab", "2026-04-01", "-", "2026-"] {
            XCTAssertNil(
                ReportExporter.periodWindow(forReportKey: invalidKey, calendar: calendar),
                "Expected nil for key '\(invalidKey)'"
            )
        }
    }
}
