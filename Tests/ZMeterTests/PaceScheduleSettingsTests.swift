import Foundation
import XCTest
@testable import ZMeter
import ZMeterCore
import ZMeterShared

final class PaceScheduleSettingsTests: XCTestCase {
    private func makeCalendar(identifier: String = "America/New_York") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: identifier) ?? TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }

    func testMakePreviewReflectsScopeAndLocaleChanges() {
        let cal = makeCalendar()
        let weeklySchedule = QuotaPaceSchedule(
            isEnabled: true,
            activeWeekdays: [3, 4, 5, 6, 7],
            startMinutes: 18 * 60,
            endMinutes: 22 * 60,
            scope: .weeklyOnly
        )
        let allWindowsSchedule = QuotaPaceSchedule(
            isEnabled: true,
            activeWeekdays: [3, 4, 5, 6, 7],
            startMinutes: 18 * 60,
            endMinutes: 22 * 60,
            scope: .allWindows
        )

        let weeklyEn = PaceScheduleSettingsSection.makePreview(schedule: weeklySchedule, calendar: cal, chinese: false)
        XCTAssertEqual(weeklyEn.exampleLabel, "Example")
        XCTAssertEqual(weeklyEn.scopeLabel, "Weekly quota")
        XCTAssertEqual(weeklyEn.tier, .onTrack)
        XCTAssertEqual(weeklyEn.detailText, "Tue 22:00 · 20% used · 20% work time elapsed")

        let allEn = PaceScheduleSettingsSection.makePreview(schedule: allWindowsSchedule, calendar: cal, chinese: false)
        XCTAssertEqual(allEn.exampleLabel, "Example")
        XCTAssertEqual(allEn.scopeLabel, "All windows")

        let weeklyZh = PaceScheduleSettingsSection.makePreview(schedule: weeklySchedule, calendar: cal, chinese: true)
        XCTAssertEqual(weeklyZh.exampleLabel, "示例")
        XCTAssertEqual(weeklyZh.scopeLabel, "周配额")
        XCTAssertEqual(weeklyZh.tier, .onTrack)
        XCTAssertEqual(weeklyZh.detailText, "周二 22:00 · 已用 20% · 工作时间已过 20%")

        let allZh = PaceScheduleSettingsSection.makePreview(schedule: allWindowsSchedule, calendar: cal, chinese: true)
        XCTAssertEqual(allZh.exampleLabel, "示例")
        XCTAssertEqual(allZh.scopeLabel, "全部窗口")
    }

    func testMakePreviewHandlesSundayMidnightEndBoundary() {
        let cal = makeCalendar()
        let sundayLate = QuotaPaceSchedule(
            isEnabled: true,
            activeWeekdays: [1],
            startMinutes: 18 * 60,
            endMinutes: QuotaPaceSchedule.minutesPerDay,
            scope: .weeklyOnly
        )

        let previewEn = PaceScheduleSettingsSection.makePreview(schedule: sundayLate, calendar: cal, chinese: false)
        XCTAssertEqual(previewEn.tier, .roomToSpare)
        XCTAssertEqual(previewEn.detailText, "Sun 24:00 · 20% used · 100% work time elapsed")

        let previewZh = PaceScheduleSettingsSection.makePreview(schedule: sundayLate, calendar: cal, chinese: true)
        XCTAssertEqual(previewZh.tier, .roomToSpare)
        XCTAssertEqual(previewZh.detailText, "周日 24:00 · 已用 20% · 工作时间已过 100%")
    }

    func testHeaderAccessoryDisplaysOffWhenDisabledAndWeeklyHoursWhenEnabled() {
        var schedule = QuotaPaceSchedule.nineToFive
        schedule.isEnabled = false
        XCTAssertEqual(PaceScheduleSettingsSection.headerAccessoryText(for: schedule, chinese: false), "Off")
        XCTAssertEqual(PaceScheduleSettingsSection.headerAccessoryText(for: schedule, chinese: true), "已关闭")

        schedule.isEnabled = true
        XCTAssertEqual(PaceScheduleSettingsSection.headerAccessoryText(for: schedule, chinese: false), "40h / week")
        XCTAssertEqual(PaceScheduleSettingsSection.headerAccessoryText(for: schedule, chinese: true), "40h / 周")
    }

    func testPresetTitlesUseLocalizedCompactSummary() {
        XCTAssertEqual(
            PaceScheduleSettingsSection.presetTitle(for: .nineToFive, chinese: false),
            "Mon–Fri 09:00–17:00"
        )
        XCTAssertEqual(
            PaceScheduleSettingsSection.presetTitle(for: .eightToFourThirty, chinese: false),
            "Mon–Fri 08:00–16:30"
        )
        XCTAssertEqual(
            PaceScheduleSettingsSection.presetTitle(for: .nineToFive, chinese: true),
            "周一至周五 09:00–17:00"
        )
        XCTAssertEqual(
            PaceScheduleSettingsSection.presetTitle(for: .eightToFourThirty, chinese: true),
            "周一至周五 08:00–16:30"
        )
    }

    func testLastActiveWeekdayHintIsLocalized() {
        XCTAssertEqual(
            PaceScheduleSettingsSection.lastActiveWeekdayHint(chinese: false),
            "At least one work day is required."
        )
        XCTAssertEqual(
            PaceScheduleSettingsSection.lastActiveWeekdayHint(chinese: true),
            "至少需要保留一个工作日。"
        )
    }
}
