import AppKit
import Carbon.HIToolbox
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class GlobalHotkeyTests: XCTestCase {
    private struct RegisterCall: Equatable {
        let hotkey: GlobalHotkey
        let signature: OSType
        let hotKeyID: UInt32
    }

    private final class MockCarbonHotKeyRegistrar: CarbonHotKeyRegistering {
        var registerCalls: [RegisterCall] = []
        var unregisterCount = 0
        var nextStatus: OSStatus = noErr
        var activeHandler: (@MainActor () -> Void)?

        func register(
            hotkey: GlobalHotkey,
            signature: OSType,
            hotKeyID: UInt32,
            handler: @escaping @MainActor () -> Void
        ) -> OSStatus {
            registerCalls.append(RegisterCall(hotkey: hotkey, signature: signature, hotKeyID: hotKeyID))
            if nextStatus == noErr {
                activeHandler = handler
            } else {
                activeHandler = nil
            }
            return nextStatus
        }

        func unregister() {
            unregisterCount += 1
            activeHandler = nil
        }

        @MainActor
        func simulatePress() {
            activeHandler?()
        }
    }

    private func makeIsolatedDefaults() throws -> UserDefaults {
        let suiteName = "com.zmeter.tests.hotkey.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return defaults
    }

    func testDefaultToggleFormattingAndModifierOrder() {
        XCTAssertEqual(GlobalHotkey.defaultToggle.displayString, "⌃⌥Z")
        XCTAssertTrue(GlobalHotkey.defaultToggle.isValid)

        let allModifiers = GlobalHotkey(
            keyCode: 0x31,
            carbonModifiers: GlobalHotkey.commandModifier
                | GlobalHotkey.shiftModifier
                | GlobalHotkey.optionModifier
                | GlobalHotkey.controlModifier
        )
        XCTAssertEqual(allModifiers.modifierSymbols, ["⌃", "⌥", "⇧", "⌘"])
        XCTAssertEqual(allModifiers.displayString, "⌃⌥⇧⌘Space")

        let functionKey = GlobalHotkey(
            keyCode: 0x7A,
            carbonModifiers: GlobalHotkey.commandModifier | GlobalHotkey.shiftModifier
        )
        XCTAssertEqual(functionKey.displayString, "⇧⌘F1")
    }

    func testModifierValidationRejectsBareKeysAndModifierKeyCodes() {
        let bareZ = GlobalHotkey(keyCode: GlobalHotkey.defaultKeyCode, carbonModifiers: 0)
        XCTAssertFalse(bareZ.hasRequiredModifier)
        XCTAssertFalse(bareZ.isValid)
        XCTAssertNil(bareZ.sanitized)

        let modifierOnlyKey = GlobalHotkey(
            keyCode: 0x37,
            carbonModifiers: GlobalHotkey.commandModifier
        )
        XCTAssertFalse(modifierOnlyKey.isValid)
        XCTAssertNil(modifierOnlyKey.sanitized)

        let unknownKeyCode = GlobalHotkey(
            keyCode: 0xFF,
            carbonModifiers: GlobalHotkey.commandModifier
        )
        XCTAssertFalse(unknownKeyCode.isValid)
        XCTAssertNil(unknownKeyCode.sanitized)

        let withExtraBits = GlobalHotkey(
            keyCode: 0x0F,
            carbonModifiers: GlobalHotkey.commandModifier | 0xFFFF_0000
        )
        XCTAssertEqual(withExtraBits.carbonModifiers, GlobalHotkey.commandModifier)
        XCTAssertEqual(withExtraBits.sanitized?.displayString, "⌘R")
    }

    func testQuotaDisplaySettingsBackwardCompatibleDecoding() throws {
        let legacyJSON = Data(#"{"statusBarStyle":"bars","refreshInterval":"fiveMinutes"}"#.utf8)
        let legacyDecoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: legacyJSON)
        XCTAssertEqual(legacyDecoded.statusBarStyle, .bars)
        XCTAssertEqual(legacyDecoded.refreshInterval, .fiveMinutes)
        XCTAssertEqual(legacyDecoded.globalHotkey, .defaultToggle)

        let clearedSettings = QuotaDisplaySettings(globalHotkey: nil)
        let clearedData = try JSONEncoder().encode(clearedSettings)
        let clearedDecoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: clearedData)
        XCTAssertNil(clearedDecoded.globalHotkey)

        let customHotkey = GlobalHotkey(keyCode: 0x0D, carbonModifiers: GlobalHotkey.commandModifier)
        let customSettings = QuotaDisplaySettings(globalHotkey: customHotkey)
        let customData = try JSONEncoder().encode(customSettings)
        let customDecoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: customData)
        XCTAssertEqual(customDecoded.globalHotkey, customHotkey)
    }

    @MainActor
    func testStoreSetGlobalHotkeyPersistsToIsolatedDefaults() throws {
        let defaults = try makeIsolatedDefaults()
        let store = Store(defaults: defaults)
        var notifiedHotkeys: [GlobalHotkey?] = []
        store.onGlobalHotkeyChange = { hotkey in
            notifiedHotkeys.append(hotkey)
        }

        let custom = GlobalHotkey(
            keyCode: 0x0F,
            carbonModifiers: GlobalHotkey.controlModifier | GlobalHotkey.commandModifier
        )
        store.setGlobalHotkey(custom)
        XCTAssertEqual(store.quotaSettings.globalHotkey, custom)
        XCTAssertEqual(QuotaDisplayPersistence.load(from: defaults).globalHotkey, custom)

        store.setGlobalHotkey(nil)
        XCTAssertNil(store.quotaSettings.globalHotkey)
        XCTAssertNil(QuotaDisplayPersistence.load(from: defaults).globalHotkey)
        XCTAssertEqual(notifiedHotkeys, [custom, nil])
    }

    @MainActor
    func testHotkeyManagerRegistrationPauseResumeConflictAndCleanup() {
        let registrar = MockCarbonHotKeyRegistrar()
        let manager = GlobalHotkeyManager(registrar: registrar)
        var triggerCount = 0
        var states: [GlobalHotkeyRegistrationState] = []
        manager.onTrigger = { triggerCount += 1 }
        manager.onStateChange = { states.append($0) }

        manager.update(hotkey: .defaultToggle)
        XCTAssertEqual(manager.state, .registered(.defaultToggle))
        XCTAssertEqual(registrar.registerCalls.count, 1)

        registrar.simulatePress()
        XCTAssertEqual(triggerCount, 1)

        manager.pause()
        XCTAssertTrue(manager.isPaused)
        XCTAssertNil(registrar.activeHandler)

        let nextHotkey = GlobalHotkey(
            keyCode: 0x0D,
            carbonModifiers: GlobalHotkey.optionModifier | GlobalHotkey.commandModifier
        )
        manager.update(hotkey: nextHotkey)
        XCTAssertEqual(registrar.registerCalls.count, 1)

        manager.resume()
        XCTAssertFalse(manager.isPaused)
        XCTAssertEqual(manager.state, .registered(nextHotkey))
        XCTAssertEqual(registrar.registerCalls.count, 2)

        registrar.nextStatus = OSStatus(eventHotKeyExistsErr)
        manager.update(hotkey: .defaultToggle)
        XCTAssertEqual(manager.state, .conflict(.defaultToggle, OSStatus(eventHotKeyExistsErr)))

        manager.unregister()
        XCTAssertEqual(manager.state, .disabled)
        XCTAssertNil(registrar.activeHandler)
        XCTAssertGreaterThanOrEqual(registrar.unregisterCount, 4)
        XCTAssertEqual(states.last, .disabled)
    }

    @MainActor
    func testCarbonModifiersConversionAndTextInputGuard() {
        let mask = GlobalHotkeyManager.carbonModifiers(from: [.control, .option, .command])
        XCTAssertEqual(
            mask,
            GlobalHotkey.controlModifier | GlobalHotkey.optionModifier | GlobalHotkey.commandModifier
        )

        XCTAssertTrue(KeyboardShortcutGuard.isTextInputActive(firstResponder: NSTextView()))
        XCTAssertTrue(KeyboardShortcutGuard.isTextInputActive(firstResponder: NSTextField()))
        XCTAssertFalse(KeyboardShortcutGuard.isTextInputActive(firstResponder: NSView()))
        XCTAssertFalse(KeyboardShortcutGuard.isTextInputActive(firstResponder: nil))
    }
}
