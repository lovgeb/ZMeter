import Foundation
import SwiftUI
import XCTest
@testable import ZMeterCore
@testable import ZMeterShared

final class WidgetQuotaHealthColorTests: XCTestCase {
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

    private func repositoryRootURL() -> URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    func testHealthColorThresholdsWithoutPaceForSession() {
        for scheme in [ColorScheme.dark, ColorScheme.light] {
            XCTAssertEqual(
                SharedQuotaColors.healthColor(remainingPercent: 80, isWeekly: false, colorScheme: scheme),
                SharedQuotaColors.positive(for: scheme)
            )
            XCTAssertEqual(
                SharedQuotaColors.healthColor(remainingPercent: 45, isWeekly: false, colorScheme: scheme),
                SharedQuotaColors.positive(for: scheme)
            )
            XCTAssertEqual(
                SharedQuotaColors.healthColor(remainingPercent: 44.9, isWeekly: false, colorScheme: scheme),
                SharedQuotaColors.warning(for: scheme)
            )
            XCTAssertEqual(
                SharedQuotaColors.healthColor(remainingPercent: 15, isWeekly: false, colorScheme: scheme),
                SharedQuotaColors.warning(for: scheme)
            )
            XCTAssertEqual(
                SharedQuotaColors.healthColor(remainingPercent: 14.9, isWeekly: false, colorScheme: scheme),
                SharedQuotaColors.critical(for: scheme)
            )
            XCTAssertEqual(
                SharedQuotaColors.healthColor(remainingPercent: 0, isWeekly: false, colorScheme: scheme),
                SharedQuotaColors.critical(for: scheme)
            )
            XCTAssertEqual(
                SharedQuotaColors.healthColor(remainingPercent: nil, isWeekly: false, colorScheme: scheme),
                .primary
            )
        }
    }

    func testHealthColorThresholdsWithoutPaceForWeekly() {
        for scheme in [ColorScheme.dark, ColorScheme.light] {
            XCTAssertEqual(
                SharedQuotaColors.healthColor(remainingPercent: 80, isWeekly: true, colorScheme: scheme),
                SharedQuotaColors.maintenance(for: scheme)
            )
            XCTAssertEqual(
                SharedQuotaColors.healthColor(remainingPercent: 45, isWeekly: true, colorScheme: scheme),
                SharedQuotaColors.maintenance(for: scheme)
            )
            XCTAssertEqual(
                SharedQuotaColors.healthColor(remainingPercent: 44.9, isWeekly: true, colorScheme: scheme),
                SharedQuotaColors.warning(for: scheme)
            )
            XCTAssertEqual(
                SharedQuotaColors.healthColor(remainingPercent: 15, isWeekly: true, colorScheme: scheme),
                SharedQuotaColors.warning(for: scheme)
            )
            XCTAssertEqual(
                SharedQuotaColors.healthColor(remainingPercent: 14.9, isWeekly: true, colorScheme: scheme),
                SharedQuotaColors.critical(for: scheme)
            )
            XCTAssertEqual(
                SharedQuotaColors.healthColor(remainingPercent: nil, isWeekly: true, colorScheme: scheme),
                .primary
            )
        }
    }

    func testHealthColorPaceTiersForSessionAndWeekly() {
        let hot = makePace(tier: .runningHot, paceRatio: 1.4)
        let warn = makePace(tier: .onTrack, paceRatio: 1.05)
        let onTrack = makePace(tier: .onTrack, paceRatio: 0.95)
        let spare = makePace(tier: .roomToSpare, paceRatio: 0.5)

        for scheme in [ColorScheme.dark, ColorScheme.light] {
            XCTAssertEqual(
                SharedQuotaColors.healthColor(remainingPercent: 80, pace: hot, isWeekly: false, colorScheme: scheme),
                SharedQuotaColors.critical(for: scheme)
            )
            XCTAssertEqual(
                SharedQuotaColors.healthColor(remainingPercent: 80, pace: hot, isWeekly: true, colorScheme: scheme),
                SharedQuotaColors.critical(for: scheme)
            )
            XCTAssertEqual(
                SharedQuotaColors.healthColor(remainingPercent: 80, pace: warn, isWeekly: false, colorScheme: scheme),
                SharedQuotaColors.warning(for: scheme)
            )
            XCTAssertEqual(
                SharedQuotaColors.healthColor(remainingPercent: 80, pace: warn, isWeekly: true, colorScheme: scheme),
                SharedQuotaColors.warning(for: scheme)
            )
            XCTAssertEqual(
                SharedQuotaColors.healthColor(
                    remainingPercent: 80,
                    pace: onTrack,
                    isWeekly: false,
                    colorScheme: scheme
                ),
                SharedQuotaColors.positive(for: scheme)
            )
            XCTAssertEqual(
                SharedQuotaColors.healthColor(
                    remainingPercent: 80,
                    pace: onTrack,
                    isWeekly: true,
                    colorScheme: scheme
                ),
                SharedQuotaColors.maintenance(for: scheme)
            )
            XCTAssertEqual(
                SharedQuotaColors.healthColor(remainingPercent: 80, pace: spare, isWeekly: false, colorScheme: scheme),
                SharedQuotaColors.positive(for: scheme)
            )
            XCTAssertEqual(
                SharedQuotaColors.healthColor(remainingPercent: 80, pace: spare, isWeekly: true, colorScheme: scheme),
                SharedQuotaColors.maintenance(for: scheme)
            )
        }
    }

    func testHealthColorAccentedRenderingFallsBackToPrimary() {
        let paces: [QuotaPaceAssessment?] = [
            makePace(tier: .runningHot, paceRatio: 1.4),
            makePace(tier: .onTrack, paceRatio: 1.05),
            makePace(tier: .onTrack, paceRatio: 0.9),
            makePace(tier: .roomToSpare, paceRatio: 0.5),
            nil
        ]
        let percentages: [Double?] = [5.0, 30.0, 80.0, nil]

        for scheme in [ColorScheme.dark, ColorScheme.light] {
            for isWeekly in [false, true] {
                for pace in paces {
                    for percent in percentages {
                        XCTAssertEqual(
                            SharedQuotaColors.healthColor(
                                remainingPercent: percent,
                                pace: pace,
                                isWeekly: isWeekly,
                                isFullColor: false,
                                colorScheme: scheme
                            ),
                            .primary
                        )
                    }
                }
            }
        }
    }

    func testUsageHistoryWidgetHeaderIncludesRefreshButtonAndCenterAlignment() throws {
        let repoRoot = repositoryRootURL()
        let usageHistoryURL = repoRoot.appending(path: "Sources/ZMeterWidget/ZMeterUsageHistoryWidgetView.swift")
        let usageHistorySource = try String(contentsOf: usageHistoryURL, encoding: .utf8)

        let headerStart = try XCTUnwrap(usageHistorySource.range(of: "private var headerRow: some View"))
        let barChartStart = try XCTUnwrap(usageHistorySource.range(of: "private var barChartCanvas: some View"))
        let headerBody = String(usageHistorySource[headerStart.lowerBound ..< barChartStart.lowerBound])

        XCTAssertTrue(
            headerBody.contains("HStack(alignment: .center,"),
            "Usage History headerRow should align items vertically on .center"
        )
        XCTAssertTrue(
            headerBody.contains("ZMeterWidgetRefreshButton()"),
            "Usage History headerRow should include ZMeterWidgetRefreshButton()"
        )

        let widgetRegistryURL = repoRoot.appending(path: "Sources/ZMeterWidget/ZMeterWidget.swift")
        let widgetRegistrySource = try String(contentsOf: widgetRegistryURL, encoding: .utf8)
        let expectedFamilies = "static let supportedWidgetFamilies: [WidgetFamily] = [.systemMedium, .systemLarge]"
        XCTAssertTrue(widgetRegistrySource.contains(expectedFamilies))
    }

    func testDesktopWidgetQuotaViewsUseSharedHealthColor() throws {
        let repoRoot = repositoryRootURL()
        let files = [
            "Sources/ZMeterWidget/ZMeterWidgetQuotaComponents.swift",
            "Sources/ZMeterWidget/ZMeterBurnDownWidgetView.swift",
            "Sources/ZMeterWidget/ZMeterProviderSwitcherWidgetView.swift",
            "Sources/ZMeterWidget/ZMeterExtraLargeWidgetView.swift"
        ]

        for relativePath in files {
            let source = try String(contentsOf: repoRoot.appending(path: relativePath), encoding: .utf8)
            XCTAssertTrue(
                source.contains("SharedQuotaColors.healthColor("),
                "\(relativePath) should delegate quota health coloring to SharedQuotaColors.healthColor"
            )
        }
    }
}
