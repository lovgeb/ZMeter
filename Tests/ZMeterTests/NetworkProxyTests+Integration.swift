import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

extension NetworkProxyTests {
    func testQuotaDisplaySettingsDecodesBackwardCompatiblyAndSanitizesProxyURL() throws {
        let legacyJSON = #"{"statusBarStyle":"bars"}"#
        let legacy = try JSONDecoder().decode(QuotaDisplaySettings.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacy.networkProxyURL)

        let rawJSON = #"{"networkProxyURL":"  HTTP://127.0.0.1:7890/  "}"#
        let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: Data(rawJSON.utf8))
        XCTAssertEqual(decoded.networkProxyURL, "http://127.0.0.1:7890")

        let invalidJSON = #"{"networkProxyURL":"http://user:pass@127.0.0.1:7890"}"#
        let sanitizedInvalid = try JSONDecoder().decode(QuotaDisplaySettings.self, from: Data(invalidJSON.utf8))
        XCTAssertNil(sanitizedInvalid.networkProxyURL)
    }

    @MainActor
    func testStoreSetNetworkProxyURLValidatesPreservesActiveOnErrorAndClears() {
        let store = makeIsolatedStore()
        XCTAssertNil(store.quotaSettings.networkProxyURL)
        XCTAssertNil(NetworkProxyConfiguration.activeProxyURL)

        let validResult = store.setNetworkProxyURL("  http://127.0.0.1:7890  ")
        XCTAssertEqual(validResult, .success("http://127.0.0.1:7890"))
        XCTAssertEqual(store.quotaSettings.networkProxyURL, "http://127.0.0.1:7890")
        XCTAssertEqual(NetworkProxyConfiguration.activeProxyURL, "http://127.0.0.1:7890")

        let invalidResult = store.setNetworkProxyURL("http://user:pass@127.0.0.1:7890")
        XCTAssertEqual(invalidResult, .failure(.credentialsNotAllowed))
        XCTAssertEqual(store.quotaSettings.networkProxyURL, "http://127.0.0.1:7890")
        XCTAssertEqual(NetworkProxyConfiguration.activeProxyURL, "http://127.0.0.1:7890")

        let clearResult = store.setNetworkProxyURL("   ")
        XCTAssertEqual(clearResult, .success(nil))
        XCTAssertNil(store.quotaSettings.networkProxyURL)
        XCTAssertNil(NetworkProxyConfiguration.activeProxyURL)
    }

    func testNetworkProxyStringsAreLocalizedInChinese() {
        let keys = [
            "Network proxy",
            "Optional HTTP, HTTPS, or SOCKS5 proxy; local addresses bypass automatically",
            "Proxy URL must start with http://, https://, or socks5://.",
            "Proxy URL must not include embedded credentials (user:pass@).",
            "Proxy URL must include a host name or IP address.",
            "Proxy URL must include a port between 1 and 65535.",
            "Enter a proxy URL in the format scheme://host:port."
        ]
        for key in keys {
            let english = L(key, chinese: false)
            let chinese = L(key, chinese: true)
            XCTAssertFalse(english.isEmpty)
            XCTAssertFalse(chinese.isEmpty)
            XCTAssertNotEqual(english, chinese, "Missing Chinese translation for '\(key)'")
        }
    }

    func testPortablePreferencesExportOmitsNetworkProxyAndImportPreservesLocalProxy() throws {
        func makeDefaults() throws -> UserDefaults {
            let suiteName = "com.zmeter.tests.proxy.portable.\(UUID().uuidString)"
            isolatedSuites.append(suiteName)
            return try XCTUnwrap(UserDefaults(suiteName: suiteName))
        }

        let sourceDefaults = try makeDefaults()
        let freshDefaults = try makeDefaults()
        let proxiedDefaults = try makeDefaults()

        var sourceSettings = QuotaDisplaySettings(statusBarStyle: .bars, refreshInterval: .fiveMinutes)
        sourceSettings.setNetworkProxyURL("http://127.0.0.1:7890")
        QuotaDisplayPersistence.save(sourceSettings, to: sourceDefaults)

        let exported = PortablePreferencesStore.exportBundle(from: sourceDefaults)
        XCTAssertNil(exported.quotaSettings.networkProxyURL)

        let jsonData = try PortablePreferencesStore.encode(exported)
        let json = try XCTUnwrap(String(bytes: jsonData, encoding: .utf8))
        XCTAssertFalse(json.contains("networkProxyURL"))
        XCTAssertFalse(json.contains("127.0.0.1:7890"))

        let craftedJSON = """
        {
          "schemaVersion": 1,
          "quotaSettings": {
            "statusBarStyle": "bars",
            "networkProxyURL": "socks5://127.0.0.1:1080"
          },
          "subscriptions": {}
        }
        """

        let decodedFresh = try PortablePreferencesStore.decode(from: Data(craftedJSON.utf8))
        let importedIntoFresh = try PortablePreferencesStore.applyBundle(decodedFresh, into: freshDefaults)
        XCTAssertEqual(importedIntoFresh.quotaSettings.statusBarStyle, .bars)
        XCTAssertNil(importedIntoFresh.quotaSettings.networkProxyURL)
        XCTAssertNil(QuotaDisplayPersistence.load(from: freshDefaults).networkProxyURL)

        var existingProxied = QuotaDisplaySettings.default
        existingProxied.setNetworkProxyURL("https://proxy.corp.example:8443")
        QuotaDisplayPersistence.save(existingProxied, to: proxiedDefaults)

        let decodedProxied = try PortablePreferencesStore.decode(from: Data(craftedJSON.utf8))
        let importedIntoProxied = try PortablePreferencesStore.applyBundle(decodedProxied, into: proxiedDefaults)
        XCTAssertEqual(importedIntoProxied.quotaSettings.statusBarStyle, .bars)
        XCTAssertEqual(importedIntoProxied.quotaSettings.networkProxyURL, "https://proxy.corp.example:8443")
        XCTAssertEqual(
            QuotaDisplayPersistence.load(from: proxiedDefaults).networkProxyURL,
            "https://proxy.corp.example:8443"
        )
    }
}
