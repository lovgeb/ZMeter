import Foundation
import XCTest
@testable import ZMeter
import ZMeterCore
import ZMeterShared

final class StatusBarReadoutAndTooltipTests: XCTestCase {
    private func makeAnchorDate() -> Date {
        Date(timeIntervalSince1970: 1_750_000_000)
    }

    private func makeQuota(
        provider: String,
        percent: Double? = nil,
        resetsAt: Date? = nil
    ) -> ProviderQuota {
        ProviderQuota(
            provider: provider,
            plan: "Pro",
            sessionRemainingPercent: percent,
            sessionResetsAt: resetsAt,
            weeklyRemainingPercent: nil,
            weeklyResetsAt: nil,
            metrics: []
        )
    }

    func testQuotaItemReadoutParityForMissingPercentOrResetFields() {
        let now = makeAnchorDate()
        let percentOnly = makeQuota(provider: "Claude", percent: 80)
        let resetOnly = makeQuota(provider: "Codex", resetsAt: now.addingTimeInterval(2 * 3600))
        let neither = makeQuota(provider: "Z.ai")

        let pairMode = StatusBarQuotaMode.rings([percentOnly, resetOnly])
        for orientation in [StatusBarQuotaOrientation.remaining, .used] {
            for readoutMode in [StatusBarReadoutMode.percent, .resetCountdown, .percentAndReset] {
                let stacked = StatusBarView.stackedRowReadouts(
                    mode: pairMode,
                    layoutMode: .mergedStacked,
                    readoutMode: readoutMode,
                    quotaOrientation: orientation,
                    now: now
                )
                let expected = pairMode.items.map { item in
                    StatusBarView.readoutText(
                        mode: StatusBarQuotaMode(items: [item]),
                        tokens: "0",
                        readoutMode: readoutMode,
                        quotaOrientation: orientation,
                        now: now
                    ) ?? "—"
                }
                XCTAssertEqual(stacked, expected)
            }
        }

        XCTAssertEqual(
            StatusBarView.stackedRowReadouts(
                mode: pairMode, layoutMode: .mergedStacked, readoutMode: .percentAndReset, now: now
            ),
            ["80%", "2h"]
        )
        XCTAssertEqual(
            StatusBarView.stackedRowReadouts(
                mode: StatusBarQuotaMode.rings([neither, resetOnly]),
                layoutMode: .mergedStacked, readoutMode: .percentAndReset, now: now
            ),
            ["—", "2h"]
        )
        XCTAssertEqual(StatusBarView.quotaItemReadout(for: nil, readoutMode: .percent, now: now), "—")
        XCTAssertEqual(StatusBarView.quotaItemReadout(for: nil, readoutMode: .resetCountdown, now: now), "—")
        XCTAssertEqual(StatusBarView.quotaItemReadout(for: nil, readoutMode: .percentAndReset, now: now), "—")
    }

    func testQuotaItemReadoutNonQuotaModesFallbackAndReadoutTextPreservation() {
        let now = makeAnchorDate()
        let quota = makeQuota(provider: "Claude", percent: 75, resetsAt: now.addingTimeInterval(3600))
        let mode = StatusBarQuotaMode.rings([quota])

        XCTAssertNil(StatusBarView.readoutText(mode: mode, tokens: "12.3K", spend: "$12", readoutMode: .iconOnly))
        XCTAssertEqual(
            StatusBarView.readoutText(mode: mode, tokens: "12.3K", spend: "$12", readoutMode: .tokens),
            "12.3K"
        )
        XCTAssertEqual(
            StatusBarView.readoutText(mode: mode, tokens: "12.3K", spend: "$12", readoutMode: .spend),
            "$12"
        )
        XCTAssertEqual(StatusBarView.quotaItemReadout(for: mode.items.first, readoutMode: .iconOnly, now: now), "—")
        XCTAssertEqual(StatusBarView.quotaItemReadout(for: mode.items.first, readoutMode: .tokens, now: now), "—")
        XCTAssertEqual(StatusBarView.quotaItemReadout(for: mode.items.first, readoutMode: .spend, now: now), "—")
    }
}
