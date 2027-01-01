import Foundation
import XCTest
@testable import ZMeter
import ZMeterCore
import ZMeterShared

final class StatusBarLayoutDeduplicationTests: XCTestCase {
    private func makeAnchorDate() -> Date {
        Date(timeIntervalSince1970: 1_750_000_000)
    }

    private func makeIsolatedDefaults() throws -> (UserDefaults, String) {
        let suiteName = "com.zmeter.tests.layout-dedup.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    private func makeSampleQuotas(anchor: Date) -> [ProviderQuota] {
        [
            ProviderQuota(
                provider: "Claude", plan: "Max", sessionRemainingPercent: 72,
                sessionResetsAt: anchor.addingTimeInterval(2 * 3600), weeklyRemainingPercent: 55,
                weeklyResetsAt: nil, metrics: []
            ),
            ProviderQuota(
                provider: "Codex", plan: "Pro", sessionRemainingPercent: 45,
                sessionResetsAt: anchor.addingTimeInterval(90 * 60), weeklyRemainingPercent: 70,
                weeklyResetsAt: nil, metrics: []
            ),
            ProviderQuota(
                provider: "Gemini", plan: "Pro", sessionRemainingPercent: 88,
                sessionResetsAt: anchor.addingTimeInterval(3 * 3600), weeklyRemainingPercent: 90,
                weeklyResetsAt: nil, metrics: []
            )
        ]
    }

    func testStatusBarContentSlicingDeduplicatesGlobalReadoutsOnly() {
        let now = makeAnchorDate()
        let quotas = makeSampleQuotas(anchor: now)
        let mode = StatusBarQuotaMode(items: [
            StatusBarQuotaItem(quota: quotas[0], style: .rainbowRings),
            StatusBarQuotaItem(quota: quotas[1], style: .bars)
        ])

        for globalReadout in [StatusBarReadoutMode.tokens, .spend] {
            let content = StatusBarContent(
                mode: mode,
                layoutMode: .separateItems,
                formattedTodayTokens: "123.5K",
                formattedSpendReadout: "$12.40",
                readoutMode: globalReadout,
                statusBarNow: now
            )
            let primary = content.sliced(for: mode.items[0], showMonogram: true, includeGlobalReadout: true)
            let secondary = content.sliced(for: mode.items[1], showMonogram: true, includeGlobalReadout: false)

            let expectedText = globalReadout == .tokens ? "123.5K" : "$12.40"
            XCTAssertEqual(primary.readoutText, expectedText)
            XCTAssertNil(secondary.readoutText)
            XCTAssertTrue(primary.showsMonogramForSingleItem)
            XCTAssertTrue(secondary.showsMonogramForSingleItem)
        }

        for perProviderReadout in [StatusBarReadoutMode.percent, .resetCountdown, .percentAndReset] {
            let content = StatusBarContent(
                mode: mode,
                layoutMode: .separateItems,
                formattedTodayTokens: "123.5K",
                formattedSpendReadout: "$12.40",
                readoutMode: perProviderReadout,
                statusBarNow: now
            )
            let primary = content.sliced(for: mode.items[0], showMonogram: true, includeGlobalReadout: true)
            let secondary = content.sliced(for: mode.items[1], showMonogram: true, includeGlobalReadout: false)

            XCTAssertNotNil(primary.readoutText)
            XCTAssertNotNil(secondary.readoutText)
            XCTAssertNotEqual(primary.readoutText, secondary.readoutText)
        }
    }

    @MainActor
    func testSeparateStatusItemsAttachGlobalReadoutOnceAcrossThreeProviders() throws {
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let anchor = makeAnchorDate()

        let store = Store(defaults: defaults, now: { anchor })
        store.quotas = makeSampleQuotas(anchor: anchor)
        store.quotaSettings = QuotaDisplaySettings(
            statusBarLayoutMode: .separateItems,
            readoutMode: .spend,
            statusBarProviderKeys: ["claude", "codex", "gemini"],
            hasCustomized: true,
            refreshInterval: .manual
        )
        let delegate = AppDelegate(store: store, now: { anchor }, activateApp: {})
        store.onUpdate = { [weak delegate] in delegate?.updateTitle() }
        delegate.setupStatusItem()
        defer { delegate.removeAllStatusItems() }

        XCTAssertEqual(delegate.providerStatusItemOrder, ["claude", "codex", "gemini"])
        XCTAssertNotNil(delegate.providerStatusItems["claude"]?.state.content.readoutText)
        XCTAssertNil(delegate.providerStatusItems["codex"]?.state.content.readoutText)
        XCTAssertNil(delegate.providerStatusItems["gemini"]?.state.content.readoutText)

        store.setStatusBarReadoutMode(.tokens)
        XCTAssertNotNil(delegate.providerStatusItems["claude"]?.state.content.readoutText)
        XCTAssertNil(delegate.providerStatusItems["codex"]?.state.content.readoutText)
        XCTAssertNil(delegate.providerStatusItems["gemini"]?.state.content.readoutText)

        store.setStatusBarReadoutMode(.percentAndReset)
        XCTAssertEqual(delegate.providerStatusItems["claude"]?.state.content.readoutText, "72% · 2h")
        XCTAssertEqual(delegate.providerStatusItems["codex"]?.state.content.readoutText, "45% · 1h30m")
        XCTAssertEqual(delegate.providerStatusItems["gemini"]?.state.content.readoutText, "88% · 3h")
    }

    func testStatusBarLayoutResolutionRules() {
        let separateAuto = StatusBarLayoutMode.separateItems.resolve(
            shownCount: 2, sourceMode: .autoLimiting, readoutMode: .spend
        )
        XCTAssertEqual(separateAuto.effectiveMode, .mergedHorizontal)
        XCTAssertEqual(separateAuto.fallbackReason, .autoLimitingActive)

        let separateFrontmost = StatusBarLayoutMode.separateItems.resolve(
            shownCount: 2, sourceMode: .frontmostApp, readoutMode: .percent
        )
        XCTAssertEqual(separateFrontmost.effectiveMode, .mergedHorizontal)
        XCTAssertEqual(separateFrontmost.fallbackReason, .frontmostAppActive)

        let separateActive = StatusBarLayoutMode.separateItems.resolve(
            shownCount: 3, sourceMode: .pinned, readoutMode: .spend
        )
        XCTAssertEqual(separateActive.effectiveMode, .separateItems)
        XCTAssertNil(separateActive.fallbackReason)

        for count in [1, 3] {
            let stackedCount = StatusBarLayoutMode.mergedStacked.resolve(
                shownCount: count, sourceMode: .pinned, readoutMode: .percent
            )
            XCTAssertEqual(stackedCount.effectiveMode, .mergedHorizontal)
            XCTAssertEqual(stackedCount.fallbackReason, .stackedRequiresTwoProviders(currentCount: count))
        }

        for readout in [StatusBarReadoutMode.iconOnly, .tokens, .spend] {
            let stackedReadout = StatusBarLayoutMode.mergedStacked.resolve(
                shownCount: 2, sourceMode: .pinned, readoutMode: readout
            )
            XCTAssertEqual(stackedReadout.effectiveMode, .mergedHorizontal)
            XCTAssertEqual(stackedReadout.fallbackReason, .stackedRequiresPerProviderReadout(readout))
        }

        let stackedActive = StatusBarLayoutMode.mergedStacked.resolve(
            shownCount: 2, sourceMode: .pinned, readoutMode: .percentAndReset
        )
        XCTAssertEqual(stackedActive.effectiveMode, .mergedStacked)
        XCTAssertNil(stackedActive.fallbackReason)
    }

    private func assertFallbackNotice(
        _ resolution: StatusBarLayoutResolution,
        expectedEN: String,
        expectedZH: String
    ) {
        XCTAssertEqual(QuotaSettingsView.layoutFallbackNotice(for: resolution, chinese: false), expectedEN)
        XCTAssertEqual(QuotaSettingsView.layoutFallbackNotice(for: resolution, chinese: true), expectedZH)
    }

    func testStatusBarLayoutFallbackNoticesLocalized() {
        assertFallbackNotice(
            StatusBarLayoutMode.separateItems.resolve(shownCount: 2, sourceMode: .autoLimiting, readoutMode: .spend),
            expectedEN: "Showing Merged — Auto-Limiting is active",
            expectedZH: "当前显示合并布局 — 已启用自动限额"
        )
        assertFallbackNotice(
            StatusBarLayoutMode.separateItems.resolve(shownCount: 2, sourceMode: .frontmostApp, readoutMode: .percent),
            expectedEN: "Showing Merged — Frontmost App is active",
            expectedZH: "当前显示合并布局 — 已启用当前应用模式"
        )
        assertFallbackNotice(
            StatusBarLayoutMode.mergedStacked.resolve(shownCount: 3, sourceMode: .pinned, readoutMode: .percent),
            expectedEN: "Showing Merged — Stacked requires 2 providers",
            expectedZH: "当前显示合并布局 — 堆叠需要 2 个服务"
        )
        assertFallbackNotice(
            StatusBarLayoutMode.mergedStacked.resolve(shownCount: 2, sourceMode: .pinned, readoutMode: .iconOnly),
            expectedEN: "Showing Merged — Stacked is unavailable with Icon readout",
            expectedZH: "当前显示合并布局 — 仅图标模式不支持堆叠"
        )
        assertFallbackNotice(
            StatusBarLayoutMode.mergedStacked.resolve(shownCount: 2, sourceMode: .pinned, readoutMode: .spend),
            expectedEN: "Showing Merged — Stacked requires a per-provider readout (%, Reset, or % · Reset)",
            expectedZH: "当前显示合并布局 — 堆叠需要按服务显示读数（%、重置或 % · 重置）"
        )

        let noFallback = StatusBarLayoutMode.mergedStacked.resolve(
            shownCount: 2, sourceMode: .pinned, readoutMode: .percent
        )
        XCTAssertNil(QuotaSettingsView.layoutFallbackNotice(for: noFallback, chinese: false))
    }
}
