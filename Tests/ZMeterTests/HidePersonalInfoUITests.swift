import AppKit
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
@testable import ZMeterShared

final class HidePersonalInfoUITests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_770_000_000)

    private func makeSampleQuotas() -> [ProviderQuota] {
        [
            HidePersonalInfoTests.makeQuota(
                provider: "Claude", canonicalKey: "claude", accountKey: "claude", accountLabel: "Work", plan: "Max 20x"
            ),
            HidePersonalInfoTests.makeQuota(
                provider: "Claude",
                canonicalKey: "claude",
                accountKey: "claude::personal",
                accountLabel: "Personal",
                plan: "Pro"
            )
        ]
    }

    func testDashboardOtherQuotaTooltipRedaction() {
        let allQuotas = makeSampleQuotas()
        let claudeWork = allQuotas[0]

        let unredacted = DashboardView.otherQuotaTooltip(
            claudeWork, allQuotas: allQuotas, hidePersonalInfo: false, now: fixedNow, chinese: false
        )
        XCTAssertTrue(unredacted.contains("Claude (Work) · Max 20x"))

        let redacted = DashboardView.otherQuotaTooltip(
            claudeWork, allQuotas: allQuotas, hidePersonalInfo: true, now: fixedNow, chinese: false
        )
        XCTAssertTrue(redacted.contains("Claude #1"))
        XCTAssertFalse(redacted.contains("Work"))
        XCTAssertFalse(redacted.contains("Max 20x"))
    }

    func testStatusBarAccessibilityRedaction() {
        let allQuotas = makeSampleQuotas()
        let claudeWork = allQuotas[0]
        let limiting = LimitingQuotaSelection(
            providerKey: claudeWork.accountKey,
            providerName: claudeWork.displayTitle,
            window: .session,
            tier: .remainingPercent,
            remainingPercent: 72,
            resetsAt: nil,
            projectedDepletionDate: nil,
            projectedDepletionInterval: nil,
            assessment: nil
        )
        let redactedVoiceOver = StatusBarView.accessibilityText(
            tokens: "12K",
            quotas: allQuotas,
            allQuotas: allQuotas,
            hidePersonalInfo: true,
            limitingSelection: limiting,
            now: fixedNow,
            chinese: false
        )
        XCTAssertTrue(redactedVoiceOver.contains("limiting Claude #1 5h"))
        XCTAssertTrue(redactedVoiceOver.contains("Claude #1"))
        XCTAssertTrue(redactedVoiceOver.contains("Claude #2"))
        XCTAssertFalse(redactedVoiceOver.contains("Work"))
        XCTAssertFalse(redactedVoiceOver.contains("Personal"))
        XCTAssertFalse(redactedVoiceOver.contains("Max 20x"))
    }

    @MainActor
    func testAppDelegateStatusTooltipRedaction() {
        let allQuotas = makeSampleQuotas()
        let snapshot = SnapshotBuilder.build(
            from: GraphJSON(summary: GraphJSON.Summary(totalTokens: 48200), contributions: [])
        )

        let tooltipOff = AppDelegate.statusTooltip(
            snapshot: snapshot, installedInventory: nil, statusBarQuotas: allQuotas, activeQuotas: allQuotas,
            statusBarStyle: .rings, allQuotas: allQuotas, hidePersonalInfo: false, chinese: false, now: fixedNow
        )
        XCTAssertTrue(tooltipOff.contains("Claude (Work) · Max 20x"))
        XCTAssertTrue(tooltipOff.contains("Claude (Personal) · Pro"))

        let tooltipOn = AppDelegate.statusTooltip(
            snapshot: snapshot, installedInventory: nil, statusBarQuotas: allQuotas, activeQuotas: allQuotas,
            statusBarStyle: .rings, allQuotas: allQuotas, hidePersonalInfo: true, chinese: false, now: fixedNow
        )
        XCTAssertTrue(tooltipOn.contains("Claude #1"))
        XCTAssertTrue(tooltipOn.contains("Claude #2"))
        XCTAssertFalse(tooltipOn.contains("Work"))
        XCTAssertFalse(tooltipOn.contains("Personal"))
        XCTAssertFalse(tooltipOn.contains("Max 20x"))
        XCTAssertFalse(tooltipOn.contains("Pro"))
    }

    @MainActor
    func testHidePersonalInfoContextMenuItemStates() {
        let offItem = AppDelegate.makeHidePersonalInfoMenuItem(isHidden: false, chinese: false)
        XCTAssertEqual(offItem.title, "Hide personal info")
        XCTAssertEqual(offItem.state, .off)
        XCTAssertTrue(offItem.isEnabled)

        let onItem = AppDelegate.makeHidePersonalInfoMenuItem(isHidden: true, chinese: true)
        XCTAssertEqual(onItem.title, "隐藏个人信息")
        XCTAssertEqual(onItem.state, .on)
        XCTAssertTrue(onItem.isEnabled)
    }
}
