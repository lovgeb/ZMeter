import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
@testable import ZMeterShared

final class MultiTierPaceAlertsTests: XCTestCase {
    private let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

    private func makeQuota(
        provider: String = "Claude",
        session: Double?,
        weekly: Double?,
        sessionReset: Date?,
        weeklyReset: Date?
    ) -> ProviderQuota {
        ProviderQuota(
            provider: provider,
            plan: "Pro",
            sessionRemainingPercent: session,
            sessionResetsAt: sessionReset,
            sessionWindowDuration: 5 * 3600,
            weeklyRemainingPercent: weekly,
            weeklyResetsAt: weeklyReset,
            weeklyWindowDuration: 7 * 86400,
            metrics: []
        )
    }

    func testMultiTierEscalationAndPerTierHysteresis() {
        var evaluator = QuotaAlertEvaluator()
        let sReset = baseDate.addingTimeInterval(3600)
        let wReset = baseDate.addingTimeInterval(86400 * 3)
        let settings = QuotaDisplaySettings(
            alertsEnabled: true,
            alertThresholds: [25, 15, 5],
            paceAlertsEnabled: false,
            notifyOnReset: true
        )

        func eval(_ session: Double, at offset: TimeInterval, reset: Date? = nil) -> [QuotaAlertEvent.Kind] {
            evaluator.evaluate(
                quotas: [makeQuota(session: session, weekly: 20, sessionReset: reset ?? sReset, weeklyReset: wReset)],
                settings: settings,
                now: baseDate.addingTimeInterval(offset)
            ).map(\.kind)
        }

        XCTAssertTrue(eval(40, at: 0).isEmpty)
        XCTAssertEqual(eval(22, at: 60), [.low(remainingPercent: 22, thresholdPercent: 25, resetsAt: sReset)])
        XCTAssertEqual(eval(4, at: 120), [
            .low(remainingPercent: 4, thresholdPercent: 15, resetsAt: sReset),
            .low(remainingPercent: 4, thresholdPercent: 5, resetsAt: sReset)
        ])
        XCTAssertTrue(eval(11, at: 180).isEmpty)
        XCTAssertEqual(eval(5, at: 240), [.low(remainingPercent: 5, thresholdPercent: 5, resetsAt: sReset)])

        let nextReset = sReset.addingTimeInterval(5 * 3600)
        XCTAssertEqual(eval(100, at: 3700, reset: nextReset), [.reset(remainingPercent: 100, resetsAt: nextReset)])
        XCTAssertEqual(
            eval(24, at: 4000, reset: nextReset),
            [.low(remainingPercent: 24, thresholdPercent: 25, resetsAt: nextReset)]
        )
    }

    func testPaceAlertFiringDeduplicationAndRearming() {
        var evaluator = QuotaAlertEvaluator()
        let sReset = baseDate.addingTimeInterval(4 * 3600)
        let wReset = baseDate.addingTimeInterval(6 * 86400)
        let settings = QuotaDisplaySettings(
            alertsEnabled: true,
            alertThresholds: [15],
            paceAlertsEnabled: true,
            notifyOnReset: true
        )

        func quota(_ session: Double, reset: Date? = nil) -> ProviderQuota {
            makeQuota(session: session, weekly: 95, sessionReset: reset ?? sReset, weeklyReset: wReset)
        }

        XCTAssertTrue(evaluator.evaluate(quotas: [quota(85)], settings: settings, now: baseDate).isEmpty)

        let hotTime = baseDate.addingTimeInterval(60)
        let expected = QuotaPaceCalculator.evaluateSession(for: quota(50), now: hotTime)
        XCTAssertEqual(expected?.tier, .runningHot)

        let fired = evaluator.evaluate(quotas: [quota(50)], settings: settings, now: hotTime)
        XCTAssertEqual(fired.count, 1)
        if case let .pace(remaining, depletion, shortfall, resetsAt) = fired.first?.kind {
            XCTAssertEqual(remaining, 50)
            XCTAssertEqual(resetsAt, sReset)
            XCTAssertEqual(depletion, expected?.projectedDepletionDate)
            XCTAssertEqual(shortfall, expected?.shortfallBeforeReset)
        } else {
            XCTFail("Expected .pace event")
        }

        XCTAssertTrue(
            evaluator.evaluate(quotas: [quota(45)], settings: settings, now: baseDate.addingTimeInterval(120)).isEmpty
        )

        let coolTime = baseDate.addingTimeInterval(2 * 3600)
        XCTAssertEqual(QuotaPaceCalculator.evaluateSession(for: quota(45), now: coolTime)?.tier, .onTrack)
        XCTAssertTrue(evaluator.evaluate(quotas: [quota(45)], settings: settings, now: coolTime).isEmpty)

        let rehot = evaluator.evaluate(quotas: [quota(25)], settings: settings, now: coolTime.addingTimeInterval(60))
        XCTAssertEqual(rehot.count, 1)

        let nextReset = sReset.addingTimeInterval(5 * 3600)
        let resetEvents = evaluator.evaluate(
            quotas: [quota(100, reset: nextReset)],
            settings: settings,
            now: sReset.addingTimeInterval(120)
        )
        XCTAssertEqual(resetEvents.map(\.kind), [.reset(remainingPercent: 100, resetsAt: nextReset)])
    }

    func testPaceAlertSuppressedOnColdStartAndWhenDisabled() {
        let sReset = baseDate.addingTimeInterval(4 * 3600)
        let hotQuota = makeQuota(session: 40, weekly: nil, sessionReset: sReset, weeklyReset: nil)

        var coldEvaluator = QuotaAlertEvaluator()
        let enabled = QuotaDisplaySettings(
            alertsEnabled: true,
            alertThresholds: [15],
            paceAlertsEnabled: true,
            notifyOnReset: true
        )
        XCTAssertTrue(coldEvaluator.evaluate(quotas: [hotQuota], settings: enabled, now: baseDate).isEmpty)
        XCTAssertTrue(
            coldEvaluator.evaluate(quotas: [hotQuota], settings: enabled, now: baseDate.addingTimeInterval(60)).isEmpty
        )

        var disabledEvaluator = QuotaAlertEvaluator()
        let disabled = QuotaDisplaySettings(
            alertsEnabled: true,
            alertThresholds: [15],
            paceAlertsEnabled: false,
            notifyOnReset: true
        )
        let coolQuota = makeQuota(session: 90, weekly: nil, sessionReset: sReset, weeklyReset: nil)
        XCTAssertTrue(disabledEvaluator.evaluate(quotas: [coolQuota], settings: disabled, now: baseDate).isEmpty)
        XCTAssertTrue(
            disabledEvaluator.evaluate(
                quotas: [hotQuota],
                settings: disabled,
                now: baseDate.addingTimeInterval(60)
            ).isEmpty
        )
    }

    func testNotificationIdentifiersAreDistinctPerThresholdAndEventKind() {
        let resetDate = baseDate.addingTimeInterval(3600)
        let depletionDate = baseDate.addingTimeInterval(1800)

        let events = [
            QuotaAlertEvent(
                providerKey: "claude",
                providerName: "Claude",
                window: .session,
                kind: .low(remainingPercent: 24, thresholdPercent: 25, resetsAt: resetDate)
            ),
            QuotaAlertEvent(
                providerKey: "claude",
                providerName: "Claude",
                window: .session,
                kind: .low(remainingPercent: 14, thresholdPercent: 15, resetsAt: resetDate)
            ),
            QuotaAlertEvent(
                providerKey: "claude",
                providerName: "Claude",
                window: .session,
                kind: .low(remainingPercent: 4, thresholdPercent: 5, resetsAt: resetDate)
            ),
            QuotaAlertEvent(
                providerKey: "claude",
                providerName: "Claude",
                window: .session,
                kind: .pace(
                    remainingPercent: 50,
                    projectedDepletionDate: depletionDate,
                    shortfallBeforeReset: 1800,
                    resetsAt: resetDate
                )
            ),
            QuotaAlertEvent(
                providerKey: "claude",
                providerName: "Claude",
                window: .session,
                kind: .reset(remainingPercent: 100, resetsAt: resetDate)
            )
        ]

        let ids = events.map { QuotaNotificationManager.notificationIdentifier(for: $0) }
        XCTAssertEqual(ids, [
            "zmeter.quota.claude.session.low.25",
            "zmeter.quota.claude.session.low.15",
            "zmeter.quota.claude.session.low.5",
            "zmeter.quota.claude.session.pace",
            "zmeter.quota.claude.session.reset"
        ])
        XCTAssertEqual(Set(ids).count, 5)
    }

    func testLocalizedContentForPaceNotificationENAndZH() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let depletionDate = baseDate.addingTimeInterval(2400)
        let resetDate = baseDate.addingTimeInterval(4200)
        let localeEN = Locale(identifier: "en_GB")
        let localeZH = Locale(identifier: "zh_Hans_CN")
        let paceEvent = QuotaAlertEvent(
            providerKey: "claude",
            providerName: "Claude",
            window: .session,
            kind: .pace(
                remainingPercent: 48,
                projectedDepletionDate: depletionDate,
                shortfallBeforeReset: 1800,
                resetsAt: resetDate
            )
        )

        let paceEN = QuotaNotificationContentBuilder.content(
            for: paceEvent,
            chinese: false,
            calendar: calendar,
            locale: localeEN,
            now: baseDate
        )
        let stampEN = SharedDateFormatter.shortResetStamp(
            for: depletionDate,
            now: baseDate,
            calendar: calendar,
            locale: localeEN,
            chinese: false
        )
        XCTAssertEqual(paceEN.title, "Claude 5h pace warning (48% left)")
        XCTAssertEqual(paceEN.body, "Runs out around \(stampEN) (30m before reset) · Click to open ZMeter")

        let paceZH = QuotaNotificationContentBuilder.content(
            for: paceEvent,
            chinese: true,
            calendar: calendar,
            locale: localeZH,
            now: baseDate
        )
        let stampZH = SharedDateFormatter.shortResetStamp(
            for: depletionDate,
            now: baseDate,
            calendar: calendar,
            locale: localeZH,
            chinese: true
        )
        XCTAssertEqual(paceZH.title, "Claude 5h消耗过快（剩 48%）")
        XCTAssertEqual(paceZH.body, "预计 \(stampZH) 用尽（早于重置 30m） · 点击打开 ZMeter")
    }

    func testLocalizedContentForMultiTierAndPaceTestNotifications() {
        let testMultiEN = QuotaNotificationContentBuilder.testContent(
            thresholds: [25, 15, 5],
            paceAlertsEnabled: true,
            chinese: false
        )
        XCTAssertEqual(testMultiEN.title, "ZMeter quota alerts active")
        XCTAssertEqual(
            testMultiEN.body,
            "Low-quota warnings at 25%, 15%, 5% · Fast burn alerts on · Click to open ZMeter"
        )

        let testMultiZH = QuotaNotificationContentBuilder.testContent(
            thresholds: [25, 15, 5],
            paceAlertsEnabled: true,
            chinese: true
        )
        XCTAssertEqual(testMultiZH.title, "ZMeter 配额提醒已就绪")
        XCTAssertEqual(
            testMultiZH.body,
            "剩余配额 ≤ 25%、15%、5% 时提醒 · 已开启快速消耗预警 · 点击打开 ZMeter"
        )
    }
}

extension MultiTierPaceAlertsTests {
    func testPaceAlertRespectsWorkSchedule() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let start = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 4, day: 13, hour: 10)))
        let monday17 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 4, day: 13, hour: 17)))
        let reset = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 4, day: 20, hour: 0)))
        let baseQuota = makeQuota(session: nil, weekly: 98, sessionReset: nil, weeklyReset: reset)
        let laterQuota = makeQuota(session: nil, weekly: 80, sessionReset: nil, weeklyReset: reset)

        var wallEval = QuotaAlertEvaluator()
        let wallSettings = QuotaDisplaySettings(
            alertsEnabled: true,
            alertThresholds: [15],
            paceAlertsEnabled: true,
            paceSchedule: .default
        )
        XCTAssertTrue(wallEval.evaluate(quotas: [baseQuota], settings: wallSettings, now: start, calendar: cal).isEmpty)
        let wallEvents = wallEval.evaluate(quotas: [laterQuota], settings: wallSettings, now: monday17, calendar: cal)
        XCTAssertEqual(wallEvents.count, 1)
        if case .pace = wallEvents.first?.kind {
            // Expected 24/7 wall-clock pace alert at 20% used after 17h of 168h.
        } else {
            XCTFail("Expected .pace alert under 24/7 wall-clock pacing")
        }

        var schedEval = QuotaAlertEvaluator()
        let schedSettings = QuotaDisplaySettings(
            alertsEnabled: true,
            alertThresholds: [15],
            paceAlertsEnabled: true,
            paceSchedule: .nineToFive
        )
        XCTAssertTrue(
            schedEval.evaluate(quotas: [baseQuota], settings: schedSettings, now: start, calendar: cal).isEmpty
        )
        XCTAssertTrue(
            schedEval.evaluate(quotas: [laterQuota], settings: schedSettings, now: monday17, calendar: cal).isEmpty
        )
    }
}
