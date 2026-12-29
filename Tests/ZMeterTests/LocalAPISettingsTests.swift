import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class LocalAPISettingsTests: XCTestCase {
    func testHasPendingPortChangeTrimsWhitespace() {
        XCTAssertFalse(LocalAPISettingsSection.hasPendingPortChange(portInput: "19849", savedPort: 19849))
        XCTAssertFalse(LocalAPISettingsSection.hasPendingPortChange(portInput: " 19849 \n", savedPort: 19849))
        XCTAssertTrue(LocalAPISettingsSection.hasPendingPortChange(portInput: "20480", savedPort: 19849))
        XCTAssertTrue(LocalAPISettingsSection.hasPendingPortChange(portInput: "", savedPort: 19849))
    }

    func testResolvePortForEnableValidatesPendingInput() {
        XCTAssertEqual(
            LocalAPISettingsSection.resolvePortForEnable(portInput: "19849", savedPort: 19849),
            .useExistingPort
        )
        XCTAssertEqual(
            LocalAPISettingsSection.resolvePortForEnable(portInput: " 20480 ", savedPort: 19849),
            .applyAndStart(port: 20480)
        )
        XCTAssertEqual(
            LocalAPISettingsSection.resolvePortForEnable(portInput: "80", savedPort: 19849),
            .invalidPort
        )
        XCTAssertEqual(
            LocalAPISettingsSection.resolvePortForEnable(portInput: "70000", savedPort: 19849),
            .invalidPort
        )
        XCTAssertEqual(
            LocalAPISettingsSection.resolvePortForEnable(portInput: "abc", savedPort: 19849),
            .invalidPort
        )
        XCTAssertEqual(
            LocalAPISettingsSection.resolvePortForEnable(portInput: "", savedPort: 19849),
            .invalidPort
        )
    }

    func testSnippetCopyAvailabilityRequiresListeningStatus() {
        XCTAssertTrue(LocalAPISettingsSection.isSnippetCopyAvailable(for: .listening(port: 19849)))
        XCTAssertFalse(LocalAPISettingsSection.isSnippetCopyAvailable(for: .stopped))
        XCTAssertFalse(LocalAPISettingsSection.isSnippetCopyAvailable(for: .starting(port: 19849)))
        XCTAssertFalse(LocalAPISettingsSection.isSnippetCopyAvailable(for: .portConflict(port: 19849)))
        XCTAssertFalse(LocalAPISettingsSection.isSnippetCopyAvailable(for: .failed(port: 19849, message: "boom")))
    }

    func testHTTPCurlSnippetHasNoJQDependency() {
        let snippet = LocalAPISnippets.httpCurlSnippet(port: 19849)
        XCTAssertEqual(snippet, "curl -s http://127.0.0.1:19849/v1/quota")
        XCTAssertFalse(snippet.contains("jq"))
    }

    func testPlainLanguageStringsAreLocalized() {
        for key in [
            "Read-only access on this Mac for scripts and coding tools",
            "Port",
            "Only accessible on this Mac",
            "Unsaved",
            "Copy is available once the server is running."
        ] {
            XCTAssertEqual(L(key, chinese: false), key)
            XCTAssertNotEqual(L(key, chinese: true), key)
        }
    }

    @MainActor
    func testSetLocalAPIPortSkipsRestartWhenAlreadyListeningOnSamePort() {
        let suiteName = "com.zmeter.tests.localapi.portguard.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = Store(defaults: defaults)
        var settings = store.quotaSettings
        settings.setLocalAPIEnabled(true)
        settings.setLocalAPIPort(19849)
        store.applyQuotaSettings(settings)
        store.localAPIServerStatus = .listening(port: 19849)

        let generationBefore = store.localAPIServerStatusGeneration
        XCTAssertTrue(store.setLocalAPIPort(19849))
        XCTAssertEqual(store.localAPIServerStatusGeneration, generationBefore)
        XCTAssertNil(store.localAPIServer)
        XCTAssertEqual(store.localAPIServerStatus, .listening(port: 19849))
    }

    @MainActor
    func testSetLocalAPIPortRejectsOutOfRangeAndUpdatesWhileDisabledWithoutStarting() {
        let suiteName = "com.zmeter.tests.localapi.portupdate.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = Store(defaults: defaults)
        XCTAssertFalse(store.setLocalAPIPort(80))
        XCTAssertEqual(store.quotaSettings.localAPIPort, 19849)

        XCTAssertTrue(store.setLocalAPIPort(20480))
        XCTAssertEqual(store.quotaSettings.localAPIPort, 20480)
        XCTAssertNil(store.localAPIServer)
        XCTAssertEqual(store.localAPIServerStatus, .stopped)
    }
}
