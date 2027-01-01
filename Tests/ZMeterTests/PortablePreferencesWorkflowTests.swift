import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
@testable import ZMeterShared

final class PortablePreferencesWorkflowTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "PortablePreferencesWorkflow-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeIsolatedDefaults() throws -> UserDefaults {
        let suiteName = "com.zmeter.tests.portable.workflow.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return defaults
    }

    @MainActor
    func testStagedImportPreviewDoesNotWriteDefaultsAndCancelKeepsState() throws {
        let dir = try makeTempDir()
        let defaults = try makeIsolatedDefaults()
        let original = PortablePreferencesTests.makeSampleBundle()
        QuotaDisplayPersistence.save(original.quotaSettings, to: defaults)
        SubscriptionPersistence.save(original.subscriptions, to: defaults)

        let incoming = PortablePreferencesBundle(
            quotaSettings: QuotaDisplaySettings(
                statusBarStyle: .rings,
                ringStyle: .monochrome,
                refreshInterval: .thirtyMinutes
            ),
            subscriptions: [:]
        )
        let importURL = dir.appending(component: "empty-subs.json")
        try PortablePreferencesStore.encode(incoming).write(to: importURL)

        let store = Store(
            defaults: defaults,
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "snap.json"))
        )

        let result = store.stagePortablePreferencesImport(from: importURL)
        let preview = try result.get()
        XCTAssertEqual(store.stagedPortablePreferencesImport, preview)
        XCTAssertEqual(preview.fileName, "empty-subs.json")
        XCTAssertGreaterThan(preview.displayChangeCount, 0)
        XCTAssertEqual(preview.currentSubscriptionCount, 2)
        XCTAssertEqual(preview.incomingSubscriptionCount, 0)
        XCTAssertTrue(preview.clearsExistingSubscriptions)
        XCTAssertNotNil(preview.emptySubscriptionsWarning(chinese: false))
        XCTAssertNotNil(preview.emptySubscriptionsWarning(chinese: true))

        // Staging must not write to UserDefaults or mutate live Store state.
        XCTAssertEqual(QuotaDisplayPersistence.load(from: defaults), original.quotaSettings)
        XCTAssertEqual(SubscriptionPersistence.load(from: defaults), original.subscriptions)
        XCTAssertEqual(store.quotaSettings, original.quotaSettings)
        XCTAssertEqual(store.subscriptions, original.subscriptions)

        store.cancelStagedPortablePreferencesImport()
        XCTAssertNil(store.stagedPortablePreferencesImport)
        XCTAssertEqual(store.quotaSettings, original.quotaSettings)
        XCTAssertEqual(store.subscriptions, original.subscriptions)
    }

    @MainActor
    func testApplyStagedImportAndUndoRestoresPriorSettingsAndSubscriptions() throws {
        let dir = try makeTempDir()
        let defaults = try makeIsolatedDefaults()
        let original = PortablePreferencesTests.makeSampleBundle()
        QuotaDisplayPersistence.save(original.quotaSettings, to: defaults)
        SubscriptionPersistence.save(original.subscriptions, to: defaults)

        let incoming = PortablePreferencesBundle(
            quotaSettings: QuotaDisplaySettings(
                statusBarStyle: .rings,
                readoutMode: .iconOnly
            ),
            subscriptions: [:]
        )
        let importURL = dir.appending(component: "replacement.json")
        try PortablePreferencesStore.encode(incoming).write(to: importURL)

        let store = Store(
            defaults: defaults,
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "snap.json"))
        )

        _ = try store.stagePortablePreferencesImport(from: importURL).get()
        _ = try store.applyStagedPortablePreferencesImport().get()

        XCTAssertNil(store.stagedPortablePreferencesImport)
        XCTAssertEqual(store.quotaSettings, incoming.quotaSettings)
        XCTAssertEqual(store.subscriptions, incoming.subscriptions)
        XCTAssertEqual(QuotaDisplayPersistence.load(from: defaults), incoming.quotaSettings)
        XCTAssertEqual(SubscriptionPersistence.load(from: defaults), incoming.subscriptions)
        XCTAssertEqual(store.portablePreferencesNotice?.kind, .success)
        XCTAssertEqual(store.portablePreferencesNotice?.canUndo, true)
        XCTAssertTrue(store.canUndoPortablePreferencesImport)

        store.undoLastPortablePreferencesImport()
        XCTAssertEqual(store.quotaSettings, original.quotaSettings)
        XCTAssertEqual(store.subscriptions, original.subscriptions)
        XCTAssertEqual(QuotaDisplayPersistence.load(from: defaults), original.quotaSettings)
        XCTAssertEqual(SubscriptionPersistence.load(from: defaults), original.subscriptions)
        XCTAssertFalse(store.canUndoPortablePreferencesImport)
        XCTAssertEqual(store.portablePreferencesNotice?.kind, .success)
        XCTAssertEqual(store.portablePreferencesNotice?.canUndo, false)

        store.dismissPortablePreferencesNotice()
        XCTAssertNil(store.portablePreferencesNotice)
    }

    func testPlainLanguageErrorMessagesInEnglishAndChinese() {
        let tooLargeEN = PortablePreferencesError.fileTooLarge(maxBytes: 1_048_576)
            .userFacingMessage(chinese: false)
        let tooLargeZH = PortablePreferencesError.fileTooLarge(maxBytes: 1_048_576)
            .userFacingMessage(chinese: true)
        XCTAssertTrue(tooLargeEN.contains("1 MB"))
        XCTAssertFalse(tooLargeEN.contains("1048576"))
        XCTAssertTrue(tooLargeZH.contains("1 MB"))
        XCTAssertFalse(tooLargeZH.contains("1048576"))

        let unsupportedVersion = PortablePreferencesError.unsupportedSchemaVersion(found: 2, supported: 1)
        let unsupportedEN = unsupportedVersion.userFacingMessage(chinese: false)
        let unsupportedZH = unsupportedVersion.userFacingMessage(chinese: true)
        XCTAssertFalse(unsupportedEN.contains("schemaVersion"))
        XCTAssertFalse(unsupportedZH.contains("schemaVersion"))
        XCTAssertTrue(unsupportedVersion.errorDescription?.contains("schemaVersion") == true)

        let missingField = PortablePreferencesError.missingRequiredField("quotaSettings")
        let missingEN = missingField.userFacingMessage(chinese: false)
        let missingZH = missingField.userFacingMessage(chinese: true)
        XCTAssertFalse(missingEN.contains("quotaSettings"))
        XCTAssertFalse(missingZH.contains("quotaSettings"))
        XCTAssertTrue(missingField.errorDescription?.contains("quotaSettings") == true)
    }

    @MainActor
    func testStagingInvalidFileSurfacesDismissiblePlainLanguageError() throws {
        let dir = try makeTempDir()
        let defaults = try makeIsolatedDefaults()
        let original = PortablePreferencesTests.makeSampleBundle()
        QuotaDisplayPersistence.save(original.quotaSettings, to: defaults)
        SubscriptionPersistence.save(original.subscriptions, to: defaults)

        let badURL = dir.appending(component: "unsupported.json")
        try Data(#"{"schemaVersion":9,"quotaSettings":{},"subscriptions":{}}"#.utf8).write(to: badURL)

        let store = Store(
            defaults: defaults,
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "snap.json"))
        )

        let result = store.stagePortablePreferencesImport(from: badURL)
        if case .success = result {
            XCTFail("Expected invalid bundle to fail staging")
        }
        XCTAssertNil(store.stagedPortablePreferencesImport)
        XCTAssertEqual(store.portablePreferencesNotice?.kind, .error)
        XCTAssertFalse(store.portablePreferencesNotice?.message.contains("schemaVersion") ?? true)
        XCTAssertEqual(QuotaDisplayPersistence.load(from: defaults), original.quotaSettings)
        XCTAssertEqual(SubscriptionPersistence.load(from: defaults), original.subscriptions)

        store.dismissPortablePreferencesNotice()
        XCTAssertNil(store.portablePreferencesNotice)
    }

    @MainActor
    func testStagedImportWithCraftedLocalAPIDoesNotEnableLocalAPI() throws {
        let dir = try makeTempDir()
        let defaults = try makeIsolatedDefaults()
        let original = PortablePreferencesTests.makeSampleBundle()
        QuotaDisplayPersistence.save(original.quotaSettings, to: defaults)
        SubscriptionPersistence.save(original.subscriptions, to: defaults)

        var craftedSettings = original.quotaSettings
        craftedSettings.setLocalAPIEnabled(true)
        craftedSettings.setLocalAPIPort(19999)
        let crafted = PortablePreferencesBundle(
            quotaSettings: craftedSettings,
            subscriptions: original.subscriptions
        )
        let importURL = dir.appending(component: "crafted-local-api.json")
        try PortablePreferencesStore.encode(crafted).write(to: importURL)

        let store = Store(
            defaults: defaults,
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "snap.json"))
        )

        let preview = try store.stagePortablePreferencesImport(from: importURL).get()
        XCTAssertEqual(preview.displayChangeCount, 0)
        _ = try store.applyStagedPortablePreferencesImport().get()

        XCTAssertFalse(store.quotaSettings.localAPIEnabled)
        XCTAssertEqual(store.quotaSettings.localAPIPort, QuotaDisplaySettings.defaultLocalAPIPort)
        XCTAssertFalse(QuotaDisplayPersistence.load(from: defaults).localAPIEnabled)
        XCTAssertEqual(
            QuotaDisplayPersistence.load(from: defaults).localAPIPort,
            QuotaDisplaySettings.defaultLocalAPIPort
        )
    }

    @MainActor
    func testStagedImportAndUndoPreserveEnabledLocalAPISettings() throws {
        let dir = try makeTempDir()
        let defaults = try makeIsolatedDefaults()
        var originalSettings = PortablePreferencesTests.makeSampleBundle().quotaSettings
        originalSettings.setLocalAPIEnabled(true)
        originalSettings.setLocalAPIPort(21234)
        let originalSubs = PortablePreferencesTests.makeSampleBundle().subscriptions
        QuotaDisplayPersistence.save(originalSettings, to: defaults)
        SubscriptionPersistence.save(originalSubs, to: defaults)

        let incoming = PortablePreferencesBundle(
            quotaSettings: QuotaDisplaySettings(
                statusBarStyle: .rings,
                readoutMode: .iconOnly,
                localAPIEnabled: false,
                localAPIPort: 19999
            ),
            subscriptions: [:]
        )
        let importURL = dir.appending(component: "override-local-api.json")
        try PortablePreferencesStore.encode(incoming).write(to: importURL)

        let store = Store(
            defaults: defaults,
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "snap.json"))
        )

        _ = try store.stagePortablePreferencesImport(from: importURL).get()
        _ = try store.applyStagedPortablePreferencesImport().get()

        XCTAssertEqual(store.quotaSettings.statusBarStyle, .rings)
        XCTAssertTrue(store.quotaSettings.localAPIEnabled)
        XCTAssertEqual(store.quotaSettings.localAPIPort, 21234)
        XCTAssertTrue(QuotaDisplayPersistence.load(from: defaults).localAPIEnabled)
        XCTAssertEqual(QuotaDisplayPersistence.load(from: defaults).localAPIPort, 21234)

        store.undoLastPortablePreferencesImport()
        XCTAssertEqual(store.quotaSettings.statusBarStyle, originalSettings.statusBarStyle)
        XCTAssertTrue(store.quotaSettings.localAPIEnabled)
        XCTAssertEqual(store.quotaSettings.localAPIPort, 21234)
        XCTAssertTrue(QuotaDisplayPersistence.load(from: defaults).localAPIEnabled)
        XCTAssertEqual(QuotaDisplayPersistence.load(from: defaults).localAPIPort, 21234)
    }
}

@MainActor
extension PortablePreferencesWorkflowTests {
    func testApplyStagedImportAndUndoInvokeGlobalHotkeyCommit() throws {
        let dir = try makeTempDir()
        let defaults = try makeIsolatedDefaults()
        let originalHotkey = GlobalHotkey.defaultToggle
        let incomingHotkey = GlobalHotkey(
            keyCode: 0x31,
            carbonModifiers: GlobalHotkey.commandModifier | GlobalHotkey.shiftModifier
        )

        var originalSettings = PortablePreferencesTests.makeSampleBundle().quotaSettings
        originalSettings.globalHotkey = originalHotkey
        QuotaDisplayPersistence.save(originalSettings, to: defaults)
        SubscriptionPersistence.save(PortablePreferencesTests.makeSampleBundle().subscriptions, to: defaults)

        let incoming = PortablePreferencesBundle(
            quotaSettings: QuotaDisplaySettings(globalHotkey: incomingHotkey),
            subscriptions: [:]
        )
        let importURL = dir.appending(component: "hotkey-commit.json")
        try PortablePreferencesStore.encode(incoming).write(to: importURL)

        let store = Store(
            defaults: defaults,
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "snap.json"))
        )

        var committedHotkeys: [GlobalHotkey?] = []
        var fallbackHotkeys: [GlobalHotkey?] = []
        store.onGlobalHotkeyCommit = { hotkey in
            committedHotkeys.append(hotkey)
            return true
        }
        store.onGlobalHotkeyChange = { hotkey in
            fallbackHotkeys.append(hotkey)
        }

        _ = try store.stagePortablePreferencesImport(from: importURL).get()
        _ = try store.applyStagedPortablePreferencesImport().get()

        XCTAssertEqual(store.quotaSettings.globalHotkey, incomingHotkey)
        XCTAssertEqual(committedHotkeys, [incomingHotkey])
        XCTAssertTrue(fallbackHotkeys.isEmpty)

        store.undoLastPortablePreferencesImport()

        XCTAssertEqual(store.quotaSettings.globalHotkey, originalHotkey)
        XCTAssertEqual(committedHotkeys, [incomingHotkey, originalHotkey])
        XCTAssertTrue(fallbackHotkeys.isEmpty)
    }

    func testApplyStagedImportAndUndoFallbackToGlobalHotkeyChangeWhenCommitUnset() throws {
        let dir = try makeTempDir()
        let defaults = try makeIsolatedDefaults()
        let originalHotkey = GlobalHotkey.defaultToggle
        let incomingHotkey = GlobalHotkey(
            keyCode: 0x31,
            carbonModifiers: GlobalHotkey.commandModifier | GlobalHotkey.shiftModifier
        )

        var originalSettings = PortablePreferencesTests.makeSampleBundle().quotaSettings
        originalSettings.globalHotkey = originalHotkey
        QuotaDisplayPersistence.save(originalSettings, to: defaults)
        SubscriptionPersistence.save(PortablePreferencesTests.makeSampleBundle().subscriptions, to: defaults)

        let incoming = PortablePreferencesBundle(
            quotaSettings: QuotaDisplaySettings(globalHotkey: incomingHotkey),
            subscriptions: [:]
        )
        let importURL = dir.appending(component: "hotkey-fallback.json")
        try PortablePreferencesStore.encode(incoming).write(to: importURL)

        let store = Store(
            defaults: defaults,
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "snap.json"))
        )

        var fallbackHotkeys: [GlobalHotkey?] = []
        store.onGlobalHotkeyCommit = nil
        store.onGlobalHotkeyChange = { hotkey in
            fallbackHotkeys.append(hotkey)
        }

        _ = try store.stagePortablePreferencesImport(from: importURL).get()
        _ = try store.applyStagedPortablePreferencesImport().get()
        XCTAssertEqual(fallbackHotkeys, [incomingHotkey])

        store.undoLastPortablePreferencesImport()
        XCTAssertEqual(fallbackHotkeys, [incomingHotkey, originalHotkey])
    }
}
