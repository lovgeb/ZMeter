import Foundation
import XCTest
@testable import ZMeterCore
@testable import ZMeterShared

extension LimitingQuotaSelectorTests {
    func testQuotaDisplaySettingsCodableRoundTripsFrontmostApp() throws {
        var settings = QuotaDisplaySettings.default
        settings.setStatusBarSourceMode(.frontmostApp)
        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: encoded)
        XCTAssertEqual(decoded.statusBarSourceMode, .frontmostApp)
    }

    func testStatusBarQuotaModeResolveFrontmostAppMatchesVisibleProvider() {
        let claude = makeQuota(provider: "Claude", sessionRemaining: 75, weeklyRemaining: 60)
        let codex = makeQuota(provider: "Codex", sessionRemaining: 50, weeklyRemaining: 80)
        let antigravity = makeQuota(provider: "Antigravity", sessionRemaining: 90, weeklyRemaining: 40)
        let allQuotas = [claude, codex, antigravity]
        let settings = QuotaDisplaySettings(
            statusBarSourceMode: .frontmostApp,
            statusBarProviderKeys: ["claude", "codex"],
            hasCustomized: true
        )

        let codexMode = StatusBarQuotaMode.resolve(
            from: allQuotas,
            settings: settings,
            frontmostProviderKey: "codex",
            now: anchorNow
        )
        XCTAssertEqual(codexMode.items.map(\.quota.canonicalKey), ["codex"])
        XCTAssertNil(codexMode.limitingSelection)

        let antigravityMode = StatusBarQuotaMode.resolve(
            from: allQuotas,
            settings: settings,
            frontmostProviderKey: "antigravity",
            now: anchorNow
        )
        XCTAssertEqual(antigravityMode.items.map(\.quota.canonicalKey), ["google-one"])
    }

    func testStatusBarQuotaModeResolveFrontmostAppFallsBackForUnknownNilAndHidden() {
        let claude = makeQuota(provider: "Claude", sessionRemaining: 75, weeklyRemaining: 60)
        let codex = makeQuota(provider: "Codex", sessionRemaining: 50, weeklyRemaining: 80)
        let antigravity = makeQuota(provider: "Antigravity", sessionRemaining: 90, weeklyRemaining: 40)
        let allQuotas = [claude, codex, antigravity]
        var settings = QuotaDisplaySettings(
            statusBarSourceMode: .frontmostApp,
            statusBarProviderKeys: ["claude", "codex"],
            hasCustomized: true
        )

        let unknownMode = StatusBarQuotaMode.resolve(
            from: allQuotas,
            settings: settings,
            frontmostProviderKey: "safari",
            now: anchorNow
        )
        XCTAssertEqual(unknownMode.items.map(\.quota.canonicalKey), ["claude", "codex"])

        let nilMode = StatusBarQuotaMode.resolve(
            from: allQuotas,
            settings: settings,
            frontmostProviderKey: nil,
            now: anchorNow
        )
        XCTAssertEqual(nilMode.items.map(\.quota.canonicalKey), ["claude", "codex"])

        settings.hideProvider("google-one")
        let hiddenMode = StatusBarQuotaMode.resolve(
            from: allQuotas,
            settings: settings,
            frontmostProviderKey: "google-one",
            now: anchorNow
        )
        XCTAssertEqual(hiddenMode.items.map(\.quota.canonicalKey), ["claude", "codex"])
    }

    func testFrontmostAppPrefersPinnedAccountProfileWhenMultipleAccountsExist() {
        let work = makeAccountQuota(
            accountKey: "claude:work",
            accountLabel: "Work",
            sessionRemaining: 80,
            weeklyRemaining: 70
        )
        let personal = makeAccountQuota(
            accountKey: "claude:personal",
            accountLabel: "Personal",
            sessionRemaining: 45,
            weeklyRemaining: 55
        )
        let settings = QuotaDisplaySettings(
            statusBarSourceMode: .frontmostApp,
            statusBarProviderKeys: ["claude:personal"],
            hasCustomized: true
        )

        let mode = StatusBarQuotaMode.resolve(
            from: [work, personal],
            settings: settings,
            frontmostProviderKey: "claude",
            now: anchorNow
        )
        XCTAssertEqual(mode.items.map(\.id), ["claude:personal"])
    }
}
