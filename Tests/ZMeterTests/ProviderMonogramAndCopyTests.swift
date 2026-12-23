import AppKit
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore
import ZMeterShared

final class ProviderMonogramAndCopyTests: XCTestCase {
    private func makeQuota(
        _ name: String,
        canonicalKey: String? = nil,
        plan: String = "Pro",
        session: Double? = 78,
        weekly: Double? = 62,
        metrics: [QuotaMetricItem]? = nil
    ) -> ProviderQuota {
        let resolvedMetrics = metrics ?? [
            QuotaMetricItem(label: "5h", remainingPercent: session, remainingLabel: nil, resetsAt: nil),
            QuotaMetricItem(label: "Weekly", remainingPercent: weekly, remainingLabel: nil, resetsAt: nil)
        ]
        return ProviderQuota(
            provider: name,
            canonicalKey: canonicalKey,
            plan: plan,
            sessionRemainingPercent: session,
            sessionResetsAt: nil,
            weeklyRemainingPercent: weekly,
            weeklyResetsAt: nil,
            metrics: resolvedMetrics
        )
    }

    func testCanonicalProviderMonogramLookupAndFallback() {
        XCTAssertEqual(QuotaParser.monogram(forProvider: "z.ai"), "Z")
        XCTAssertEqual(QuotaParser.monogram(forProvider: "zhipu"), "Z")
        XCTAssertEqual(QuotaParser.monogram(forProvider: "bigmodel"), "Z")
        XCTAssertEqual(QuotaParser.monogram(forProvider: "google-one"), "G")
        XCTAssertEqual(QuotaParser.monogram(forProvider: "antigravity"), "G")
        XCTAssertEqual(QuotaParser.monogram(forProvider: "claude"), "C")
        XCTAssertEqual(QuotaParser.monogram(forProvider: "anthropic"), "C")
        XCTAssertEqual(QuotaParser.monogram(forProvider: "codex"), "X")
        XCTAssertEqual(QuotaParser.monogram(forProvider: "openai-codex"), "X")
        XCTAssertEqual(QuotaParser.monogram(forProvider: "kimi"), "K")
        XCTAssertEqual(QuotaParser.monogram(forProvider: "kimi-code"), "K")
        XCTAssertEqual(QuotaParser.monogram(forProvider: "minimax"), "M")
        XCTAssertEqual(QuotaParser.monogram(forProvider: "opencode-go"), "O")
        XCTAssertEqual(QuotaParser.monogram(forProvider: "opencode"), "O")

        // Fallback uses first uppercase letter
        XCTAssertEqual(QuotaParser.monogram(forProvider: "copilot"), "C")
        XCTAssertEqual(QuotaParser.monogram(forProvider: "sakana"), "S")
        XCTAssertEqual(QuotaParser.monogram(forProvider: "  acme-ai  "), "A")
        XCTAssertEqual(QuotaParser.monogram(forProvider: ""), "")

        let codexQuota = makeQuota("Codex", canonicalKey: "codex")
        XCTAssertEqual(codexQuota.monogram, "X")
        let customQuota = makeQuota("Nova", canonicalKey: "nova")
        XCTAssertEqual(customQuota.monogram, "N")
    }

    func testClarifiedProviderStyleTitlesInEnglishAndChinese() {
        XCTAssertEqual(StatusBarProviderStyle.rainbowRings.shortTitle(chinese: false), "Segmented")
        XCTAssertEqual(StatusBarProviderStyle.progressiveRings.shortTitle(chinese: false), "Progressive")
        XCTAssertEqual(StatusBarProviderStyle.monochromeRings.shortTitle(chinese: false), "Classic")
        XCTAssertEqual(StatusBarProviderStyle.bars.shortTitle(chinese: false), "Color Bars")
        XCTAssertEqual(StatusBarProviderStyle.monochromeBars.shortTitle(chinese: false), "Mono Bars")

        XCTAssertEqual(StatusBarProviderStyle.rainbowRings.menuTitle(chinese: false), "Rings · Segmented")
        XCTAssertEqual(StatusBarProviderStyle.progressiveRings.menuTitle(chinese: false), "Rings · Progressive")
        XCTAssertEqual(StatusBarProviderStyle.monochromeRings.menuTitle(chinese: false), "Rings · Classic")
        XCTAssertEqual(StatusBarProviderStyle.bars.menuTitle(chinese: false), "Bars · Color")
        XCTAssertEqual(StatusBarProviderStyle.monochromeBars.menuTitle(chinese: false), "Bars · Classic")

        XCTAssertEqual(StatusBarProviderStyle.rainbowRings.shortTitle(chinese: true), "彩虹七段")
        XCTAssertEqual(StatusBarProviderStyle.progressiveRings.shortTitle(chinese: true), "七色累加")
        XCTAssertEqual(StatusBarProviderStyle.rainbowRings.menuTitle(chinese: true), "双环 · 彩虹七段")
        XCTAssertEqual(StatusBarProviderStyle.progressiveRings.menuTitle(chinese: true), "双环 · 七色累加")
    }

    @MainActor
    func testPlainLanguageSettingsStringsExcludeInternalCLINames() {
        XCTAssertEqual(L("POPOVER HEADER", chinese: false), "POPOVER HEADER")
        XCTAssertEqual(L("POPOVER HEADER", chinese: true), "弹窗顶部栏")
        XCTAssertEqual(L("Menu bar", chinese: false), "Menu bar")
        XCTAssertEqual(L("Menu bar", chinese: true), "状态栏")
        XCTAssertEqual(L("Popover header", chinese: false), "Popover header")
        XCTAssertEqual(L("Popover header", chinese: true), "弹窗顶部栏")

        let footerEN = L(
            "Keys are stored securely in macOS Keychain. Subscriptions are detected automatically.",
            chinese: false
        )
        let footerZH = L(
            "Keys are stored securely in macOS Keychain. Subscriptions are detected automatically.",
            chinese: true
        )
        let unavailableEN = QuotaSettingsView.unavailableProvidersFooter(["Kimi", "MiniMax"], chinese: false)
        let unavailableZH = QuotaSettingsView.unavailableProvidersFooter(["Kimi", "MiniMax"], chinese: true)

        XCTAssertEqual(unavailableEN, "Kimi · MiniMax: live quota unavailable")
        XCTAssertEqual(unavailableZH, "Kimi · MiniMax：暂无实时配额")

        for copy in [footerEN, footerZH, unavailableEN, unavailableZH] {
            XCTAssertFalse(copy.localizedCaseInsensitiveContains("tokscale"))
            XCTAssertFalse(copy.localizedCaseInsensitiveContains("omp"))
        }
    }

    @MainActor
    func testStatusTooltipSingleProviderOmitsLeftToRightOrder() {
        let snapshot = SnapshotBuilder.build(
            from: GraphJSON(summary: GraphJSON.Summary(totalTokens: 48200), contributions: [])
        )
        let zai = makeQuota("Z.ai", canonicalKey: "z.ai", session: 78, weekly: 62)

        let singleEN = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: nil,
            statusBarQuotas: [zai],
            activeQuotas: [zai],
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            chinese: false
        )
        XCTAssertFalse(singleEN.contains("Left to right:"))
        XCTAssertTrue(singleEN.contains("Menu bar"))
        XCTAssertFalse(singleEN.contains("Popover header"))
    }

    @MainActor
    func testStatusTooltipMultiProviderPrintsOrderAndSeparatesGroups() throws {
        let snapshot = SnapshotBuilder.build(
            from: GraphJSON(summary: GraphJSON.Summary(totalTokens: 48200), contributions: [])
        )
        let zai = makeQuota("Z.ai", canonicalKey: "z.ai", session: 78, weekly: 62)
        let google = makeQuota("Google One", canonicalKey: "google-one", session: 42, weekly: 85)
        let copilot = makeQuota(
            "Copilot",
            canonicalKey: "copilot",
            plan: "",
            session: nil,
            weekly: nil,
            metrics: [QuotaMetricItem(label: "Monthly", remainingPercent: 74, remainingLabel: nil, resetsAt: nil)]
        )

        let multiEN = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: nil,
            statusBarQuotas: [zai, google],
            activeQuotas: [zai, google, copilot],
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            chinese: false
        )
        XCTAssertTrue(multiEN.contains("Left to right: Z.ai → Google One"))
        XCTAssertTrue(multiEN.contains("Menu bar"))
        XCTAssertTrue(multiEN.contains("Popover header"))
        let menuBar = try XCTUnwrap(multiEN.range(of: "Menu bar"))
        let zaiRange = try XCTUnwrap(multiEN.range(of: "Z.ai · Pro"))
        let popover = try XCTUnwrap(multiEN.range(of: "Popover header"))
        let copilotRange = try XCTUnwrap(multiEN.range(of: "Copilot"))
        XCTAssertLessThan(menuBar.lowerBound, zaiRange.lowerBound)
        XCTAssertLessThan(zaiRange.lowerBound, popover.lowerBound)
        XCTAssertLessThan(popover.lowerBound, copilotRange.lowerBound)

        let multiZH = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: nil,
            statusBarQuotas: [zai, google],
            activeQuotas: [zai, google, copilot],
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            chinese: true
        )
        XCTAssertTrue(multiZH.contains("从左到右：Z.ai → Google One"))
        XCTAssertTrue(multiZH.contains("状态栏"))
        XCTAssertTrue(multiZH.contains("弹窗顶部栏"))
    }

    @MainActor
    func testMultiProviderRingGaugePreservesCompactFootprint() {
        let zai = makeQuota("Z.ai", canonicalKey: "z.ai", session: 78, weekly: 62)
        let google = makeQuota("Google One", canonicalKey: "google-one", session: 42, weekly: 85)
        let mode = StatusBarQuotaMode.rings([zai, google], style: .rainbowSegments)

        let host = NSHostingView(rootView: StatusBarQuotaGauge(mode: mode))
        host.layoutSubtreeIfNeeded()
        // Two 16pt rings + 2.5pt spacing = 34.5pt width, 16pt height
        XCTAssertEqual(host.fittingSize.width, 34.5, accuracy: 0.5)
        XCTAssertEqual(host.fittingSize.height, 16.0, accuracy: 0.5)
    }

    @MainActor
    func testMultiProviderBarGaugeMonogramStaysNarrowerThanCompactRing() {
        let zai = makeQuota("Z.ai", canonicalKey: "z.ai", session: 78, weekly: 62)
        let google = makeQuota("Google One", canonicalKey: "google-one", session: 42, weekly: 85)

        let singlePairHost = NSHostingView(
            rootView: QuotaBarPair(session: 78, weekly: 62, monogram: "M")
        )
        singlePairHost.layoutSubtreeIfNeeded()
        // 5.0pt monogram + 1.0pt gap + 7.5pt bar pair = 13.5pt (< 16pt compact ring)
        XCTAssertEqual(singlePairHost.fittingSize.width, 13.5, accuracy: 0.5)
        XCTAssertLessThan(singlePairHost.fittingSize.width, 16.0)

        let twoBarsHost = NSHostingView(
            rootView: StatusBarQuotaGauge(mode: StatusBarQuotaMode.bars([zai, google]))
        )
        twoBarsHost.layoutSubtreeIfNeeded()
        let twoRingsHost = NSHostingView(
            rootView: StatusBarQuotaGauge(mode: StatusBarQuotaMode.rings([zai, google], style: .rainbowSegments))
        )
        twoRingsHost.layoutSubtreeIfNeeded()
        XCTAssertLessThan(twoBarsHost.fittingSize.width, twoRingsHost.fittingSize.width)
    }
}
