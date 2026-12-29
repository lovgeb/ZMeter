import Foundation
import XCTest
@testable import ZMeter
import ZMeterCore
import ZMeterShared

final class LocalizationAndFormattingTests: XCTestCase {
    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }

    func testDynamicLanguageResolutionRespectsEnvOverrideAndPreferredLanguages() {
        XCTAssertTrue(AppLanguage.prefersChinese(environment: ["ZMETER_LANG": "zh"], preferredLanguages: ["en-US"]))
        XCTAssertTrue(
            AppLanguage.prefersChinese(environment: ["ZMETER_LANG": "zh-Hans"], preferredLanguages: ["en-US"])
        )
        XCTAssertFalse(
            AppLanguage.prefersChinese(environment: ["ZMETER_LANG": "en"], preferredLanguages: ["zh-Hans-CN"])
        )
        XCTAssertFalse(
            AppLanguage.prefersChinese(environment: ["ZMETER_LANG": "EN-US"], preferredLanguages: ["zh-Hans-CN"])
        )
        XCTAssertTrue(AppLanguage.prefersChinese(environment: [:], preferredLanguages: ["zh-Hans-CN", "en-US"]))
        XCTAssertFalse(AppLanguage.prefersChinese(environment: ["ZMETER_LANG": "   "], preferredLanguages: ["en-US"]))
        XCTAssertFalse(AppLanguage.prefersChinese(environment: [:], preferredLanguages: []))
    }

    func testWidgetStringsLocalizedInEnglishAndChineseWithoutMobileTapCopy() {
        let widgetKeys = [
            "Monitor AI coding agent quotas and today's token usage at a glance.",
            "Wk",
            "No quota",
            "today",
            "No active quota providers",
            "Today",
            "Week",
            "Refresh ZMeter",
            "Open ZMeter",
            "Open ZMeter to sync quotas"
        ]

        for key in widgetKeys {
            let english = L(key, chinese: false)
            let chinese = L(key, chinese: true)
            XCTAssertFalse(english.isEmpty)
            XCTAssertFalse(chinese.isEmpty)
            XCTAssertNotEqual(english, chinese)
            XCTAssertFalse(english.contains("Tap"))
            XCTAssertFalse(chinese.contains("Tap"))
        }

        let calendar = utcCalendar
        let now = makeUTCDate(year: 2026, month: 5, day: 15, hour: 9, minute: 0)
        let reset = makeUTCDate(year: 2026, month: 5, day: 15, hour: 14, minute: 30)

        let englishLabel = WidgetResetFormatter.resetsLabel(
            for: reset, now: now, calendar: calendar, locale: Locale(identifier: "en_GB"), chinese: false
        )
        let chineseLabel = WidgetResetFormatter.resetsLabel(
            for: reset, now: now, calendar: calendar, locale: Locale(identifier: "zh_Hans_CN"), chinese: true
        )
        XCTAssertEqual(englishLabel, "Resets 14:30")
        XCTAssertTrue(chineseLabel.hasSuffix("重置"))
        XCTAssertFalse(chineseLabel.contains("Resets"))
    }

    func testStaleAgeLabelUsesNativeChineseAndEnglishUnits() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        XCTAssertEqual(
            QuotaHealthState.staleAgeLabel(since: now.addingTimeInterval(-30), now: now, chinese: true),
            "刚刚"
        )
        XCTAssertEqual(
            QuotaHealthState.staleAgeLabel(since: now.addingTimeInterval(-30), now: now, chinese: false),
            "just now"
        )
        XCTAssertEqual(
            QuotaHealthState.staleAgeLabel(since: now.addingTimeInterval(-5 * 60), now: now, chinese: true),
            "5 分钟前"
        )
        XCTAssertEqual(
            QuotaHealthState.staleAgeLabel(since: now.addingTimeInterval(-5 * 60), now: now, chinese: false),
            "5m ago"
        )
        XCTAssertEqual(
            QuotaHealthState.staleAgeLabel(since: now.addingTimeInterval(-2 * 3600), now: now, chinese: true),
            "2 小时前"
        )
        XCTAssertEqual(
            QuotaHealthState.staleAgeLabel(since: now.addingTimeInterval(-2 * 3600), now: now, chinese: false),
            "2h ago"
        )
        XCTAssertEqual(
            QuotaHealthState.staleAgeLabel(since: now.addingTimeInterval(-24 * 3600), now: now, chinese: true),
            "1 天前"
        )
        XCTAssertEqual(
            QuotaHealthState.staleAgeLabel(since: now.addingTimeInterval(-24 * 3600), now: now, chinese: false),
            "1d ago"
        )
    }

    func testQuotaSourcesAndNoticesHideRawBackendIDsWhilePreservingRawValues() {
        XCTAssertEqual(QuotaSource.tokscale.rawValue, "tokscale")
        XCTAssertEqual(QuotaSource.omp.rawValue, "omp")
        XCTAssertEqual(QuotaSource.agy.rawValue, "agy")

        let rawIDs = ["tokscale", "omp", "agy"]
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        for source in [QuotaSource.tokscale, .omp, .agy] {
            for chinese in [false, true] {
                let name = source.displayName(chinese: chinese)
                let summary = SourceHealth.failed(
                    source: source,
                    error: TokscaleError.timedOut(tool: source.rawValue, seconds: 10),
                    at: now
                ).summaryText(chinese: chinese)

                for rawID in rawIDs {
                    XCTAssertFalse(name.lowercased().contains(rawID))
                    XCTAssertFalse(summary.lowercased().contains(rawID))
                }
            }
        }

        XCTAssertEqual(
            PortablePreferencesError.emptyInput.localizedDescription(chinese: false),
            "Preferences file is empty."
        )
        XCTAssertEqual(
            PortablePreferencesError.emptyInput.localizedDescription(chinese: true),
            "偏好设置文件为空。"
        )
    }

    func testSharedDateFormatterSameDayTimesRespectLocales() {
        let calendar = utcCalendar
        let now = makeUTCDate(year: 2026, month: 5, day: 15, hour: 9, minute: 0)
        let sameDay = makeUTCDate(year: 2026, month: 5, day: 15, hour: 14, minute: 30)

        let enUS = Locale(identifier: "en_US")
        let enGB = Locale(identifier: "en_GB")
        let zhCN = Locale(identifier: "zh_Hans_CN")

        let sameDayUS = SharedDateFormatter.shortResetStamp(
            for: sameDay, now: now, calendar: calendar, locale: enUS, chinese: false
        )
        let sameDayGB = SharedDateFormatter.shortResetStamp(
            for: sameDay, now: now, calendar: calendar, locale: enGB, chinese: false
        )
        let sameDayZH = SharedDateFormatter.shortResetStamp(
            for: sameDay, now: now, calendar: calendar, locale: zhCN, chinese: true
        )

        XCTAssertEqual(sameDayUS, expectedTemplateFormat(sameDay, template: "jm", locale: enUS))
        XCTAssertEqual(sameDayGB, expectedTemplateFormat(sameDay, template: "jm", locale: enGB))
        XCTAssertEqual(sameDayZH, expectedTemplateFormat(sameDay, template: "jm", locale: zhCN))
        XCTAssertTrue(sameDayUS.contains("2:30"))
        XCTAssertEqual(sameDayGB, "14:30")
        XCTAssertNotEqual(sameDayUS, sameDayGB)
    }

    func testSharedDateFormatterFutureDatesAndExportsRespectLocales() {
        let calendar = utcCalendar
        let now = makeUTCDate(year: 2026, month: 5, day: 15, hour: 9, minute: 0)
        let futureDay = makeUTCDate(year: 2026, month: 5, day: 18, hour: 14, minute: 30)

        let enUS = Locale(identifier: "en_US")
        let enGB = Locale(identifier: "en_GB")
        let zhCN = Locale(identifier: "zh_Hans_CN")

        let futureUS = SharedDateFormatter.shortResetStamp(
            for: futureDay, now: now, calendar: calendar, locale: enUS, chinese: false
        )
        let futureGB = SharedDateFormatter.shortResetStamp(
            for: futureDay, now: now, calendar: calendar, locale: enGB, chinese: false
        )
        let futureZH = SharedDateFormatter.shortResetStamp(
            for: futureDay, now: now, calendar: calendar, locale: zhCN, chinese: true
        )

        XCTAssertEqual(futureUS, expectedTemplateFormat(futureDay, template: "MMMd", locale: enUS))
        XCTAssertEqual(futureGB, expectedTemplateFormat(futureDay, template: "MMMd", locale: enGB))
        XCTAssertEqual(futureZH, expectedTemplateFormat(futureDay, template: "MMMd", locale: zhCN))
        XCTAssertTrue(futureZH.contains("月"))
        XCTAssertNotEqual(futureUS, futureGB)
        XCTAssertNotEqual(futureUS, futureZH)

        XCTAssertEqual(
            WidgetResetFormatter.shortStamp(for: futureDay, now: now, calendar: calendar, locale: enGB, chinese: false),
            futureGB
        )
        XCTAssertEqual(
            ExportCardStyle.formattedStamp(from: futureDay, calendar: calendar, locale: zhCN, chinese: true),
            expectedTemplateFormat(futureDay, template: "yMMMdjm", locale: zhCN)
        )
    }

    func testChineseGlossaryDoesNotMixAgentAndZhiNengTi() {
        let zhTranslations = LocalizationCatalog.chineseTranslations
        XCTAssertTrue(zhTranslations.values.contains { $0.contains("Agent") })
        XCTAssertFalse(zhTranslations.values.contains { $0.contains("智能体") })
    }

    func testResetTimeDisplayStyleFormattingAcrossLocalesAndRanges() {
        let calendar = utcCalendar
        let now = makeUTCDate(year: 2026, month: 5, day: 15, hour: 9, minute: 0) // Friday
        let sameDay = makeUTCDate(year: 2026, month: 5, day: 15, hour: 13, minute: 20) // +4h20m
        let tomorrow = makeUTCDate(year: 2026, month: 5, day: 16, hour: 14, minute: 30) // +1d
        let threeDays = makeUTCDate(year: 2026, month: 5, day: 18, hour: 11, minute: 0) // Monday (+3d2h)
        let eightDays = makeUTCDate(year: 2026, month: 5, day: 23, hour: 10, minute: 0) // +8d1h
        let elapsed = makeUTCDate(year: 2026, month: 5, day: 15, hour: 8, minute: 30)

        let enGB = Locale(identifier: "en_GB")
        let zhCN = Locale(identifier: "zh_Hans_CN")

        // Localized titles
        XCTAssertEqual(ResetTimeDisplayStyle.countdown.displayTitle(chinese: false), "Countdown")
        XCTAssertEqual(ResetTimeDisplayStyle.clockTime.displayTitle(chinese: false), "Clock")
        XCTAssertEqual(ResetTimeDisplayStyle.countdownAndClock.displayTitle(chinese: false), "Both")
        XCTAssertEqual(ResetTimeDisplayStyle.countdown.displayTitle(chinese: true), "倒计时")
        XCTAssertEqual(ResetTimeDisplayStyle.clockTime.displayTitle(chinese: true), "时间点")
        XCTAssertEqual(ResetTimeDisplayStyle.countdownAndClock.displayTitle(chinese: true), "两者")

        // Weekday clock stamp for 2-6 days away vs same-day / 1-day / >=7-day
        XCTAssertEqual(
            SharedDateFormatter.resetClockStamp(
                for: sameDay, now: now, calendar: calendar, locale: enGB, chinese: false
            ),
            expectedTemplateFormat(sameDay, template: "jm", locale: enGB)
        )
        XCTAssertEqual(
            SharedDateFormatter.resetClockStamp(
                for: tomorrow, now: now, detailed: false, calendar: calendar, locale: enGB, chinese: false
            ),
            expectedTemplateFormat(tomorrow, template: "MMMd", locale: enGB)
        )
        XCTAssertEqual(
            SharedDateFormatter.resetClockStamp(
                for: tomorrow, now: now, detailed: true, calendar: calendar, locale: enGB, chinese: false
            ),
            expectedTemplateFormat(tomorrow, template: "Mdjm", locale: enGB)
        )
        let expectedWeekdayGB = expectedTemplateFormat(threeDays, template: "Ejm", locale: enGB)
        let expectedWeekdayZH = expectedTemplateFormat(threeDays, template: "Ejm", locale: zhCN)
        XCTAssertEqual(
            SharedDateFormatter.resetClockStamp(
                for: threeDays, now: now, detailed: true, calendar: calendar, locale: enGB, chinese: false
            ),
            expectedWeekdayGB
        )
        XCTAssertEqual(
            SharedDateFormatter.resetClockStamp(
                for: threeDays, now: now, detailed: true, calendar: calendar, locale: zhCN, chinese: true
            ),
            expectedWeekdayZH
        )
        XCTAssertEqual(
            SharedDateFormatter.resetClockStamp(
                for: eightDays, now: now, detailed: true, calendar: calendar, locale: enGB, chinese: false
            ),
            expectedTemplateFormat(eightDays, template: "Mdjm", locale: enGB)
        )

        // Compact reset text across styles and edge cases
        XCTAssertEqual(
            SharedDateFormatter.compactResetText(
                for: sameDay, style: .countdown, now: now, calendar: calendar, locale: enGB, chinese: false
            ),
            "4h20m"
        )
        XCTAssertEqual(
            SharedDateFormatter.compactResetText(
                for: sameDay, style: .clockTime, now: now, calendar: calendar, locale: enGB, chinese: false
            ),
            "13:20"
        )
        XCTAssertEqual(
            SharedDateFormatter.compactResetText(
                for: sameDay, style: .countdownAndClock, now: now, calendar: calendar, locale: enGB, chinese: false
            ),
            "4h20m (13:20)"
        )
        XCTAssertEqual(
            SharedDateFormatter.compactResetText(
                for: elapsed, style: .countdown, now: now, calendar: calendar, locale: enGB, chinese: false
            ),
            "0m"
        )
        XCTAssertEqual(
            SharedDateFormatter.compactResetText(
                for: elapsed, style: .countdownAndClock, now: now, calendar: calendar, locale: enGB, chinese: false
            ),
            "0m"
        )
        XCTAssertNil(
            SharedDateFormatter.compactResetText(
                for: nil, style: .countdown, now: now, calendar: calendar, locale: enGB, chinese: false
            )
        )
        XCTAssertNil(
            SharedDateFormatter.compactResetText(
                for: Date(timeIntervalSince1970: .nan),
                style: .clockTime,
                now: now,
                calendar: calendar,
                locale: enGB,
                chinese: false
            )
        )

        // Widget resetsLabel across all 3 styles in English and Chinese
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
}
