import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
@testable import ZMeterShared

@MainActor
final class LimitingQuotaIntegrationTests: XCTestCase {
    private let anchorNow = Date(timeIntervalSince1970: 1_760_000_000)
    private let sessionDuration: TimeInterval = 5 * 3600
    private let weeklyDuration: TimeInterval = 7 * 86400

    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suite = "com.zmeter.tests.limiting.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    private func makeClaudeWeeklyLimiting() -> ProviderQuota {
        ProviderQuota(
            provider: "Claude",
            plan: "Max",
            sessionRemainingPercent: 78,
            sessionResetsAt: anchorNow.addingTimeInterval(3 * 3600),
            sessionWindowDuration: sessionDuration,
            weeklyRemainingPercent: 12,
            weeklyResetsAt: anchorNow.addingTimeInterval(28 * 3600),
            weeklyWindowDuration: weeklyDuration,
            metrics: [
                QuotaMetricItem(
                    label: "5h",
                    remainingPercent: 78,
                    remainingLabel: nil,
                    resetsAt: anchorNow.addingTimeInterval(3 * 3600),
                    windowDuration: sessionDuration
                ),
                QuotaMetricItem(
                    label: "Weekly",
                    remainingPercent: 12,
                    remainingLabel: nil,
                    resetsAt: anchorNow.addingTimeInterval(28 * 3600),
                    windowDuration: weeklyDuration
                )
            ]
        )
    }

    func testReadoutAndPrimaryCountdownUseWinningWeeklyWindow() {
        let claude = makeClaudeWeeklyLimiting()
        var settings = QuotaDisplaySettings.default
        settings.setStatusBarSourceMode(.autoLimiting)
        settings.setReadoutMode(.percentAndReset)

        let mode = StatusBarQuotaMode.resolve(from: [claude], settings: settings, now: anchorNow)
        XCTAssertEqual(mode.items.first?.limitingWindow, .weekly)

        let readout = StatusBarView.readoutText(
            mode: mode,
            tokens: "10K",
            readoutMode: .percentAndReset,
            quotaOrientation: .remaining,
            now: anchorNow
        )
        XCTAssertEqual(readout, "12% · 1d4h")

        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = Store(defaults: defaults, now: { [anchorNow] in anchorNow })
        store.quotas = [claude]
        store.setStatusBarSourceMode(.autoLimiting)

        XCTAssertEqual(store.limitingQuotaSelection?.providerKey, "claude")
        XCTAssertEqual(store.limitingQuotaSelection?.window, .weekly)
        XCTAssertEqual(store.primaryResetCountdownDate, claude.weeklyResetsAt)

        // Switching back to pinned resets in-memory hysteresis state and restores 5h preference
        store.setStatusBarSourceMode(.pinned)
        XCTAssertNil(store.limitingQuotaSelection)
        XCTAssertEqual(store.primaryResetCountdownDate, claude.sessionResetsAt)
    }

    func testSettingsBannerAndAccessibilityLocalizeInEnglishAndChinese() throws {
        let claude = makeClaudeWeeklyLimiting()
        var settings = QuotaDisplaySettings.default
        settings.setStatusBarSourceMode(.autoLimiting)

        let mode = StatusBarQuotaMode.resolve(from: [claude], settings: settings, now: anchorNow)
        let selection = try XCTUnwrap(mode.limitingSelection)

        let enBanner = LimitingQuotaFormatter.settingsBannerText(
            for: selection,
            orientation: .remaining,
            chinese: false
        )
        XCTAssertTrue(enBanner.contains("Currently limiting: Claude · Weekly"))

        let zhBanner = LimitingQuotaFormatter.settingsBannerText(
            for: selection,
            orientation: .remaining,
            chinese: true
        )
        XCTAssertTrue(zhBanner.contains("当前受限：Claude · 本周"))

        let enA11y = StatusBarView.accessibilityText(
            tokens: "12.3K",
            mode: mode,
            now: anchorNow,
            chinese: false
        )
        XCTAssertTrue(enA11y.contains("limiting Claude weekly"))

        let zhA11y = StatusBarView.accessibilityText(
            tokens: "12.3K",
            mode: mode,
            now: anchorNow,
            chinese: true
        )
        XCTAssertTrue(zhA11y.contains("当前受限 Claude 本周"))
    }

    func testStatusTooltipLocalizesLimitingHeaderInEnglishAndChinese() throws {
        let claude = makeClaudeWeeklyLimiting()
        var settings = QuotaDisplaySettings.default
        settings.setStatusBarSourceMode(.autoLimiting)

        let mode = StatusBarQuotaMode.resolve(from: [claude], settings: settings, now: anchorNow)
        let selection = try XCTUnwrap(mode.limitingSelection)

        let snapshot = SnapshotBuilder.build(
            from: GraphJSON(summary: GraphJSON.Summary(totalTokens: 12300), contributions: [])
        )
        let calendar = Calendar(identifier: .gregorian)

        let enTooltip = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: nil,
            statusBarQuotas: [claude],
            activeQuotas: [claude],
            statusBarStyle: .rings,
            limitingSelection: selection,
            chinese: false,
            calendar: calendar,
            now: anchorNow
        )
        XCTAssertTrue(enTooltip.contains("Limiting: Claude · Weekly 12% left"))

        let zhTooltip = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: nil,
            statusBarQuotas: [claude],
            activeQuotas: [claude],
            statusBarStyle: .rings,
            limitingSelection: selection,
            chinese: true,
            calendar: calendar,
            now: anchorNow
        )
        XCTAssertTrue(zhTooltip.contains("当前受限：Claude · 本周 剩 12%"))
    }

    func testFrontmostAppBundleIdentifierMapping() {
        XCTAssertEqual(Store.frontmostProviderKey(forBundleIdentifier: "com.anthropic.claudefordesktop"), "claude")
        XCTAssertEqual(Store.frontmostProviderKey(forBundleIdentifier: "com.openai.codex"), "codex")
        XCTAssertEqual(Store.frontmostProviderKey(forBundleIdentifier: "COM.OPENAI.CODEX"), "codex")
        XCTAssertEqual(Store.frontmostProviderKey(forBundleIdentifier: "com.todesktop.230313mzl4w4u92"), "cursor")
        XCTAssertEqual(Store.frontmostProviderKey(forBundleIdentifier: "com.google.antigravity"), "google-one")
        XCTAssertEqual(Store.frontmostProviderKey(forBundleIdentifier: "ai.opencode.desktop"), "opencode-go")
        XCTAssertNil(Store.frontmostProviderKey(forBundleIdentifier: "com.apple.Safari"))
        XCTAssertNil(Store.frontmostProviderKey(forBundleIdentifier: "com.zmeter.app"))
        XCTAssertNil(Store.frontmostProviderKey(forBundleIdentifier: ""))
        XCTAssertNil(Store.frontmostProviderKey(forBundleIdentifier: nil))
    }

    private func makeSimpleWindowQuota(
        provider: String,
        sessionRemaining: Double,
        weeklyRemaining: Double
    ) -> ProviderQuota {
        ProviderQuota(
            provider: provider,
            plan: "Pro",
            sessionRemainingPercent: sessionRemaining,
            sessionResetsAt: anchorNow.addingTimeInterval(2 * 3600),
            sessionWindowDuration: sessionDuration,
            weeklyRemainingPercent: weeklyRemaining,
            weeklyResetsAt: anchorNow.addingTimeInterval(4 * 86400),
            weeklyWindowDuration: weeklyDuration,
            metrics: []
        )
    }

    func testFrontmostAppSwitchingFallbackAndCombinedStatusItemLayout() {
        let claude = makeClaudeWeeklyLimiting()
        let codex = makeSimpleWindowQuota(provider: "Codex", sessionRemaining: 64, weeklyRemaining: 80)
        let antigravity = makeSimpleWindowQuota(provider: "Antigravity", sessionRemaining: 90, weeklyRemaining: 55)

        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = Store(defaults: defaults, now: { [anchorNow] in anchorNow })
        let delegate = AppDelegate(store: store, now: { [anchorNow] in anchorNow })
        store.quotas = [claude, codex, antigravity]
        store.quotaSettings = QuotaDisplaySettings(
            statusBarSourceMode: .pinned,
            statusBarLayoutMode: .separateItems,
            statusBarProviderKeys: ["claude", "codex"],
            hasCustomized: true
        )

        XCTAssertTrue(delegate.usesSeparateStatusItems)

        store.setStatusBarSourceMode(.frontmostApp)
        XCTAssertFalse(delegate.usesSeparateStatusItems)
        XCTAssertEqual(store.statusBarQuotas.map(\.canonicalKey), ["claude", "codex"])

        store.handleFrontmostApplicationChanged(bundleIdentifier: "com.openai.codex")
        XCTAssertEqual(store.statusBarQuotas.map(\.canonicalKey), ["codex"])
        XCTAssertFalse(delegate.usesSeparateStatusItems)

        store.handleFrontmostApplicationChanged(bundleIdentifier: "com.google.antigravity")
        XCTAssertEqual(store.statusBarQuotas.map(\.canonicalKey), ["google-one"])

        store.handleFrontmostApplicationChanged(bundleIdentifier: "com.apple.Safari")
        XCTAssertEqual(store.statusBarQuotas.map(\.canonicalKey), ["claude", "codex"])

        store.hideQuotaProvider("codex")
        store.handleFrontmostApplicationChanged(bundleIdentifier: "com.openai.codex")
        XCTAssertEqual(store.statusBarQuotas.map(\.canonicalKey), ["claude"])

        XCTAssertEqual(StatusBarQuotaSourceMode.frontmostApp.shortTitle(chinese: false), "Frontmost App")
        XCTAssertEqual(StatusBarQuotaSourceMode.frontmostApp.shortTitle(chinese: true), "当前应用")
    }
}
