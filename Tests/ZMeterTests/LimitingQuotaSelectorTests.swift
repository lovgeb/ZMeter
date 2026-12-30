import Foundation
import XCTest
@testable import ZMeterCore
@testable import ZMeterShared

final class LimitingQuotaSelectorTests: XCTestCase {
    private let anchorNow = Date(timeIntervalSince1970: 1_760_000_000)
    private let sessionDuration: TimeInterval = 5 * 3600
    private let weeklyDuration: TimeInterval = 7 * 86400

    private func makeQuota(
        provider: String,
        sessionRemaining: Double?,
        sessionTimeUntilReset: TimeInterval? = nil,
        weeklyRemaining: Double?,
        weeklyTimeUntilReset: TimeInterval? = nil
    ) -> ProviderQuota {
        ProviderQuota(
            provider: provider,
            plan: "Pro",
            sessionRemainingPercent: sessionRemaining,
            sessionResetsAt: sessionTimeUntilReset.map { anchorNow.addingTimeInterval($0) },
            sessionWindowDuration: sessionTimeUntilReset != nil ? sessionDuration : nil,
            weeklyRemainingPercent: weeklyRemaining,
            weeklyResetsAt: weeklyTimeUntilReset.map { anchorNow.addingTimeInterval($0) },
            weeklyWindowDuration: weeklyTimeUntilReset != nil ? weeklyDuration : nil,
            metrics: []
        )
    }

    func testQuotaDisplaySettingsCodableDefaultsToPinnedAndRoundTripsAutoLimiting() throws {
        let legacyJSON = Data("""
        {
          "statusBarStyle": "rings",
          "ringStyle": "rainbowSegments",
          "readoutMode": "percent"
        }
        """.utf8)
        let decodedLegacy = try JSONDecoder().decode(QuotaDisplaySettings.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.statusBarSourceMode, .pinned)

        var autoSettings = QuotaDisplaySettings.default
        autoSettings.setStatusBarSourceMode(.autoLimiting)
        let encoded = try JSONEncoder().encode(autoSettings)
        let decodedAuto = try JSONDecoder().decode(QuotaDisplaySettings.self, from: encoded)
        XCTAssertEqual(decodedAuto.statusBarSourceMode, .autoLimiting)
    }

    func testTierOrderingExhaustedBeatsPredictedShortfallAndRemaining() throws {
        // Claude weekly: predicted shortfall (elapsed 3d, remaining 12% -> runs out well before reset)
        let claude = makeQuota(
            provider: "Claude",
            sessionRemaining: 78,
            sessionTimeUntilReset: 3 * 3600,
            weeklyRemaining: 12,
            weeklyTimeUntilReset: 4 * 86400
        )
        // Codex 5h: healthy remaining 40% (lasts until reset)
        let codex = makeQuota(
            provider: "Codex",
            sessionRemaining: 40,
            sessionTimeUntilReset: 1 * 3600,
            weeklyRemaining: 65,
            weeklyTimeUntilReset: 3 * 86400
        )
        // Antigravity weekly: exhausted 0%
        let antigravity = makeQuota(
            provider: "Antigravity",
            sessionRemaining: 90,
            sessionTimeUntilReset: 4 * 3600,
            weeklyRemaining: 0,
            weeklyTimeUntilReset: 2 * 86400
        )

        let withExhausted = try XCTUnwrap(
            LimitingQuotaSelector.select(from: [claude, codex, antigravity], now: anchorNow)
        )
        XCTAssertEqual(withExhausted.providerKey, "google-one")
        XCTAssertEqual(withExhausted.window, .weekly)
        XCTAssertEqual(withExhausted.tier, .exhausted)

        let withoutExhausted = try XCTUnwrap(
            LimitingQuotaSelector.select(from: [claude, codex], now: anchorNow)
        )
        XCTAssertEqual(withoutExhausted.providerKey, "claude")
        XCTAssertEqual(withoutExhausted.window, .weekly)
        XCTAssertEqual(withoutExhausted.tier, .predictedShortfall)
    }

    func testPredictedShortfallRanksByEarliestProjectedDepletionDate() throws {
        // Claude weekly: 50% elapsed (3.5d), 10% remaining -> used 90% in 3.5d -> runs out in ~9.3h
        let claude = makeQuota(
            provider: "Claude",
            sessionRemaining: 85,
            sessionTimeUntilReset: 4 * 3600,
            weeklyRemaining: 10,
            weeklyTimeUntilReset: 3.5 * 86400
        )
        // Codex 5h: 1h elapsed (4h left), 20% remaining -> used 80% in 1h -> runs out in 15m
        let codex = makeQuota(
            provider: "Codex",
            sessionRemaining: 20,
            sessionTimeUntilReset: 4 * 3600,
            weeklyRemaining: 70,
            weeklyTimeUntilReset: 5 * 86400
        )

        let winner = try XCTUnwrap(LimitingQuotaSelector.select(from: [claude, codex], now: anchorNow))
        XCTAssertEqual(winner.providerKey, "codex")
        XCTAssertEqual(winner.window, .session)
        XCTAssertEqual(winner.tier, .predictedShortfall)
    }

    func testEarlyWindowFallbackUsesLowestRemainingPercent() throws {
        // Elapsed fraction = 1% (< 3% minElapsedFraction) -> no projection available
        let earlySessionReset = sessionDuration * 0.99
        let claude = makeQuota(
            provider: "Claude",
            sessionRemaining: 42,
            sessionTimeUntilReset: earlySessionReset,
            weeklyRemaining: 80,
            weeklyTimeUntilReset: weeklyDuration * 0.99
        )
        let codex = makeQuota(
            provider: "Codex",
            sessionRemaining: 35,
            sessionTimeUntilReset: earlySessionReset,
            weeklyRemaining: 75,
            weeklyTimeUntilReset: weeklyDuration * 0.99
        )

        let winner = try XCTUnwrap(LimitingQuotaSelector.select(from: [claude, codex], now: anchorNow))
        XCTAssertEqual(winner.providerKey, "codex")
        XCTAssertEqual(winner.window, .session)
        XCTAssertEqual(winner.tier, .remainingPercent)
        XCTAssertNil(winner.projectedDepletionDate)
    }

    func testTieBreakingIsDeterministicByKeyThenSessionBeforeWeekly() throws {
        let codex = makeQuota(provider: "Codex", sessionRemaining: 50, weeklyRemaining: 50)
        let claude = makeQuota(provider: "Claude", sessionRemaining: 50, weeklyRemaining: 50)

        let winner = try XCTUnwrap(LimitingQuotaSelector.select(from: [codex, claude], now: anchorNow))
        XCTAssertEqual(winner.providerKey, "claude")
        XCTAssertEqual(winner.window, .session)
    }

    func testHysteresisHoldsRemainingPercentBelowThreePointsAndSwitchesAtThreshold() throws {
        let initialClaude = makeQuota(provider: "Claude", sessionRemaining: 50, weeklyRemaining: 80)
        let initialCodex = makeQuota(provider: "Codex", sessionRemaining: 55, weeklyRemaining: 80)
        let first = try XCTUnwrap(
            LimitingQuotaSelector.select(from: [initialClaude, initialCodex], now: anchorNow)
        )
        XCTAssertEqual(first.providerKey, "claude")

        // Codex drops to 47.5% (2.5 points lower < 3.0 margin) -> incumbent Claude holds
        let closeCodex = makeQuota(provider: "Codex", sessionRemaining: 47.5, weeklyRemaining: 80)
        let held = try XCTUnwrap(
            LimitingQuotaSelector.select(from: [initialClaude, closeCodex], previous: first, now: anchorNow)
        )
        XCTAssertEqual(held.providerKey, "claude")

        // Codex drops to 47.0% (3.0 points lower >= 3.0 margin) -> switches to Codex
        let lowerCodex = makeQuota(provider: "Codex", sessionRemaining: 47.0, weeklyRemaining: 80)
        let switched = try XCTUnwrap(
            LimitingQuotaSelector.select(from: [initialClaude, lowerCodex], previous: held, now: anchorNow)
        )
        XCTAssertEqual(switched.providerKey, "codex")
    }

    func testHysteresisHoldsPredictedShortfallWithinTenMinutesAndSwitchesBeyond() throws {
        // Claude 5h: 1h elapsed (4h left), 50% remaining -> depletes in 60m
        let claude = makeQuota(
            provider: "Claude",
            sessionRemaining: 50,
            sessionTimeUntilReset: 4 * 3600,
            weeklyRemaining: 90,
            weeklyTimeUntilReset: 6 * 86400
        )
        let first = try XCTUnwrap(LimitingQuotaSelector.select(from: [claude], now: anchorNow))
        XCTAssertEqual(first.tier, .predictedShortfall)

        // Codex 5h: 1h elapsed (4h left), 46% remaining -> depletes in ~51.1m (~8.9m sooner < 10m)
        let codexClose = makeQuota(
            provider: "Codex",
            sessionRemaining: 46,
            sessionTimeUntilReset: 4 * 3600,
            weeklyRemaining: 90,
            weeklyTimeUntilReset: 6 * 86400
        )
        let held = try XCTUnwrap(
            LimitingQuotaSelector.select(from: [claude, codexClose], previous: first, now: anchorNow)
        )
        XCTAssertEqual(held.providerKey, "claude")

        // Codex 5h: 1h elapsed (4h left), 44% remaining -> depletes in ~47.1m (~12.9m sooner >= 10m)
        let codexFaster = makeQuota(
            provider: "Codex",
            sessionRemaining: 44,
            sessionTimeUntilReset: 4 * 3600,
            weeklyRemaining: 90,
            weeklyTimeUntilReset: 6 * 86400
        )
        let switched = try XCTUnwrap(
            LimitingQuotaSelector.select(from: [claude, codexFaster], previous: held, now: anchorNow)
        )
        XCTAssertEqual(switched.providerKey, "codex")
    }

    func testExhaustedChallengerImmediatelyOverridesHysteresisAndHiddenResets() throws {
        let claude = makeQuota(
            provider: "Claude",
            sessionRemaining: 50,
            sessionTimeUntilReset: 4 * 3600,
            weeklyRemaining: 80,
            weeklyTimeUntilReset: 5 * 86400
        )
        let first = try XCTUnwrap(LimitingQuotaSelector.select(from: [claude], now: anchorNow))

        let exhaustedCodex = makeQuota(
            provider: "Codex",
            sessionRemaining: 0,
            sessionTimeUntilReset: 4 * 3600,
            weeklyRemaining: 90,
            weeklyTimeUntilReset: 5 * 86400
        )
        let promoted = try XCTUnwrap(
            LimitingQuotaSelector.select(from: [claude, exhaustedCodex], previous: first, now: anchorNow)
        )
        XCTAssertEqual(promoted.providerKey, "codex")
        XCTAssertEqual(promoted.tier, .exhausted)

        // Hiding the exhausted incumbent resets cleanly to Claude
        let afterHide = try XCTUnwrap(
            LimitingQuotaSelector.select(
                from: [claude, exhaustedCodex],
                hiddenProviderKeys: ["codex"],
                previous: promoted,
                now: anchorNow
            )
        )
        XCTAssertEqual(afterHide.providerKey, "claude")
    }

    func testStatusBarQuotaModeResolveAutoLimitingAndPinnedPreserved() {
        let claude = makeQuota(
            provider: "Claude",
            sessionRemaining: 80,
            sessionTimeUntilReset: 3 * 3600,
            weeklyRemaining: 12,
            weeklyTimeUntilReset: 4 * 86400
        )
        let codex = makeQuota(
            provider: "Codex",
            sessionRemaining: 70,
            sessionTimeUntilReset: 2 * 3600,
            weeklyRemaining: 65,
            weeklyTimeUntilReset: 5 * 86400
        )

        var autoSettings = QuotaDisplaySettings.default
        autoSettings.setStatusBarSourceMode(.autoLimiting)
        let autoMode = StatusBarQuotaMode.resolve(from: [codex, claude], settings: autoSettings, now: anchorNow)
        XCTAssertEqual(autoMode.items.count, 1)
        XCTAssertEqual(autoMode.items.first?.quota.canonicalKey, "claude")
        XCTAssertEqual(autoMode.items.first?.limitingWindow, .weekly)
        XCTAssertEqual(autoMode.limitingSelection?.window, .weekly)

        let pinnedSettings = QuotaDisplaySettings(
            statusBarSourceMode: .pinned,
            statusBarProviderKeys: ["codex", "claude"],
            hasCustomized: true
        )
        let pinnedMode = StatusBarQuotaMode.resolve(from: [codex, claude], settings: pinnedSettings, now: anchorNow)
        XCTAssertEqual(pinnedMode.items.map(\.quota.canonicalKey), ["codex", "claude"])
        XCTAssertNil(pinnedMode.items.first?.limitingWindow)
        XCTAssertNil(pinnedMode.limitingSelection)
    }
}

extension LimitingQuotaSelectorTests {
    private func makeAccountQuota(
        accountKey: String,
        accountLabel: String,
        sessionRemaining: Double?,
        sessionTimeUntilReset: TimeInterval? = nil,
        weeklyRemaining: Double?,
        weeklyTimeUntilReset: TimeInterval? = nil
    ) -> ProviderQuota {
        ProviderQuota(
            provider: "Claude",
            canonicalKey: "claude",
            accountKey: accountKey,
            accountLabel: accountLabel,
            plan: "Max",
            sessionRemainingPercent: sessionRemaining,
            sessionResetsAt: sessionTimeUntilReset.map { anchorNow.addingTimeInterval($0) },
            sessionWindowDuration: sessionTimeUntilReset != nil ? sessionDuration : nil,
            weeklyRemainingPercent: weeklyRemaining,
            weeklyResetsAt: weeklyTimeUntilReset.map { anchorNow.addingTimeInterval($0) },
            weeklyWindowDuration: weeklyTimeUntilReset != nil ? weeklyDuration : nil,
            metrics: []
        )
    }

    func testAutoLimitingSelectsSecondaryAccountProfileAndAppliesPerAccountStyle() throws {
        let work = makeAccountQuota(
            accountKey: "claude:work",
            accountLabel: "Work",
            sessionRemaining: 82,
            sessionTimeUntilReset: 3 * 3600,
            weeklyRemaining: 61,
            weeklyTimeUntilReset: 5 * 86400
        )
        let personal = makeAccountQuota(
            accountKey: "claude:personal",
            accountLabel: "Personal",
            sessionRemaining: 8,
            sessionTimeUntilReset: 4 * 3600,
            weeklyRemaining: 19,
            weeklyTimeUntilReset: 5 * 86400
        )

        let winner = try XCTUnwrap(LimitingQuotaSelector.select(from: [work, personal], now: anchorNow))
        XCTAssertEqual(winner.providerKey, "claude:personal")
        XCTAssertEqual(winner.providerName, "Claude (Personal)")
        XCTAssertEqual(winner.window, .session)

        var settings = QuotaDisplaySettings(
            statusBarSourceMode: .autoLimiting,
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            providerStyles: ["claude:work": .rainbowRings, "claude:personal": .bars]
        )
        let autoMode = StatusBarQuotaMode.resolve(from: [work, personal], settings: settings, now: anchorNow)
        XCTAssertEqual(autoMode.items.count, 1)
        XCTAssertEqual(autoMode.items.first?.id, "claude:personal")
        XCTAssertEqual(autoMode.items.first?.quota.displayTitle, "Claude (Personal)")
        XCTAssertEqual(autoMode.items.first?.style, .bars)
        XCTAssertEqual(autoMode.limitingSelection?.providerKey, "claude:personal")
        XCTAssertEqual(autoMode.limitingSelection?.providerName, "Claude (Personal)")

        // Hiding only the secondary profile falls back to the visible primary profile.
        settings.hideProvider("claude:personal")
        let afterHide = StatusBarQuotaMode.resolve(from: [work, personal], settings: settings, now: anchorNow)
        XCTAssertEqual(afterHide.items.map(\.id), ["claude:work"])
        XCTAssertEqual(afterHide.items.first?.style, .rainbowRings)
        XCTAssertEqual(afterHide.limitingSelection?.providerName, "Claude (Work)")
    }
}
