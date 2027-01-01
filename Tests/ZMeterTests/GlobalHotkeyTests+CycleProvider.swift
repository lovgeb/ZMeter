import AppKit
import Carbon.HIToolbox
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

extension GlobalHotkeyTests {
    func testCycleProviderHotkeyBackwardCompatibleDecodingAndRoundTrip() throws {
        let legacyJSON = Data(#"{"statusBarStyle":"bars"}"#.utf8)
        let legacyDecoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: legacyJSON)
        XCTAssertEqual(legacyDecoded.globalHotkey, .defaultToggle)
        XCTAssertNil(legacyDecoded.cycleProviderHotkey)

        let cycleHotkey = GlobalHotkey(
            keyCode: 0x08,
            carbonModifiers: GlobalHotkey.controlModifier | GlobalHotkey.optionModifier
        )
        let settings = QuotaDisplaySettings(
            globalHotkey: .defaultToggle,
            cycleProviderHotkey: cycleHotkey
        )
        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: encoded)
        XCTAssertEqual(decoded.globalHotkey, .defaultToggle)
        XCTAssertEqual(decoded.cycleProviderHotkey, cycleHotkey)
    }

    @MainActor
    func testDualHotkeyRegistrationCyclesWithoutActivatingApp() throws {
        let defaults = try makeIsolatedDefaults()
        let store = Store(defaults: defaults)
        store.quotas = makeCycleSampleQuotas()
        store.quotaSettings.hasCustomized = true
        store.quotaSettings.statusBarProviderKeys = ["claude", "codex", "z.ai"]

        let toggleRegistrar = MockCarbonHotKeyRegistrar()
        let cycleRegistrar = MockCarbonHotKeyRegistrar()
        var activationCount = 0
        let delegate = makeDualHotkeyDelegate(
            store: store,
            toggleRegistrar: toggleRegistrar,
            cycleRegistrar: cycleRegistrar,
            onActivate: { activationCount += 1 }
        )
        delegate.setupGlobalHotkey()

        XCTAssertEqual(toggleRegistrar.registerCalls.last?.hotKeyID, GlobalHotkeyManager.togglePopoverHotKeyID)
        XCTAssertEqual(store.globalHotkeyState, .registered(.defaultToggle))
        XCTAssertEqual(store.cycleProviderHotkeyState, .disabled)

        let cycleHotkey = GlobalHotkey(
            keyCode: 0x08,
            carbonModifiers: GlobalHotkey.controlModifier | GlobalHotkey.optionModifier
        )
        XCTAssertTrue(store.setCycleProviderHotkey(cycleHotkey))
        XCTAssertEqual(cycleRegistrar.registerCalls.last?.hotKeyID, GlobalHotkeyManager.cycleProviderHotKeyID)
        XCTAssertEqual(store.cycleProviderHotkeyState, .registered(cycleHotkey))
        XCTAssertEqual(QuotaDisplayPersistence.load(from: defaults).cycleProviderHotkey, cycleHotkey)

        XCTAssertEqual(store.quota?.canonicalKey, "claude")
        cycleRegistrar.simulatePress()
        XCTAssertEqual(store.quota?.canonicalKey, "codex")
        cycleRegistrar.simulatePress()
        XCTAssertEqual(store.quota?.canonicalKey, "z.ai")
        XCTAssertEqual(activationCount, 0)
    }

    @MainActor
    func testDualHotkeyPauseResumeAndDuplicateConflictRejection() throws {
        let defaults = try makeIsolatedDefaults()
        let store = Store(defaults: defaults)
        let toggleRegistrar = MockCarbonHotKeyRegistrar()
        let cycleRegistrar = MockCarbonHotKeyRegistrar()
        let delegate = makeDualHotkeyDelegate(
            store: store,
            toggleRegistrar: toggleRegistrar,
            cycleRegistrar: cycleRegistrar,
            onActivate: {}
        )
        delegate.setupGlobalHotkey()

        let cycleHotkey = GlobalHotkey(
            keyCode: 0x08,
            carbonModifiers: GlobalHotkey.controlModifier | GlobalHotkey.optionModifier
        )
        XCTAssertTrue(store.setCycleProviderHotkey(cycleHotkey))

        store.setGlobalHotkeyCaptureActive(true)
        XCTAssertTrue(delegate.hotkeyManager.isPaused)
        XCTAssertTrue(delegate.cycleProviderHotkeyManager.isPaused)
        store.setGlobalHotkeyCaptureActive(false)
        XCTAssertFalse(delegate.hotkeyManager.isPaused)
        XCTAssertFalse(delegate.cycleProviderHotkeyManager.isPaused)

        XCTAssertFalse(store.setCycleProviderHotkey(.defaultToggle))
        XCTAssertEqual(store.quotaSettings.cycleProviderHotkey, cycleHotkey)
        XCTAssertEqual(
            store.cycleProviderHotkeyState,
            .conflict(
                rejected: .defaultToggle,
                retained: cycleHotkey,
                status: GlobalHotkeyManager.conflictStatus
            )
        )

        XCTAssertFalse(store.setGlobalHotkey(cycleHotkey))
        XCTAssertEqual(store.quotaSettings.globalHotkey, .defaultToggle)
        XCTAssertEqual(
            store.globalHotkeyState,
            .conflict(
                rejected: cycleHotkey,
                retained: .defaultToggle,
                status: GlobalHotkeyManager.conflictStatus
            )
        )
    }

    @MainActor
    private func makeDualHotkeyDelegate(
        store: Store,
        toggleRegistrar: MockCarbonHotKeyRegistrar,
        cycleRegistrar: MockCarbonHotKeyRegistrar,
        onActivate: @escaping @MainActor () -> Void
    ) -> AppDelegate {
        let toggleManager = GlobalHotkeyManager(
            registrar: toggleRegistrar,
            hotKeyID: GlobalHotkeyManager.togglePopoverHotKeyID
        )
        let cycleManager = GlobalHotkeyManager(
            registrar: cycleRegistrar,
            hotKeyID: GlobalHotkeyManager.cycleProviderHotKeyID
        )
        return AppDelegate(
            store: store,
            activateApp: onActivate,
            hotkeyManager: toggleManager,
            cycleProviderHotkeyManager: cycleManager
        )
    }

    private func makeCycleSampleQuotas() -> [ProviderQuota] {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        return ["claude", "codex", "z.ai"].map { key in
            ProviderQuota(
                provider: QuotaParser.displayName(forProvider: key),
                canonicalKey: key,
                plan: "Pro",
                sessionRemainingPercent: 75,
                sessionResetsAt: now.addingTimeInterval(3600),
                weeklyRemainingPercent: 60,
                weeklyResetsAt: now.addingTimeInterval(86400),
                metrics: [
                    QuotaMetricItem(
                        label: "5h",
                        remainingPercent: 75,
                        remainingLabel: nil,
                        resetsAt: now.addingTimeInterval(3600)
                    )
                ]
            )
        }
    }
}
