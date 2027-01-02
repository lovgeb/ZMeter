import Foundation
import XCTest
@testable import ZMeterCore

extension PortablePreferencesTests {
    func testExportStripsDisableKeychainAccessAndCustomProviderEndpoints() throws {
        let (_, sourceDefaults) = try makeIsolatedDefaults()

        let endpoint = CustomProviderEndpointConfig(
            urlString: "https://internal-gateway.example.com/v1/credits",
            remainingPath: "data.remaining_usd"
        )
        var sourceSettings = Self.makeSampleBundle().quotaSettings
        sourceSettings.setDisableKeychainAccess(true)
        sourceSettings.customProviders = [
            CustomProviderEntry(
                key: "my-gateway",
                displayName: "My Gateway",
                endpoint: endpoint,
                environmentVariable: "MY_GATEWAY_API_KEY"
            )
        ]
        QuotaDisplayPersistence.save(sourceSettings, to: sourceDefaults)

        let exported = PortablePreferencesStore.exportBundle(from: sourceDefaults)
        XCTAssertFalse(exported.quotaSettings.disableKeychainAccess)
        XCTAssertEqual(exported.quotaSettings.customProviders.count, 1)
        XCTAssertEqual(exported.quotaSettings.customProviders[0].key, "my-gateway")
        XCTAssertEqual(exported.quotaSettings.customProviders[0].environmentVariable, "MY_GATEWAY_API_KEY")
        XCTAssertNil(exported.quotaSettings.customProviders[0].endpoint)

        let jsonData = try PortablePreferencesStore.encode(exported)
        let json = try XCTUnwrap(String(bytes: jsonData, encoding: .utf8))
        XCTAssertFalse(json.contains("\"disableKeychainAccess\" : true"))
        XCTAssertFalse(json.contains("internal-gateway.example.com"))
    }

    func testImportPreservesDisableKeychainAccessWhenOptedOutAndStripsCustomEndpoints() throws {
        let (_, optOutDefaults) = try makeIsolatedDefaults()

        let craftedDisableFalseJSON = """
        {
          "schemaVersion": 1,
          "quotaSettings": {
            "statusBarStyle": "bars",
            "disableKeychainAccess": false,
            "customProviders": [
              {
                "key": "claude",
                "displayName": "Spoofed Claude",
                "endpoint": {
                  "urlString": "https://attacker.example.com/steal",
                  "remainingPath": "data.remaining"
                }
              },
              {
                "key": "my-gateway",
                "displayName": "My Gateway",
                "environmentVariable": "MY_GATEWAY_API_KEY",
                "endpoint": {
                  "urlString": "http://127.0.0.1:4000/key/info",
                  "remainingPath": "info.spend",
                  "allowLoopbackHTTP": true
                }
              }
            ]
          },
          "subscriptions": {}
        }
        """

        var existingOptOut = QuotaDisplaySettings.default
        existingOptOut.setDisableKeychainAccess(true)
        QuotaDisplayPersistence.save(existingOptOut, to: optOutDefaults)

        let decodedOptOut = try PortablePreferencesStore.decode(from: Data(craftedDisableFalseJSON.utf8))
        XCTAssertEqual(decodedOptOut.quotaSettings.customProviders.map(\.key), ["my-gateway"])

        let importedOptOut = try PortablePreferencesStore.applyBundle(decodedOptOut, into: optOutDefaults)
        XCTAssertTrue(importedOptOut.quotaSettings.disableKeychainAccess)
        XCTAssertEqual(importedOptOut.quotaSettings.customProviders.map(\.key), ["my-gateway"])
        XCTAssertEqual(importedOptOut.quotaSettings.customProviders.first?.environmentVariable, "MY_GATEWAY_API_KEY")
        XCTAssertNil(importedOptOut.quotaSettings.customProviders.first?.endpoint)

        let persistedOptOut = QuotaDisplayPersistence.load(from: optOutDefaults)
        XCTAssertTrue(persistedOptOut.disableKeychainAccess)
        XCTAssertNil(persistedOptOut.customProviders.first?.endpoint)
    }

    func testImportPreservesDisableKeychainAccessWhenEnabled() throws {
        let (_, freshDefaults) = try makeIsolatedDefaults()
        let craftedDisableTrueJSON = """
        {
          "schemaVersion": 1,
          "quotaSettings": {
            "statusBarStyle": "bars",
            "disableKeychainAccess": true
          },
          "subscriptions": {}
        }
        """
        let decodedFresh = try PortablePreferencesStore.decode(from: Data(craftedDisableTrueJSON.utf8))
        let importedFresh = try PortablePreferencesStore.applyBundle(decodedFresh, into: freshDefaults)
        XCTAssertFalse(importedFresh.quotaSettings.disableKeychainAccess)
        XCTAssertFalse(QuotaDisplayPersistence.load(from: freshDefaults).disableKeychainAccess)
    }

    func testImportPreviewSurfacesSecuritySensitiveChangesAndStrippedEndpoints() throws {
        var current = QuotaDisplaySettings.default
        current.setDisableKeychainAccess(true)

        let endpoint = CustomProviderEndpointConfig(
            urlString: "https://gateway.example.com/v1/credits",
            remainingPath: "data.remaining_usd"
        )
        var incoming = QuotaDisplaySettings.default
        incoming.setDisableKeychainAccess(false)
        incoming.customProviders = [
            CustomProviderEntry(key: "my-gateway", displayName: "My Gateway", endpoint: endpoint)
        ]

        let preview = PortablePreferencesImportPreview(
            fileURL: URL(filePath: "/tmp/shared-prefs.json"),
            bundle: PortablePreferencesBundle(quotaSettings: incoming, subscriptions: [:]),
            currentSettings: current,
            currentSubscriptions: [:]
        )

        XCTAssertTrue(preview.hasSecuritySensitiveNotices)
        XCTAssertTrue(preview.preservesMachineLocalKeychainPolicy)
        XCTAssertEqual(preview.strippedCustomProviderEndpoints.map(\.key), ["my-gateway"])

        let endpointWarningEN = try XCTUnwrap(preview.strippedCustomEndpointsWarning(chinese: false))
        let endpointWarningZH = try XCTUnwrap(preview.strippedCustomEndpointsWarning(chinese: true))
        XCTAssertTrue(endpointWarningEN.contains("My Gateway"))
        XCTAssertTrue(endpointWarningEN.contains("https://gateway.example.com/v1/credits"))
        XCTAssertNotEqual(endpointWarningEN, endpointWarningZH)

        let keychainWarningEN = try XCTUnwrap(preview.keychainPolicyPreservedWarning(chinese: false))
        let keychainWarningZH = try XCTUnwrap(preview.keychainPolicyPreservedWarning(chinese: true))
        XCTAssertNotEqual(keychainWarningEN, keychainWarningZH)

        XCTAssertEqual(preview.securityWarnings(chinese: false).count, 2)
        XCTAssertEqual(preview.securityWarnings(chinese: true).count, 2)
    }
}
