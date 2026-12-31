import AppKit
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore
import ZMeterShared

final class QuotaBarStyleTests: XCTestCase {
    private func makePace(tier: QuotaPaceTier, paceRatio: Double) -> QuotaPaceAssessment {
        QuotaPaceAssessment(
            elapsedFraction: 0.5,
            remainingTimeFraction: 0.5,
            remainingFraction: 0.4,
            usedFraction: 0.6,
            timeUntilReset: 3600,
            paceRatio: paceRatio,
            tier: tier,
            projectedDepletionInterval: nil,
            projectedDepletionDate: nil,
            shortfallBeforeReset: nil,
            isExhausted: false,
            lastsUntilReset: true
        )
    }

    private func makeQuota(_ name: String, session: Double, weekly: Double) -> ProviderQuota {
        ProviderQuota(
            provider: name,
            plan: "Pro",
            sessionRemainingPercent: session,
            sessionResetsAt: nil,
            weeklyRemainingPercent: weekly,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: session, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "Weekly", remainingPercent: weekly, remainingLabel: nil, resetsAt: nil)
            ]
        )
    }

    func testBarStyleMetadataAndCodableRoundTrip() throws {
        XCTAssertEqual(StatusBarProviderStyle.allCases, [
            .rainbowRings, .progressiveRings, .monochromeRings, .bars, .monochromeBars
        ])
        XCTAssertEqual(StatusBarProviderStyle.bars.quotaStyle, .bars)
        XCTAssertEqual(StatusBarProviderStyle.monochromeBars.quotaStyle, .bars)
        XCTAssertNil(StatusBarProviderStyle.bars.ringStyle)
        XCTAssertNil(StatusBarProviderStyle.monochromeBars.ringStyle)
        XCTAssertFalse(StatusBarProviderStyle.bars.isMonochromeBars)
        XCTAssertTrue(StatusBarProviderStyle.monochromeBars.isMonochromeBars)

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for style in [StatusBarProviderStyle.bars, .monochromeBars] {
            let encoded = try encoder.encode(style)
            XCTAssertEqual(try decoder.decode(StatusBarProviderStyle.self, from: encoded), style)
        }
        XCTAssertEqual(try decoder.decode(StatusBarProviderStyle.self, from: Data("\"bars\"".utf8)), .bars)
        XCTAssertEqual(
            try decoder.decode(StatusBarProviderStyle.self, from: Data("\"monochromeBars\"".utf8)),
            .monochromeBars
        )
    }

    func testBarStyleLocalizationAndLegends() {
        XCTAssertEqual(StatusBarProviderStyle.bars.shortTitle(chinese: true), "双柱·彩色")
        XCTAssertEqual(StatusBarProviderStyle.bars.menuTitle(chinese: true), "双柱 · 彩色")
        XCTAssertEqual(StatusBarProviderStyle.monochromeBars.shortTitle(chinese: true), "双柱·单色")
        XCTAssertEqual(StatusBarProviderStyle.monochromeBars.menuTitle(chinese: true), "双柱 · 单色")

        XCTAssertEqual(StatusBarProviderStyle.bars.shortTitle(chinese: false), "Color Bars")
        XCTAssertEqual(StatusBarProviderStyle.bars.menuTitle(chinese: false), "Bars · Color")
        XCTAssertEqual(StatusBarProviderStyle.monochromeBars.shortTitle(chinese: false), "Mono Bars")
        XCTAssertEqual(StatusBarProviderStyle.monochromeBars.menuTitle(chinese: false), "Bars · Classic")

        for orientation in StatusBarQuotaOrientation.allCases {
            XCTAssertEqual(
                StatusBarProviderStyle.monochromeBars.legend(orientation: orientation, chinese: true),
                StatusBarProviderStyle.bars.legend(orientation: orientation, chinese: true)
            )
            XCTAssertEqual(
                StatusBarProviderStyle.monochromeBars.legend(orientation: orientation, chinese: false),
                StatusBarProviderStyle.bars.legend(orientation: orientation, chinese: false)
            )
        }
    }

    func testQuotaBarFillToneColorAndMonochrome() {
        let hot = makePace(tier: .runningHot, paceRatio: 1.4)
        let warn = makePace(tier: .onTrack, paceRatio: 1.02)
        let okPace = makePace(tier: .onTrack, paceRatio: 0.95)
        let spare = makePace(tier: .roomToSpare, paceRatio: 0.5)

        // Monochrome always renders .primary regardless of pace or remaining percent
        for pace in [hot, warn, okPace, spare, nil] {
            for pct in [5.0, 30.0, 80.0, nil] {
                XCTAssertEqual(QuotaBarPair.fillTone(remainingPercent: pct, pace: pace, monochrome: true), .primary)
            }
        }

        // Colored mode follows pace tier first
        XCTAssertEqual(QuotaBarPair.fillTone(remainingPercent: 80, pace: hot, monochrome: false), .critical)
        XCTAssertEqual(QuotaBarPair.fillTone(remainingPercent: 80, pace: warn, monochrome: false), .warning)
        XCTAssertEqual(QuotaBarPair.fillTone(remainingPercent: 10, pace: okPace, monochrome: false), .positive)
        XCTAssertEqual(QuotaBarPair.fillTone(remainingPercent: 10, pace: spare, monochrome: false), .positive)

        // Colored mode falls back to remaining percent thresholds when pace is absent
        XCTAssertEqual(QuotaBarPair.fillTone(remainingPercent: 14.9, pace: nil, monochrome: false), .critical)
        XCTAssertEqual(QuotaBarPair.fillTone(remainingPercent: 15.0, pace: nil, monochrome: false), .warning)
        XCTAssertEqual(QuotaBarPair.fillTone(remainingPercent: 44.9, pace: nil, monochrome: false), .warning)
        XCTAssertEqual(QuotaBarPair.fillTone(remainingPercent: 45.0, pace: nil, monochrome: false), .positive)
        XCTAssertEqual(QuotaBarPair.fillTone(remainingPercent: nil, pace: nil, monochrome: false), .primary)
    }

    func testModeHelperAndGaugeSpacingForMonochromeBars() {
        let zai = makeQuota("Z.ai", session: 85, weekly: 40)
        let colorMode = StatusBarQuotaMode.bars([zai])
        let monoMode = StatusBarQuotaMode.bars([zai], monochrome: true)

        XCTAssertEqual(colorMode.uniformStyle, .bars)
        XCTAssertEqual(colorMode.placeholderStyle, .bars)
        XCTAssertEqual(monoMode.uniformStyle, .monochromeBars)
        XCTAssertEqual(monoMode.placeholderStyle, .monochromeBars)
        XCTAssertEqual(StatusBarQuotaGauge.interItemSpacing(from: .rainbowRings, to: .monochromeBars), 3.5)
        XCTAssertEqual(StatusBarQuotaGauge.interItemSpacing(from: .monochromeBars, to: .bars), 3.5)
        XCTAssertEqual(StatusBarQuotaGauge.interItemSpacing(from: .monochromeBars, to: .monochromeBars), 3.5)
    }

    @MainActor
    func testBarStylesRenderCleanlyWithoutLayoutJump() {
        let store = Store()
        store.quotas = [
            makeQuota("Z.ai", session: 85, weekly: 40),
            makeQuota("Google One", session: 60, weekly: 12)
        ]
        let configs: [[String: StatusBarProviderStyle]] = [
            ["z.ai": .bars, "google-one": .bars],
            ["z.ai": .monochromeBars, "google-one": .monochromeBars],
            ["z.ai": .bars, "google-one": .monochromeBars]
        ]

        for appearanceName in [NSAppearance.Name.darkAqua, NSAppearance.Name.aqua] {
            var sizes: [CGSize] = []
            for overrides in configs {
                store.quotaSettings = QuotaDisplaySettings(
                    providerStyles: overrides,
                    statusBarProviderKeys: ["z.ai", "google-one"],
                    hasCustomized: true
                )
                let statusHost = NSHostingView(rootView: StatusBarView(state: store.statusBarState))
                statusHost.appearance = NSAppearance(named: appearanceName)
                statusHost.layoutSubtreeIfNeeded()
                XCTAssertGreaterThan(statusHost.fittingSize.width, 20)

                let settingsHost = NSHostingView(
                    rootView: QuotaSettingsView()
                        .environmentObjects(from: store)
                        .frame(width: ZMetrics.popoverWidth - ZMetrics.contentPadding * 2)
                )
                settingsHost.appearance = NSAppearance(named: appearanceName)
                settingsHost.layoutSubtreeIfNeeded()
                sizes.append(settingsHost.fittingSize)
            }
            for size in sizes.dropFirst() {
                XCTAssertEqual(sizes[0].width, size.width, accuracy: 0.5)
                XCTAssertEqual(sizes[0].height, size.height, accuracy: 0.5)
            }
            for style in [StatusBarProviderStyle.bars, .monochromeBars] {
                let glyphHost = NSHostingView(rootView: StatusBarStyleGlyph(style: style))
                glyphHost.appearance = NSAppearance(named: appearanceName)
                glyphHost.layoutSubtreeIfNeeded()
                XCTAssertGreaterThan(glyphHost.fittingSize.width, 8)
            }
        }
    }
}
