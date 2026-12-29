import Foundation
import XCTest
@testable import ZMeter
import ZMeterCore
import ZMeterShared

final class QuotaPaceScheduleTests: XCTestCase {
    private func makeCalendar(identifier: String = "America/New_York") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: identifier) ?? TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }

    private func makeDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int = 0,
        calendar: Calendar
    ) throws -> Date {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        return try XCTUnwrap(calendar.date(from: comps))
    }

    func testMonFriNineToFiveMondayEveningIsOnTrack() throws {
        let cal = makeCalendar()
        let start = try makeDate(year: 2026, month: 6, day: 1, hour: 0, calendar: cal) // Monday
        let resetsAt = try makeDate(year: 2026, month: 6, day: 8, hour: 0, calendar: cal) // Next Monday
        let monday17 = try makeDate(year: 2026, month: 6, day: 1, hour: 17, calendar: cal)
        let window = QuotaPaceWindow(
            remainingPercent: 80,
            resetsAt: resetsAt,
            windowDuration: resetsAt.timeIntervalSince(start)
        )

        let wallClock = try XCTUnwrap(QuotaPaceCalculator.evaluate(window: window, now: monday17, calendar: cal))
        XCTAssertEqual(wallClock.tier, .runningHot)
        XCTAssertFalse(wallClock.usesWorkSchedule)

        let scheduled = try XCTUnwrap(
            QuotaPaceCalculator.evaluate(
                window: window,
                now: monday17,
                schedule: .nineToFive,
                calendar: cal
            )
        )
        XCTAssertTrue(scheduled.usesWorkSchedule)
        XCTAssertTrue(scheduled.isOutsideWorkingHours)
        XCTAssertEqual(scheduled.elapsedFraction, 0.20, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(scheduled.paceRatio), 1.00, accuracy: 1e-6)
        XCTAssertEqual(scheduled.tier, .onTrack)
        XCTAssertTrue(scheduled.lastsUntilReset)
        XCTAssertNil(scheduled.shortfallBeforeReset)
    }

    func testSpringForwardDSTTransitionPreservesLocalWorkHours() throws {
        let cal = makeCalendar(identifier: "America/New_York")
        // Sunday 2026-03-08 is US Spring Forward (02:00 -> 03:00).
        let sunStart = try makeDate(year: 2026, month: 3, day: 8, hour: 0, calendar: cal)
        let sunEnd = try makeDate(year: 2026, month: 3, day: 9, hour: 0, calendar: cal)
        let earlySundaySchedule = QuotaPaceSchedule(
            isEnabled: true,
            activeWeekdays: [1],
            startMinutes: 1 * 60,
            endMinutes: 5 * 60,
            scope: .allWindows
        )
        let springSeconds = QuotaPaceScheduleMath.workingSeconds(
            from: sunStart,
            to: sunEnd,
            schedule: earlySundaySchedule,
            calendar: cal
        )
        XCTAssertEqual(springSeconds, 3 * 3600, accuracy: 1)

        // Regular Mon-Fri 09:00-17:00 across spring-forward week stays exactly 40h.
        let weekStart = try makeDate(year: 2026, month: 3, day: 7, hour: 0, calendar: cal)
        let weekEnd = try makeDate(year: 2026, month: 3, day: 14, hour: 0, calendar: cal)
        let weekSeconds = QuotaPaceScheduleMath.workingSeconds(
            from: weekStart,
            to: weekEnd,
            schedule: .nineToFive,
            calendar: cal
        )
        XCTAssertEqual(weekSeconds, 40 * 3600, accuracy: 1)
    }

    func testFallBackDSTTransitionPreservesLocalWorkHours() throws {
        let cal = makeCalendar(identifier: "America/New_York")
        // Sunday 2026-11-01 is US Fall Back (02:00 -> 01:00).
        let sunStart = try makeDate(year: 2026, month: 11, day: 1, hour: 0, calendar: cal)
        let sunEnd = try makeDate(year: 2026, month: 11, day: 2, hour: 0, calendar: cal)
        let earlySundaySchedule = QuotaPaceSchedule(
            isEnabled: true,
            activeWeekdays: [1],
            startMinutes: 1 * 60,
            endMinutes: 5 * 60,
            scope: .allWindows
        )
        let fallSeconds = QuotaPaceScheduleMath.workingSeconds(
            from: sunStart,
            to: sunEnd,
            schedule: earlySundaySchedule,
            calendar: cal
        )
        XCTAssertEqual(fallSeconds, 5 * 3600, accuracy: 1)

        // Regular Mon-Fri 09:00-17:00 across fall-back week stays exactly 40h.
        let weekStart = try makeDate(year: 2026, month: 10, day: 31, hour: 0, calendar: cal)
        let weekEnd = try makeDate(year: 2026, month: 11, day: 7, hour: 0, calendar: cal)
        let weekSeconds = QuotaPaceScheduleMath.workingSeconds(
            from: weekStart,
            to: weekEnd,
            schedule: .nineToFive,
            calendar: cal
        )
        XCTAssertEqual(weekSeconds, 40 * 3600, accuracy: 1)
    }

    func testWeekendOffHoursMapsDepletionIntoNextWorkShift() throws {
        let cal = makeCalendar()
        // Window: Thu Jun 4 09:00 -> Thu Jun 11 09:00 (40h work total).
        // By Sat Jun 6 10:00 (off-hours), Thu (8h) + Fri (8h) = 16h elapsed (40% of 40h).
        // Suppose 80% used (20% remaining) -> burn rate = 20% per 4h -> 4h work left.
        // Remaining 4h maps to Mon Jun 8 09:00 + 4h = Mon Jun 8 13:00!
        let start = try makeDate(year: 2026, month: 6, day: 4, hour: 9, calendar: cal)
        let resetsAt = try makeDate(year: 2026, month: 6, day: 11, hour: 9, calendar: cal)
        let saturday10 = try makeDate(year: 2026, month: 6, day: 6, hour: 10, calendar: cal)
        let expectedDepletion = try makeDate(year: 2026, month: 6, day: 8, hour: 13, calendar: cal)

        let result = try XCTUnwrap(
            QuotaPaceCalculator.evaluate(
                window: QuotaPaceWindow(
                    remainingPercent: 20,
                    resetsAt: resetsAt,
                    windowDuration: resetsAt.timeIntervalSince(start)
                ),
                now: saturday10,
                schedule: .nineToFive,
                calendar: cal
            )
        )
        XCTAssertTrue(result.usesWorkSchedule)
        XCTAssertTrue(result.isOutsideWorkingHours)
        XCTAssertEqual(result.tier, .runningHot)
        XCTAssertEqual(result.elapsedFraction, 0.40, accuracy: 1e-6)
        let depletionDate = try XCTUnwrap(result.projectedDepletionDate)
        XCTAssertEqual(depletionDate.timeIntervalSince(expectedDepletion), 0, accuracy: 1)
        XCTAssertFalse(result.lastsUntilReset)
    }

    func testZeroOverlapFallsBackToWallClockAndScopeFiltering() throws {
        let cal = makeCalendar()
        // 5-hour session window on Saturday 10:00 -> 15:00 with Mon-Fri schedule (0 work overlap).
        let sat12 = try makeDate(year: 2026, month: 6, day: 6, hour: 12, calendar: cal)
        let sat15 = try makeDate(year: 2026, month: 6, day: 6, hour: 15, calendar: cal)
        var allWindowsSchedule = QuotaPaceSchedule.nineToFive
        allWindowsSchedule.scope = .allWindows

        let fallback = try XCTUnwrap(
            QuotaPaceCalculator.evaluate(
                window: QuotaPaceWindow(
                    remainingPercent: 60,
                    resetsAt: sat15,
                    windowDuration: QuotaWindowDuration.session
                ),
                now: sat12,
                schedule: allWindowsSchedule,
                calendar: cal
            )
        )
        XCTAssertFalse(fallback.usesWorkSchedule)
        XCTAssertEqual(fallback.elapsedFraction, 0.40, accuracy: 1e-6)
        XCTAssertEqual(fallback.tier, .onTrack)

        // Monday 11:00 -> 14:00 (5h session window 09:00-14:00): weeklyOnly ignores it, allWindows applies.
        let mon11 = try makeDate(year: 2026, month: 6, day: 1, hour: 11, calendar: cal)
        let mon14 = try makeDate(year: 2026, month: 6, day: 1, hour: 14, calendar: cal)
        let sessionWindow = QuotaPaceWindow(
            remainingPercent: 60,
            resetsAt: mon14,
            windowDuration: QuotaWindowDuration.session
        )
        let weeklyOnlyResult = try XCTUnwrap(
            QuotaPaceCalculator.evaluate(
                window: sessionWindow,
                now: mon11,
                schedule: .nineToFive,
                calendar: cal
            )
        )
        XCTAssertFalse(weeklyOnlyResult.usesWorkSchedule)

        let allWindowsResult = try XCTUnwrap(
            QuotaPaceCalculator.evaluate(
                window: sessionWindow,
                now: mon11,
                schedule: allWindowsSchedule,
                calendar: cal
            )
        )
        XCTAssertTrue(allWindowsResult.usesWorkSchedule)
        XCTAssertFalse(allWindowsResult.isOutsideWorkingHours)
    }
}

final class QuotaPaceScheduleIntegrationTests: XCTestCase {
    private func makeCalendar(identifier: String = "America/New_York") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: identifier) ?? TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }

    private func makeDate(year: Int, month: Int, day: Int, hour: Int, calendar: Calendar) throws -> Date {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = 0
        comps.second = 0
        return try XCTUnwrap(calendar.date(from: comps))
    }

    func testPortablePreferencesV1CompatAndRoundTrip() throws {
        // Legacy v1 bundle without paceSchedule decodes cleanly with default disabled schedule.
        let legacyJSON = """
        {
          "quotaSettings": {
            "statusBarStyle": "rings"
          },
          "schemaVersion": 1,
          "subscriptions": {}
        }
        """
        let legacyBundle = try PortablePreferencesStore.decode(from: Data(legacyJSON.utf8))
        XCTAssertEqual(legacyBundle.schemaVersion, 1)
        XCTAssertEqual(legacyBundle.quotaSettings.paceSchedule, .default)
        XCTAssertFalse(legacyBundle.quotaSettings.paceSchedule.isEnabled)

        // Full export/import round-trip preserves all QuotaPaceSchedule fields.
        var settings = QuotaDisplaySettings.default
        let customSchedule = QuotaPaceSchedule(
            isEnabled: true,
            activeWeekdays: [2, 3, 4, 5],
            startMinutes: 8 * 60 + 30,
            endMinutes: 17 * 60 + 30,
            scope: .allWindows
        )
        settings.setPaceSchedule(customSchedule)
        let bundle = PortablePreferencesBundle(quotaSettings: settings)
        let encoded = try PortablePreferencesStore.encode(bundle)
        let decoded = try PortablePreferencesStore.decode(from: encoded)
        XCTAssertEqual(decoded.schemaVersion, 1)
        XCTAssertEqual(decoded.quotaSettings.paceSchedule, customSchedule)
    }

    func testPortablePreferencesMalformedScheduleRejection() {
        let malformedPayloads = [
            """
            {"schemaVersion":1,"subscriptions":{},"quotaSettings":{"paceSchedule":{
              "isEnabled":true,"activeWeekdays":[],"startMinutes":540,"endMinutes":1020,"scope":"weeklyOnly"
            }}}
            """,
            """
            {"schemaVersion":1,"subscriptions":{},"quotaSettings":{"paceSchedule":{
              "isEnabled":true,"activeWeekdays":[2,8],"startMinutes":540,"endMinutes":1020,"scope":"weeklyOnly"
            }}}
            """,
            """
            {"schemaVersion":1,"subscriptions":{},"quotaSettings":{"paceSchedule":{
              "isEnabled":true,"activeWeekdays":[2,3],"startMinutes":1020,"endMinutes":1020,"scope":"weeklyOnly"
            }}}
            """,
            """
            {"schemaVersion":1,"subscriptions":{},"quotaSettings":{"paceSchedule":{
              "isEnabled":true,"activeWeekdays":[2,3],"startMinutes":540,"endMinutes":570,"scope":"weeklyOnly"
            }}}
            """
        ]
        for payload in malformedPayloads {
            XCTAssertThrowsError(try PortablePreferencesStore.decode(from: Data(payload.utf8))) { error in
                guard case .invalidField = error as? PortablePreferencesError else {
                    XCTFail("Expected invalidField error, got \(error)")
                    return
                }
            }
        }
    }

    func testWidgetSnapshotRenderFingerprintTracksPaceScheduleChanges() {
        let baseSettings = QuotaDisplaySettings.default
        var scheduledSettings = QuotaDisplaySettings.default
        scheduledSettings.setPaceSchedule(.nineToFive)

        let snapA = WidgetSnapshot(tokenTotals: nil, quotas: [], displaySettings: baseSettings)
        let snapB = WidgetSnapshot(tokenTotals: nil, quotas: [], displaySettings: scheduledSettings)
        XCTAssertNotEqual(snapA.renderFingerprint, snapB.renderFingerprint)
        XCTAssertEqual(snapB.schemaVersion, 1)
    }

    func testBurndownGeometrySteppedEvenUseGuide() throws {
        let cal = makeCalendar()
        let start = try makeDate(year: 2026, month: 6, day: 1, hour: 0, calendar: cal)
        let end = try makeDate(year: 2026, month: 6, day: 8, hour: 0, calendar: cal)

        let linear = QuotaBurndownGeometry.buildEvenUseGuidePoints(
            windowStart: start,
            windowEnd: end,
            orientation: .remaining,
            schedule: nil,
            calendar: cal
        )
        XCTAssertEqual(linear.count, 2)

        let stepped = QuotaBurndownGeometry.buildEvenUseGuidePoints(
            windowStart: start,
            windowEnd: end,
            orientation: .remaining,
            schedule: .nineToFive,
            calendar: cal
        )
        XCTAssertGreaterThan(stepped.count, 2)
        XCTAssertEqual(try XCTUnwrap(stepped.first).normalizedX, 0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(stepped.first).normalizedY, 1, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(stepped.last).normalizedX, 1, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(stepped.last).normalizedY, 0, accuracy: 1e-6)
    }

    func testSummaryFragmentIncludesWorkHoursAndOffHoursHint() {
        let inHours = QuotaPaceAssessment(
            elapsedFraction: 0.20,
            remainingTimeFraction: 0.80,
            remainingFraction: 0.80,
            usedFraction: 0.20,
            timeUntilReset: 500_000,
            paceRatio: 1.0,
            tier: .onTrack,
            projectedDepletionInterval: 500_000,
            projectedDepletionDate: nil,
            shortfallBeforeReset: nil,
            isExhausted: false,
            lastsUntilReset: true,
            usesWorkSchedule: true,
            isOutsideWorkingHours: false
        )
        let inHoursText = QuotaPaceFormatter.summaryFragment(for: inHours, chinese: false)
        XCTAssertEqual(inHoursText, "On track · Lasts until reset · Work hours")

        let offHours = QuotaPaceAssessment(
            elapsedFraction: 0.20,
            remainingTimeFraction: 0.80,
            remainingFraction: 0.80,
            usedFraction: 0.20,
            timeUntilReset: 500_000,
            paceRatio: 1.0,
            tier: .onTrack,
            projectedDepletionInterval: 500_000,
            projectedDepletionDate: nil,
            shortfallBeforeReset: nil,
            isExhausted: false,
            lastsUntilReset: true,
            usesWorkSchedule: true,
            isOutsideWorkingHours: true
        )
        let offHoursText = QuotaPaceFormatter.summaryFragment(for: offHours, chinese: false)
        XCTAssertEqual(offHoursText, "On track · Lasts until reset · Work hours (off-hours)")
    }

    func testMakePreviewReturnsNonNilTierForAllScheduleShapes() {
        let cal = makeCalendar()
        let tue = QuotaPaceSchedule(
            isEnabled: true, activeWeekdays: [3, 4, 5, 6, 7], startMinutes: 1080, endMinutes: 1320
        )
        let tueRes = PaceScheduleSettingsSection.makePreview(schedule: tue, calendar: cal, chinese: false)
        XCTAssertEqual(tueRes.tier, .onTrack)
        XCTAssertEqual(tueRes.detailText, "Tue 22:00 · 20% used · 20% work time elapsed")

        let eve = QuotaPaceSchedule(isEnabled: true, startMinutes: 1080, endMinutes: 1380)
        let eveRes = PaceScheduleSettingsSection.makePreview(schedule: eve, calendar: cal, chinese: false)
        XCTAssertEqual(eveRes.tier, .onTrack)
        XCTAssertEqual(eveRes.detailText, "Mon 23:00 · 20% used · 20% work time elapsed")

        let wed = QuotaPaceSchedule(isEnabled: true, activeWeekdays: [4], startMinutes: 540, endMinutes: 1020)
        let wedRes = PaceScheduleSettingsSection.makePreview(schedule: wed, calendar: cal, chinese: false)
        XCTAssertEqual(wedRes.tier, .roomToSpare)
        XCTAssertEqual(wedRes.detailText, "Wed 17:00 · 20% used · 100% work time elapsed")
    }
}
