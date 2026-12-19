import AppKit
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore
import ZMeterShared

final class QuotaRingOrientationTests: XCTestCase {
    private let gap = 0.024
    private let slot = 1.0 / Double(QuotaRings.dayCount)

    func testRainbowSegmentSpecsUsedModeComplementsRemaining() {
        for invalid in [nil, Double.nan, Double.infinity, -Double.infinity] as [Double?] {
            let specs = QuotaRings.rainbowSegmentSpecs(weeklyPercent: invalid, gap: gap, orientation: .used)
            XCTAssertEqual(specs.count, 7)
            XCTAssertTrue(specs.allSatisfy { $0.activeFraction == 0 })
        }

        // 100% remaining -> 0% used
        XCTAssertTrue(
            QuotaRings.rainbowSegmentSpecs(weeklyPercent: 100, gap: gap, orientation: .used)
                .allSatisfy { $0.activeFraction == 0 }
        )
        // 0% remaining -> 100% used
        XCTAssertTrue(
            QuotaRings.rainbowSegmentSpecs(weeklyPercent: 0, gap: gap, orientation: .used)
                .allSatisfy { $0.activeFraction == 1.0 }
        )

        // 99% remaining -> 1% used keeps 0.18 spark on Violet (segment 6)
        let onePctUsed = QuotaRings.rainbowSegmentSpecs(weeklyPercent: 99, gap: gap, orientation: .used)
        XCTAssertEqual(onePctUsed[6].activeFraction, 0.18, accuracy: 1e-6)
        XCTAssertTrue(onePctUsed.prefix(6).allSatisfy { $0.activeFraction == 0 })

        // 600/7 % remaining -> 1/7 used lights strictly segment 6 (Violet)
        let oneSeventhUsed = QuotaRings.rainbowSegmentSpecs(
            weeklyPercent: 600.0 / 7.0, gap: gap, orientation: .used
        )
        XCTAssertEqual(oneSeventhUsed[6].activeFraction, 1.0, accuracy: 1e-6)
        XCTAssertTrue(oneSeventhUsed.prefix(6).allSatisfy { $0.activeFraction == 0 })

        // 50% remaining: remaining lights 0..2 + half 3; used lights 4..6 + half 3
        let halfRem = QuotaRings.rainbowSegmentSpecs(weeklyPercent: 50, gap: gap, orientation: .remaining)
        let halfUsed = QuotaRings.rainbowSegmentSpecs(weeklyPercent: 50, gap: gap, orientation: .used)
        XCTAssertEqual(halfRem.prefix(3).map(\.activeFraction), [1, 1, 1])
        XCTAssertEqual(halfRem[3].activeFraction, 0.5, accuracy: 1e-6)
        XCTAssertEqual(halfRem.suffix(3).map(\.activeFraction), [0, 0, 0])
        XCTAssertEqual(halfUsed.prefix(3).map(\.activeFraction), [0, 0, 0])
        XCTAssertEqual(halfUsed[3].activeFraction, 0.5, accuracy: 1e-6)
        XCTAssertEqual(halfUsed.suffix(3).map(\.activeFraction), [1, 1, 1])
    }

    func testProgressiveRemainingSpecsAndDispatcher() {
        for invalid in [nil, Double.nan, Double.infinity, -Double.infinity] as [Double?] {
            let state = QuotaRings.progressiveSpecs(weeklyPercent: invalid, orientation: .remaining)
            XCTAssertEqual(state.unusedEnd, 0.0)
            XCTAssertTrue(state.segments.isEmpty)
        }

        XCTAssertTrue(
            QuotaRings.progressiveSpecs(weeklyPercent: 0, orientation: .remaining).segments.isEmpty
        )
        XCTAssertTrue(
            QuotaRings.progressiveSpecs(weeklyPercent: -10, orientation: .remaining).segments.isEmpty
        )

        let oneSeventh = QuotaRings.progressiveSpecs(weeklyPercent: 100.0 / 7.0, orientation: .remaining)
        XCTAssertEqual(oneSeventh.segments.map(\.colorIndex), [0])
        XCTAssertEqual(oneSeventh.segments[0].start, 0.0, accuracy: 1e-6)
        XCTAssertEqual(oneSeventh.segments[0].end, slot, accuracy: 1e-6)

        let half = QuotaRings.progressiveSpecs(weeklyPercent: 50, orientation: .remaining)
        XCTAssertEqual(half.unusedEnd, 0.5, accuracy: 1e-6)
        XCTAssertEqual(half.segments.map(\.colorIndex), [0, 1, 2, 3])
        XCTAssertEqual(half.segments[3].end, 0.5, accuracy: 1e-6)

        let full = QuotaRings.progressiveSpecs(weeklyPercent: 150, orientation: .remaining)
        XCTAssertEqual(full.segments.map(\.colorIndex), Array(0 ..< 7))
        XCTAssertEqual(full.segments.last?.end ?? -1, 1.0, accuracy: 1e-6)

        // Dispatcher in .used mode matches progressiveUsedSpecs exactly
        XCTAssertEqual(
            QuotaRings.progressiveSpecs(weeklyPercent: 50, orientation: .used),
            QuotaRings.progressiveUsedSpecs(weeklyPercent: 50)
        )
        XCTAssertEqual(
            QuotaRings.progressiveSpecs(weeklyPercent: 100, orientation: .used).segments,
            []
        )
    }

    @MainActor
    func testAllRingStylesRenderAcrossOrientationsAndAppearances() {
        let store = Store()
        store.quotas = [
            ProviderQuota(
                provider: "Z.ai", plan: "GLM",
                sessionRemainingPercent: 70, sessionResetsAt: nil,
                weeklyRemainingPercent: 50, weeklyResetsAt: nil,
                metrics: [
                    QuotaMetricItem(label: "5h", remainingPercent: 70, remainingLabel: nil, resetsAt: nil),
                    QuotaMetricItem(label: "Weekly", remainingPercent: 50, remainingLabel: nil, resetsAt: nil)
                ]
            )
        ]

        for appearanceName in [NSAppearance.Name.darkAqua, NSAppearance.Name.aqua] {
            for ringStyle in StatusBarRingStyle.allCases {
                for orientation in StatusBarQuotaOrientation.allCases {
                    let ringHost = NSHostingView(
                        rootView: QuotaRings(
                            session: 70, weekly: 50, ringStyle: ringStyle, quotaOrientation: orientation
                        ).frame(width: 17, height: 17)
                    )
                    ringHost.appearance = NSAppearance(named: appearanceName)
                    ringHost.layoutSubtreeIfNeeded()
                    XCTAssertGreaterThan(ringHost.fittingSize.width, 10)

                    store.quotaSettings = QuotaDisplaySettings(
                        statusBarStyle: .rings,
                        ringStyle: ringStyle,
                        quotaOrientation: orientation,
                        statusBarProviderKeys: ["z.ai"],
                        hasCustomized: true
                    )
                    let barHost = NSHostingView(rootView: StatusBarView(state: store.statusBarState))
                    barHost.appearance = NSAppearance(named: appearanceName)
                    barHost.layoutSubtreeIfNeeded()
                    XCTAssertGreaterThan(barHost.fittingSize.width, 20)
                }
            }
        }
    }
}
