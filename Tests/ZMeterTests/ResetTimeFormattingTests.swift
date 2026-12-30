import Foundation
import XCTest
import ZMeterCore
import ZMeterShared

final class ResetTimeFormattingTests: XCTestCase {
    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }

    private func makeUTCDate(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> Date {
        let calendar = utcCalendar
        let components = DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        )
        return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private func expectedTemplateFormat(_ date: Date, template: String, locale: Locale) -> String {
        let calendar = utcCalendar
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateFormat = DateFormatter.dateFormat(fromTemplate: template, options: 0, locale: locale) ?? template
        return formatter.string(from: date)
    }

    func testResetTimeDisplayStyleLocalizedTitles() {
        XCTAssertEqual(ResetTimeDisplayStyle.countdown.displayTitle(chinese: false), "Countdown")
        XCTAssertEqual(ResetTimeDisplayStyle.clockTime.displayTitle(chinese: false), "Clock")
        XCTAssertEqual(ResetTimeDisplayStyle.countdownAndClock.displayTitle(chinese: false), "Both")
        XCTAssertEqual(ResetTimeDisplayStyle.countdown.displayTitle(chinese: true), "倒计时")
        XCTAssertEqual(ResetTimeDisplayStyle.clockTime.displayTitle(chinese: true), "时间点")
        XCTAssertEqual(ResetTimeDisplayStyle.countdownAndClock.displayTitle(chinese: true), "两者")
    }

    func testResetClockStampAcrossDayRangesAndLocales() {
        let calendar = utcCalendar
        let now = makeUTCDate(year: 2026, month: 5, day: 15, hour: 9, minute: 0)
        let sameDay = makeUTCDate(year: 2026, month: 5, day: 15, hour: 13, minute: 20)
        let tomorrow = makeUTCDate(year: 2026, month: 5, day: 16, hour: 14, minute: 30)
        let threeDays = makeUTCDate(year: 2026, month: 5, day: 18, hour: 11, minute: 0)
        let eightDays = makeUTCDate(year: 2026, month: 5, day: 23, hour: 10, minute: 0)
        let enGB = Locale(identifier: "en_GB")
        let zhCN = Locale(identifier: "zh_Hans_CN")

        func stamp(_ date: Date, detailed: Bool = false, locale: Locale = enGB, chinese: Bool = false) -> String {
            SharedDateFormatter.resetClockStamp(
                for: date, now: now, detailed: detailed, calendar: calendar, locale: locale, chinese: chinese
            )
        }

        XCTAssertEqual(stamp(sameDay), expectedTemplateFormat(sameDay, template: "jm", locale: enGB))
        XCTAssertEqual(
            stamp(tomorrow, detailed: false),
            expectedTemplateFormat(tomorrow, template: "Ejm", locale: enGB)
        )
        XCTAssertEqual(stamp(tomorrow, detailed: true), expectedTemplateFormat(tomorrow, template: "Ejm", locale: enGB))
        XCTAssertEqual(
            stamp(tomorrow, detailed: false, locale: zhCN, chinese: true),
            expectedTemplateFormat(tomorrow, template: "Ejm", locale: zhCN)
        )
        XCTAssertEqual(
            stamp(threeDays, detailed: true),
            expectedTemplateFormat(threeDays, template: "Ejm", locale: enGB)
        )
        XCTAssertEqual(
            stamp(threeDays, detailed: true, locale: zhCN, chinese: true),
            expectedTemplateFormat(threeDays, template: "Ejm", locale: zhCN)
        )
        XCTAssertEqual(
            stamp(eightDays, detailed: false),
            expectedTemplateFormat(eightDays, template: "MMMd", locale: enGB)
        )
        XCTAssertEqual(
            stamp(eightDays, detailed: true),
            expectedTemplateFormat(eightDays, template: "Mdjm", locale: enGB)
        )
    }

    func testCompactResetTextStylesAndEdgeCases() {
        let calendar = utcCalendar
        let now = makeUTCDate(year: 2026, month: 5, day: 15, hour: 9, minute: 0)
        let sameDay = makeUTCDate(year: 2026, month: 5, day: 15, hour: 13, minute: 20)
        let elapsed = makeUTCDate(year: 2026, month: 5, day: 15, hour: 8, minute: 30)
        let enGB = Locale(identifier: "en_GB")

        func compact(_ date: Date?, _ style: ResetTimeDisplayStyle) -> String? {
            SharedDateFormatter.compactResetText(
                for: date, style: style, now: now, calendar: calendar, locale: enGB, chinese: false
            )
        }

        XCTAssertEqual(compact(sameDay, .countdown), "4h20m")
        XCTAssertEqual(compact(sameDay, .clockTime), "13:20")
        XCTAssertEqual(compact(sameDay, .countdownAndClock), "4h20m (13:20)")
        let tomorrow = makeUTCDate(year: 2026, month: 5, day: 16, hour: 2, minute: 15)
        let expectedTomorrow = expectedTemplateFormat(tomorrow, template: "Ejm", locale: enGB)
        XCTAssertEqual(compact(tomorrow, .clockTime), expectedTomorrow)
        XCTAssertEqual(compact(tomorrow, .countdownAndClock), "17h15m (\(expectedTomorrow))")
        XCTAssertEqual(compact(elapsed, .countdown), "0m")
        XCTAssertEqual(compact(elapsed, .countdownAndClock), "0m")
        XCTAssertNil(compact(nil, .countdown))
        XCTAssertNil(compact(Date(timeIntervalSince1970: .nan), .clockTime))
    }

    func testWidgetResetsLabelAcrossStylesAndLocales() {
        let calendar = utcCalendar
        let now = makeUTCDate(year: 2026, month: 5, day: 15, hour: 9, minute: 0)
        let sameDay = makeUTCDate(year: 2026, month: 5, day: 15, hour: 13, minute: 20)
        let threeDays = makeUTCDate(year: 2026, month: 5, day: 18, hour: 11, minute: 0)
        let enGB = Locale(identifier: "en_GB")
        let zhCN = Locale(identifier: "zh_Hans_CN")
        let expectedWeekdayGB = expectedTemplateFormat(threeDays, template: "Ejm", locale: enGB)
        let expectedWeekdayZH = expectedTemplateFormat(threeDays, template: "Ejm", locale: zhCN)

        XCTAssertEqual(
            WidgetResetFormatter.resetsLabel(
                for: sameDay, now: now, calendar: calendar, locale: enGB, chinese: false, style: .countdown
            ),
            "Resets in 4h20m"
        )
        XCTAssertEqual(
            WidgetResetFormatter.resetsLabel(
                for: sameDay, now: now, calendar: calendar, locale: enGB, chinese: false, style: .clockTime
            ),
            "Resets 13:20"
        )
        XCTAssertEqual(
            WidgetResetFormatter.resetsLabel(
                for: sameDay, now: now, calendar: calendar, locale: enGB, chinese: false, style: .countdownAndClock
            ),
            "Resets in 4h20m (13:20)"
        )
        XCTAssertEqual(
            WidgetResetFormatter.resetsLabel(
                for: threeDays, now: now, calendar: calendar, locale: enGB, chinese: false, style: .countdownAndClock
            ),
            "Resets in 3d2h (\(expectedWeekdayGB))"
        )
        XCTAssertEqual(
            WidgetResetFormatter.resetsLabel(
                for: sameDay, now: now, calendar: calendar, locale: zhCN, chinese: true, style: .countdown
            ),
            "4h20m 后重置"
        )
        XCTAssertEqual(
            WidgetResetFormatter.resetsLabel(
                for: threeDays, now: now, calendar: calendar, locale: zhCN, chinese: true, style: .countdownAndClock
            ),
            "3d2h 后重置 (\(expectedWeekdayZH))"
        )
    }

    func testWidgetResetsLabelIncludesClockTimeForNextDayResets() {
        let calendar = utcCalendar
        let now = makeUTCDate(year: 2026, month: 5, day: 15, hour: 22, minute: 0)
        let tomorrow = makeUTCDate(year: 2026, month: 5, day: 16, hour: 2, minute: 15)
        let enGB = Locale(identifier: "en_GB")
        let zhCN = Locale(identifier: "zh_Hans_CN")
        let expectedTomorrowGB = expectedTemplateFormat(tomorrow, template: "Ejm", locale: enGB)
        let expectedTomorrowZH = expectedTemplateFormat(tomorrow, template: "Ejm", locale: zhCN)

        XCTAssertEqual(
            WidgetResetFormatter.resetsLabel(
                for: tomorrow, now: now, calendar: calendar, locale: enGB, chinese: false, style: .clockTime
            ),
            "Resets \(expectedTomorrowGB)"
        )
        XCTAssertEqual(
            WidgetResetFormatter.resetsLabel(
                for: tomorrow, now: now, calendar: calendar, locale: enGB, chinese: false, style: .countdownAndClock
            ),
            "Resets in 4h15m (\(expectedTomorrowGB))"
        )
        XCTAssertEqual(
            WidgetResetFormatter.resetsLabel(
                for: tomorrow, now: now, calendar: calendar, locale: zhCN, chinese: true, style: .clockTime
            ),
            "\(expectedTomorrowZH) 重置"
        )
        XCTAssertEqual(
            WidgetResetFormatter.resetsLabel(
                for: tomorrow, now: now, calendar: calendar, locale: zhCN, chinese: true, style: .countdownAndClock
            ),
            "4h15m 后重置 (\(expectedTomorrowZH))"
        )
    }
}
