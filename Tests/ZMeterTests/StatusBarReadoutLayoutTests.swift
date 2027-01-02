import XCTest
@testable import ZMeter
import ZMeterCore

final class StatusBarReadoutLayoutTests: XCTestCase {
    func testLegacyReadoutModeDecodingAndCustomLayoutRoundTrip() throws {
        let legacyJSON = Data(#"{"statusBarStyle":"rings","readoutMode":"percentAndReset"}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(QuotaDisplaySettings.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.readoutMode, .percentAndReset)
        XCTAssertNil(decodedLegacy.readoutLayout)
        XCTAssertEqual(
            decodedLegacy.effectiveReadoutLayout,
            StatusBarReadoutLayout.preset(for: .percentAndReset)
        )
        XCTAssertEqual(decodedLegacy.effectiveReadoutLayout.matchingReadoutMode, .percentAndReset)

        XCTAssertEqual(StatusBarReadoutLayout(tokens: []).tokens, [.gauge])
        XCTAssertEqual(StatusBarReadoutLayout(tokens: [.separator(.dot), .separator(.pipe)]).tokens, [.gauge])
        XCTAssertEqual(
            StatusBarReadoutLayout(tokens: [
                .separator(.dot), .sessionPercent, .separator(.pipe), .separator(.slash), .weeklyPercent,
                .separator(.space)
            ]).tokens,
            [.sessionPercent, .separator(.pipe), .weeklyPercent]
        )

        var customSettings = QuotaDisplaySettings.default
        let customLayout = StatusBarReadoutLayout(tokens: [
            .gauge, .sessionPercent, .separator(.dot), .weeklyPercent, .separator(.pipe), .paceETA
        ])
        customSettings.setReadoutLayout(customLayout)
        customSettings.setProviderReadoutLayout(.preset(for: .spend), forProvider: "Codex")
        let encoded = try JSONEncoder().encode(customSettings)
        let roundTripped = try JSONDecoder().decode(QuotaDisplaySettings.self, from: encoded)
        XCTAssertEqual(roundTripped.effectiveReadoutLayout, customLayout)
        XCTAssertNil(roundTripped.effectiveReadoutLayout.matchingReadoutMode)
        XCTAssertEqual(roundTripped.customReadoutLayout(forProvider: "codex"), .preset(for: .spend))
        XCTAssertEqual(roundTripped.resolvedReadoutLayout(forProvider: "claude"), customLayout)
        XCTAssertEqual(roundTripped.resolvedReadoutLayout(forProvider: "codex"), .preset(for: .spend))
    }

    func testMultiTokenFormattingWithPaceETAAndCustomSeparators() {
        let now = makeAnchorDate()
        let quota = ProviderQuota(
            provider: "Claude",
            plan: "Max",
            sessionRemainingPercent: 50,
            sessionResetsAt: now.addingTimeInterval(2 * 3600 + 30 * 60),
            sessionWindowDuration: QuotaWindowDuration.session,
            weeklyRemainingPercent: 42,
            weeklyResetsAt: now.addingTimeInterval(3 * 86400),
            weeklyWindowDuration: QuotaWindowDuration.weekly,
            metrics: []
        )
        let mode = StatusBarQuotaMode.rings([quota])
        let layout = StatusBarReadoutLayout(tokens: [
            .gauge, .sessionPercent, .separator(.dot), .weeklyPercent,
            .separator(.pipe), .paceETA, .separator(.slash), .resetClock
        ])
        let context = StatusBarTokenEvaluationContext(tokens: "18.2K", spend: "$4.50", now: now)
        let rendered = StatusBarView.readoutText(mode: mode, readoutLayout: layout, context: context)
        XCTAssertEqual(rendered, "50% · 42% | 2h 30m / 2h30m")

        let textOnlyLayout = StatusBarReadoutLayout(tokens: [.tokens, .separator(.space), .spend])
        XCTAssertFalse(textOnlyLayout.includesGauge)
        XCTAssertEqual(
            StatusBarView.readoutText(mode: mode, readoutLayout: textOnlyLayout, context: context),
            "18.2K $4.50"
        )
    }

    func testMissingMetricFallbackAndSeparatorCollapsing() {
        let now = makeAnchorDate()
        let partialQuota = makeQuota(provider: "Claude", percent: 78)
        let layout = StatusBarReadoutLayout(tokens: [
            .gauge, .weeklyPercent, .separator(.dot), .sessionPercent,
            .separator(.pipe), .paceETA, .separator(.slash), .resetClock
        ])
        let context = StatusBarTokenEvaluationContext(now: now)
        XCTAssertEqual(
            StatusBarView.readoutText(
                mode: StatusBarQuotaMode.rings([partialQuota]),
                readoutLayout: layout,
                context: context
            ),
            "78%"
        )

        let emptyQuota = makeQuota(provider: "Z.ai")
        XCTAssertEqual(
            StatusBarView.readoutText(
                mode: StatusBarQuotaMode.rings([emptyQuota]),
                readoutLayout: layout,
                context: context
            ),
            "—"
        )

        let iconOnly = StatusBarContent(
            mode: StatusBarQuotaMode.rings([partialQuota]),
            formattedTodayTokens: "12K",
            readoutLayout: StatusBarReadoutLayout(tokens: [.gauge]),
            statusBarNow: now
        )
        XCTAssertNil(iconOnly.readoutText)
        XCTAssertTrue(iconOnly.showsGauge)

        let textOnly = StatusBarContent(
            mode: StatusBarQuotaMode.rings([partialQuota]),
            formattedTodayTokens: "12K",
            readoutLayout: StatusBarReadoutLayout(tokens: [.sessionPercent]),
            statusBarNow: now
        )
        XCTAssertEqual(textOnly.readoutText, "78%")
        XCTAssertFalse(textOnly.showsGauge)
    }

    func testSeparateItemGlobalTokenFiltering() {
        let now = makeAnchorDate()
        let claude = makeQuota(
            provider: "Claude",
            percent: 72,
            sessionResetsAt: now.addingTimeInterval(2 * 3600),
            weeklyPercent: 55
        )
        let codex = makeQuota(
            provider: "Codex",
            percent: 34,
            sessionResetsAt: now.addingTimeInterval(45 * 60),
            weeklyPercent: 80
        )
        let mode = StatusBarQuotaMode.rings([claude, codex])
        let globalLayout = StatusBarReadoutLayout(tokens: [
            .gauge, .sessionPercent, .separator(.dot), .tokens, .separator(.dot), .spend
        ])
        let codexOverride = StatusBarReadoutLayout(tokens: [
            .gauge, .sessionPercent, .separator(.slash), .weeklyPercent
        ])
        let content = StatusBarContent(
            mode: mode, layoutMode: .separateItems, formattedTodayTokens: "12K",
            formattedSpendReadout: "$3", readoutLayout: globalLayout,
            providerReadoutLayouts: ["codex": codexOverride], statusBarNow: now
        )
        XCTAssertEqual(
            content.sliced(for: mode.items[0], showMonogram: true, includeGlobalReadout: true).readoutText,
            "72% · 12K · $3"
        )
        XCTAssertEqual(
            content.sliced(for: mode.items[0], showMonogram: true, includeGlobalReadout: false).readoutText,
            "72%"
        )
        XCTAssertEqual(
            content.sliced(for: mode.items[1], showMonogram: true, includeGlobalReadout: false).readoutText,
            "34% / 80%"
        )
    }

    func testStackedRowReadoutsWithPerProviderOverrides() {
        let now = makeAnchorDate()
        let claude = makeQuota(
            provider: "Claude",
            percent: 72,
            sessionResetsAt: now.addingTimeInterval(2 * 3600),
            weeklyPercent: 55
        )
        let codex = makeQuota(
            provider: "Codex",
            percent: 34,
            sessionResetsAt: now.addingTimeInterval(45 * 60),
            weeklyPercent: 80
        )
        let mode = StatusBarQuotaMode.rings([claude, codex])
        let context = StatusBarTokenEvaluationContext(tokens: "5K", spend: "$2", now: now)
        let dualPercent = StatusBarReadoutLayout(tokens: [.gauge, .sessionPercent, .separator(.slash), .weeklyPercent])
        let claudeOverride = StatusBarReadoutLayout(tokens: [.gauge, .sessionPercent, .separator(.pipe), .resetClock])
        let globalLayout = StatusBarReadoutLayout(tokens: [.gauge, .sessionPercent, .separator(.dot), .tokens])
        XCTAssertEqual(
            StatusBarView.stackedRowReadouts(
                mode: mode, layoutMode: .mergedStacked, readoutLayout: dualPercent,
                providerReadoutLayouts: ["claude": claudeOverride], context: context
            ),
            ["72% | 2h", "34% / 80%"]
        )
        XCTAssertNil(
            StatusBarView.stackedRowReadouts(
                mode: mode, layoutMode: .mergedStacked, readoutLayout: globalLayout, context: context
            )
        )
    }

    func testSpendAccessibilityAndPortablePreferencesInspectTokenLayout() {
        var settings = QuotaDisplaySettings.default
        settings.setReadoutLayout(StatusBarReadoutLayout(tokens: [.gauge, .sessionPercent, .separator(.dot), .spend]))
        let summary = SpendBudgetFormatter.menuBarAccessibilitySummary(
            todaySpendUSD: 12.5,
            monthSpendUSD: nil,
            settings: settings,
            chinese: false
        )
        XCTAssertEqual(summary, "today spend $12.50")

        let current = QuotaDisplaySettings.default
        var incoming = QuotaDisplaySettings.default
        incoming.setReadoutLayout(
            StatusBarReadoutLayout(tokens: [.gauge, .sessionPercent, .separator(.pipe), .weeklyPercent])
        )
        let bundle = PortablePreferencesBundle(quotaSettings: incoming, subscriptions: [:])
        let preview = PortablePreferencesImportPreview(
            fileURL: URL(filePath: "/tmp/backup.json"),
            bundle: bundle,
            currentSettings: current,
            currentSubscriptions: [:]
        )
        XCTAssertEqual(preview.displayChangeCount, 1)
    }

    @MainActor
    func testCountdownTimerActivatesForCustomResetClockAndPaceETALayouts() throws {
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let anchor = makeAnchorDate()
        let store = Store(defaults: defaults, now: { anchor })
        store.quotas = [makeQuota(percent: 50, sessionResetsAt: anchor.addingTimeInterval(2 * 3600 + 25))]

        var settings = QuotaDisplaySettings(
            readoutMode: .tokens,
            statusBarProviderKeys: ["z.ai"],
            hasCustomized: true,
            refreshInterval: .manual
        )
        store.quotaSettings = settings
        XCTAssertFalse(store.hasScheduledReadoutCountdownTimer)

        settings.setReadoutLayout(StatusBarReadoutLayout(tokens: [
            .gauge, .sessionPercent, .separator(.dot), .resetClock
        ]))
        store.quotaSettings = settings
        XCTAssertTrue(store.hasScheduledReadoutCountdownTimer)
        XCTAssertEqual(try XCTUnwrap(store.scheduledCountdownDelay), 25, accuracy: 0.001)

        settings.setResetTimeDisplayStyle(.clockTime)
        settings.setReadoutLayout(StatusBarReadoutLayout(tokens: [.gauge, .sessionPercent, .separator(.dot), .paceETA]))
        store.quotaSettings = settings
        XCTAssertTrue(store.quotaSettings.showsLiveResetCountdownInStatusBar)
        XCTAssertTrue(store.hasScheduledReadoutCountdownTimer)

        var overrideSettings = QuotaDisplaySettings(
            readoutMode: .tokens,
            statusBarProviderKeys: ["z.ai"],
            hasCustomized: true,
            refreshInterval: .manual
        )
        overrideSettings.setProviderReadoutLayout(.preset(for: .resetCountdown), forProvider: "z.ai")
        store.quotaSettings = overrideSettings
        XCTAssertTrue(store.quotaSettings.showsLiveResetCountdownInStatusBar)
        XCTAssertTrue(store.hasScheduledReadoutCountdownTimer)
    }
}

private extension StatusBarReadoutLayoutTests {
    func makeAnchorDate() -> Date {
        Date(timeIntervalSince1970: 1_760_000_000)
    }

    func makeIsolatedDefaults() throws -> (UserDefaults, String) {
        let suiteName = "com.zmeter.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    func makeQuota(
        provider: String = "Z.ai",
        percent: Double? = nil,
        sessionResetsAt: Date? = nil,
        weeklyPercent: Double? = nil
    ) -> ProviderQuota {
        ProviderQuota(
            provider: provider,
            plan: "Pro",
            sessionRemainingPercent: percent,
            sessionResetsAt: sessionResetsAt,
            weeklyRemainingPercent: weeklyPercent,
            weeklyResetsAt: nil,
            metrics: []
        )
    }
}
