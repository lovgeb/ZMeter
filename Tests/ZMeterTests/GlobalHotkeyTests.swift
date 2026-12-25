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
        var statusForHotkey: ((GlobalHotkey) -> OSStatus)?
        var activeHandler: (@MainActor () -> Void)?

        func register(
            hotkey: GlobalHotkey,
            signature: OSType,
            hotKeyID: UInt32,
            handler: @escaping @MainActor () -> Void
        ) -> OSStatus {
            registerCalls.append(RegisterCall(hotkey: hotkey, signature: signature, hotKeyID: hotKeyID))
            let status = statusForHotkey?(hotkey) ?? nextStatus
            if status == noErr {
                activeHandler = handler
            } else {
                activeHandler = nil
            }
            return status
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

        registrar.statusForHotkey = { candidate in
            candidate == .defaultToggle ? OSStatus(eventHotKeyExistsErr) : noErr
        }
        let accepted = manager.update(hotkey: .defaultToggle)
        XCTAssertFalse(accepted)
        XCTAssertEqual(
            manager.state,
            .conflict(rejected: .defaultToggle, retained: nextHotkey, status: OSStatus(eventHotKeyExistsErr))
        )
        XCTAssertEqual(manager.activeHotkey, nextHotkey)
        XCTAssertEqual(registrar.registerCalls.last?.hotkey, nextHotkey)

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

extension GlobalHotkeyTests {
    func testShiftOnlyShortcutsRejectedAndTypedValidationErrors() {
        let shiftA = GlobalHotkey(keyCode: 0x00, carbonModifiers: GlobalHotkey.shiftModifier)
        XCTAssertFalse(shiftA.hasRequiredModifier)
        XCTAssertFalse(shiftA.isValid)
        XCTAssertEqual(shiftA.validationError, .missingPrimaryModifier)
        XCTAssertNil(shiftA.sanitized)

        let shiftSpace = GlobalHotkey(keyCode: 0x31, carbonModifiers: GlobalHotkey.shiftModifier)
        XCTAssertFalse(shiftSpace.isValid)
        XCTAssertEqual(shiftSpace.validationError, .missingPrimaryModifier)

        let modifierOnly = GlobalHotkey(keyCode: 0x37, carbonModifiers: GlobalHotkey.commandModifier)
        XCTAssertEqual(modifierOnly.validationError, .modifierOnlyKey)

        let unsupportedWithCmd = GlobalHotkey(keyCode: 0xFF, carbonModifiers: GlobalHotkey.commandModifier)
        XCTAssertEqual(unsupportedWithCmd.validationError, .unsupportedKeyCode)

        let validPrimaryCombos = [
            GlobalHotkey(keyCode: 0x00, carbonModifiers: GlobalHotkey.commandModifier),
            GlobalHotkey(keyCode: 0x00, carbonModifiers: GlobalHotkey.controlModifier),
            GlobalHotkey(keyCode: 0x00, carbonModifiers: GlobalHotkey.optionModifier),
            GlobalHotkey(
                keyCode: 0x00,
                carbonModifiers: GlobalHotkey.commandModifier | GlobalHotkey.shiftModifier
            )
        ]
        for combo in validPrimaryCombos {
            XCTAssertTrue(combo.hasRequiredModifier)
            XCTAssertTrue(combo.isValid)
            XCTAssertNil(combo.validationError)
        }
    }

    func testLegacyShiftOnlyPersistedSettingsSanitizesOnDecode() throws {
        let legacyShiftOnlyJSON = Data(
            #"{"globalHotkey":{"keyCode":0,"carbonModifiers":512}}"#.utf8
        )
        let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: legacyShiftOnlyJSON)
        XCTAssertNil(decoded.globalHotkey)
    }

    func testExpandedStaticKeycapLabelsCoverNumpadISOAndF13ToF20() {
        XCTAssertEqual(GlobalHotkey.keyLabel(for: 0x0A), "§")
        XCTAssertEqual(GlobalHotkey.keyLabel(for: 0x5D), "¥")
        XCTAssertEqual(GlobalHotkey.keyLabel(for: 0x52), "Num0")
        XCTAssertEqual(GlobalHotkey.keyLabel(for: 0x53), "Num1")
        XCTAssertEqual(GlobalHotkey.keyLabel(for: 0x5C), "Num9")
        XCTAssertEqual(GlobalHotkey.keyLabel(for: 0x41), "Num.")
        XCTAssertEqual(GlobalHotkey.keyLabel(for: 0x45), "Num+")
        XCTAssertEqual(GlobalHotkey.keyLabel(for: 0x4C), "⌤")
        XCTAssertEqual(GlobalHotkey.keyLabel(for: 0x69), "F13")
        XCTAssertEqual(GlobalHotkey.keyLabel(for: 0x6B), "F14")
        XCTAssertEqual(GlobalHotkey.keyLabel(for: 0x71), "F15")
        XCTAssertEqual(GlobalHotkey.keyLabel(for: 0x6A), "F16")
        XCTAssertEqual(GlobalHotkey.keyLabel(for: 0x40), "F17")
        XCTAssertEqual(GlobalHotkey.keyLabel(for: 0x4F), "F18")
        XCTAssertEqual(GlobalHotkey.keyLabel(for: 0x50), "F19")
        XCTAssertEqual(GlobalHotkey.keyLabel(for: 0x5A), "F20")

        let cmdNum1 = GlobalHotkey(keyCode: 0x53, carbonModifiers: GlobalHotkey.commandModifier)
        XCTAssertTrue(cmdNum1.isValid)
        XCTAssertEqual(cmdNum1.displayString, "⌘Num1")

        let cmdF13 = GlobalHotkey(keyCode: 0x69, carbonModifiers: GlobalHotkey.commandModifier)
        XCTAssertTrue(cmdF13.isValid)
        XCTAssertEqual(cmdF13.displayString, "⌘F13")
    }

    @MainActor
    func testStoreTransactionalConflictRollbackAndResetToDefault() throws {
        let defaults = try makeIsolatedDefaults()
        let store = Store(defaults: defaults)
        let registrar = MockCarbonHotKeyRegistrar()
        let manager = GlobalHotkeyManager(registrar: registrar)
        manager.onStateChange = { state in
            store.globalHotkeyState = state
        }
        store.onGlobalHotkeyCommit = { hotkey in
            let accepted = manager.update(hotkey: hotkey, resumeIfPaused: true)
            store.globalHotkeyState = manager.state
            return accepted
        }

        let initial = GlobalHotkey(keyCode: 0x0F, carbonModifiers: GlobalHotkey.commandModifier)
        XCTAssertTrue(store.setGlobalHotkey(initial))
        XCTAssertEqual(store.quotaSettings.globalHotkey, initial)
        XCTAssertEqual(QuotaDisplayPersistence.load(from: defaults).globalHotkey, initial)

        let shiftOnly = GlobalHotkey(keyCode: 0x00, carbonModifiers: GlobalHotkey.shiftModifier)
        XCTAssertFalse(store.setGlobalHotkey(shiftOnly))
        XCTAssertEqual(registrar.registerCalls.count, 1)

        let conflicting = GlobalHotkey(keyCode: 0x31, carbonModifiers: GlobalHotkey.commandModifier)
        registrar.statusForHotkey = { candidate in
            candidate == conflicting ? OSStatus(eventHotKeyExistsErr) : noErr
        }
        XCTAssertFalse(store.setGlobalHotkey(conflicting))
        XCTAssertEqual(store.quotaSettings.globalHotkey, initial)
        XCTAssertEqual(QuotaDisplayPersistence.load(from: defaults).globalHotkey, initial)
        XCTAssertEqual(
            store.globalHotkeyState,
            .conflict(rejected: conflicting, retained: initial, status: OSStatus(eventHotKeyExistsErr))
        )
        XCTAssertEqual(registrar.registerCalls.last?.hotkey, initial)

        XCTAssertTrue(store.setGlobalHotkey(.defaultToggle))
        XCTAssertEqual(store.quotaSettings.globalHotkey, .defaultToggle)
        XCTAssertEqual(store.globalHotkeyState, .registered(.defaultToggle))
    }

    @MainActor
    func testKeyboardLayoutResolverUpdatesOnInputSourceNotification() async throws {
        let center = NotificationCenter()
        var currentLayout = ("US", [UInt32: String]())
        let resolver = KeyboardLayoutResolver(
            notificationCenter: center,
            snapshotProvider: {
                KeyboardLayoutSnapshot(layoutData: nil, localizedName: currentLayout.0, keyboardType: 0)
            },
            keyTranslator: { keyCode, _ in
                currentLayout.1[keyCode]
            }
        )

        XCTAssertEqual(resolver.displayString(for: .defaultToggle), "⌃⌥Z")
        XCTAssertEqual(resolver.currentLayoutName, "US")

        currentLayout = ("German QWERTZ", [0x06: "Y"])
        center.post(name: KeyboardLayoutResolver.inputSourceChangedNotification, object: nil)
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(resolver.displayString(for: .defaultToggle), "⌃⌥Y")
        XCTAssertEqual(resolver.currentLayoutName, "German QWERTZ")

        let cmdNum1 = GlobalHotkey(keyCode: 0x53, carbonModifiers: GlobalHotkey.commandModifier)
        XCTAssertEqual(resolver.displayString(for: cmdNum1), "⌘Num1")
    }

    @MainActor
    func testCaptureWindowPolicyScopesTeardownToHostingWindow() {
        _ = NSApplication.shared
        let settingsWindow = NSWindow()
        let popoverWindow = NSWindow()

        XCTAssertFalse(
            GlobalHotkeyCaptureWindowPolicy.shouldCancelCapture(
                isCapturing: true,
                hostingWindow: settingsWindow,
                notifyingWindow: popoverWindow
            )
        )
        XCTAssertTrue(
            GlobalHotkeyCaptureWindowPolicy.shouldCancelCapture(
                isCapturing: true,
                hostingWindow: settingsWindow,
                notifyingWindow: settingsWindow
            )
        )
        XCTAssertFalse(
            GlobalHotkeyCaptureWindowPolicy.shouldCancelCapture(
                isCapturing: false,
                hostingWindow: settingsWindow,
                notifyingWindow: settingsWindow
            )
        )
    }

    func testNewGlobalHotkeyLocalizationKeys() {
        let keys = [
            "Reset to Default",
            "Include ⌘, ⌥, or ⌃ (⇧ alone is not allowed)",
            "This key isn't supported for global shortcuts",
            "Shortcut %@ unavailable — kept %@",
            "Shortcut %@ unavailable — already used by another app",
            "Layout: %@"
        ]
        for key in keys {
            XCTAssertFalse(L(key, chinese: false).isEmpty)
            XCTAssertNotEqual(L(key, chinese: false), L(key, chinese: true))
        }
    }
}
