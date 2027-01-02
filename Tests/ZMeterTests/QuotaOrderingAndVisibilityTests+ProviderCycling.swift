import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

@MainActor
extension QuotaOrderingAndVisibilityTests {
    func testProviderCyclingModeSwitchUndo() throws {
        let defaults = try makeIsolatedDefaults()
        let store = Store(defaults: defaults)
        store.quotas = [
            makeQuota(provider: "Z.ai", canonicalKey: "z.ai"),
            makeQuota(provider: "Claude", canonicalKey: "claude"),
            makeQuota(provider: "Google One", canonicalKey: "google-one")
        ]

        // Global Cycle Provider hotkey path from Auto: Limiting
        store.applyQuotaSettings(
            QuotaDisplaySettings(
                statusBarSourceMode: .autoLimiting,
                statusBarProviderKeys: ["z.ai", "claude"],
                todayCardProviderKeys: ["google-one"],
                hasCustomized: true
            )
        )
        XCTAssertTrue(store.cyclePrimaryTrackedProvider(step: 1))
        XCTAssertEqual(store.quotaSettings.statusBarSourceMode, .pinned)
        XCTAssertEqual(store.quotaSettings.statusBarProviderKeys, ["claude", "z.ai"])
        let autoSnapshot = try XCTUnwrap(store.providerOrderUndoSnapshot)
        XCTAssertEqual(autoSnapshot.statusBarSourceMode, .autoLimiting)
        XCTAssertEqual(autoSnapshot.statusBarProviderKeys, ["z.ai", "claude"])
        XCTAssertEqual(autoSnapshot.todayCardProviderKeys, ["google-one"])
        XCTAssertTrue(autoSnapshot.hasCustomized)
        XCTAssertEqual(autoSnapshot.message, L("Switched from Auto: Limiting to Pinned"))

        store.undoLastProviderReorder()
        XCTAssertEqual(store.quotaSettings.statusBarSourceMode, .autoLimiting)
        XCTAssertEqual(store.quotaSettings.statusBarProviderKeys, ["z.ai", "claude"])
        XCTAssertEqual(store.quotaSettings.todayCardProviderKeys, ["google-one"])
        XCTAssertNil(store.providerOrderUndoSnapshot)

        // Cycling from Frontmost App
        store.applyQuotaSettings(
            QuotaDisplaySettings(
                statusBarSourceMode: .frontmostApp,
                statusBarProviderKeys: ["z.ai", "claude"],
                todayCardProviderKeys: ["google-one"],
                hasCustomized: true
            )
        )
        XCTAssertTrue(store.cyclePrimaryTrackedProvider(step: 1))
        XCTAssertEqual(store.quotaSettings.statusBarSourceMode, .pinned)
        let frontmostSnapshot = try XCTUnwrap(store.providerOrderUndoSnapshot)
        XCTAssertEqual(frontmostSnapshot.statusBarSourceMode, .frontmostApp)
        XCTAssertEqual(frontmostSnapshot.message, L("Switched from Frontmost App to Pinned"))

        store.undoLastProviderReorder()
        XCTAssertEqual(store.quotaSettings.statusBarSourceMode, .frontmostApp)
        XCTAssertNil(store.providerOrderUndoSnapshot)
    }

    func testProviderCyclingUndoMessageLocalization() {
        XCTAssertEqual(
            Store.providerCyclingUndoMessage(from: .autoLimiting, chinese: false),
            "Switched from Auto: Limiting to Pinned"
        )
        XCTAssertEqual(
            Store.providerCyclingUndoMessage(from: .autoLimiting, chinese: true),
            "已从“自动：最紧配额”切换为已固定"
        )
        XCTAssertEqual(
            Store.providerCyclingUndoMessage(from: .frontmostApp, chinese: false),
            "Switched from Frontmost App to Pinned"
        )
        XCTAssertEqual(
            Store.providerCyclingUndoMessage(from: .frontmostApp, chinese: true),
            "已从“当前应用”切换为已固定"
        )
        XCTAssertEqual(
            Store.providerCyclingUndoMessage(from: .pinned, chinese: false),
            "Provider order updated"
        )
        XCTAssertEqual(
            Store.providerCyclingUndoMessage(from: .pinned, chinese: true),
            "提供方顺序已更新"
        )
    }
}
