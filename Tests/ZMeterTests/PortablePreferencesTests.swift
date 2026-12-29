import Foundation
import XCTest
@testable import ZMeterCore

final class PortablePreferencesTests: XCTestCase {
    private func makeIsolatedDefaults() throws -> (suiteName: String, defaults: UserDefaults) {
        let suiteName = "com.zmeter.tests.portable.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return (suiteName, defaults)
    }

    static func makeSampleBundle() -> PortablePreferencesBundle {
        let settings = QuotaDisplaySettings(
            statusBarStyle: .bars,
            ringStyle: .progressiveRainbow,
            readoutMode: .percentAndReset,
            quotaOrientation: .used,
            providerStyles: ["claude": .monochromeBars, "codex": .progressiveRings],
            statusBarProviderKeys: ["claude", "codex"],
            todayCardProviderKeys: ["glm"],
            hiddenProviderKeys: ["gemini"],
            hasCustomized: true,
            refreshInterval: .fiveMinutes
        )
        let subID1 = UUID(uuidString: "11111111-1111-1111-1111-111111111111") ?? UUID()
        let subID2 = UUID(uuidString: "22222222-2222-2222-2222-222222222222") ?? UUID()
        let subscriptions: [String: [AgentSubscription]] = [
            "claude": [
                AgentSubscription(id: subID1, amount: 200, currency: .usd, cycle: .monthly, startDate: "2026-01-15")
            ],
            "codex": [
                AgentSubscription(id: subID2, amount: 20, currency: .usd, cycle: .monthly)
            ]
        ]
        return PortablePreferencesBundle(
            schemaVersion: PortablePreferencesBundle.currentSchemaVersion,
            quotaSettings: settings,
            subscriptions: subscriptions
        )
    }

    func testBundleRoundTripEncodingIsPrettyPrintedAndSorted() throws {
        let bundle = Self.makeSampleBundle()
        let encodedData = try PortablePreferencesStore.encode(bundle)
        let jsonString = try XCTUnwrap(String(bytes: encodedData, encoding: .utf8))

        XCTAssertTrue(jsonString.contains("\n"))
        let quotaIndex = try XCTUnwrap(jsonString.range(of: "\"quotaSettings\"")?.lowerBound)
        let schemaIndex = try XCTUnwrap(jsonString.range(of: "\"schemaVersion\"")?.lowerBound)
        let subsIndex = try XCTUnwrap(jsonString.range(of: "\"subscriptions\"")?.lowerBound)
        XCTAssertLessThan(quotaIndex, schemaIndex)
        XCTAssertLessThan(schemaIndex, subsIndex)

        let decoded = try PortablePreferencesStore.decode(from: encodedData)
        XCTAssertEqual(decoded, bundle)
        XCTAssertEqual(decoded.schemaVersion, 1)
    }

    func testStrictValidationRejectsInvalidBundlesWithoutMutatingDefaults() throws {
        let (_, defaults) = try makeIsolatedDefaults()
        let original = Self.makeSampleBundle()
        QuotaDisplayPersistence.save(original.quotaSettings, to: defaults)
        SubscriptionPersistence.save(original.subscriptions, to: defaults)

        let cases = Self.invalidPayloadCases()
        for (payload, expectedError) in cases {
            assertImportRejected(payload, expectedError: expectedError, defaults: defaults, original: original)
        }

        let validData = try PortablePreferencesStore.encode(original)
        let decoded = try PortablePreferencesStore.decode(from: validData)
        let imported = try PortablePreferencesStore.applyBundle(decoded, into: defaults)
        XCTAssertEqual(imported, original)
    }

    private static func invalidPayloadCases() -> [(String, PortablePreferencesError)] {
        [
            ("", .emptyInput),
            ("[]", .invalidRootObject),
            ("{bad json", .malformedJSON("")),
            (
                #"{"schemaVersion":2,"quotaSettings":{},"subscriptions":{}}"#,
                .unsupportedSchemaVersion(found: 2, supported: 1)
            ),
            (#"{"quotaSettings":{},"subscriptions":{}}"#, .missingSchemaVersion),
            (#"{"schemaVersion":"1","quotaSettings":{},"subscriptions":{}}"#, .invalidField("schemaVersion")),
            (
                #"{"schemaVersion":1,"quotaSettings":{},"subscriptions":{},"apiKey":"sk","tokscalePath":"/bin/t"}"#,
                .unknownTopLevelKeys(["apiKey", "tokscalePath"])
            ),
            (#"{"schemaVersion":1,"quotaSettings":{}}"#, .missingRequiredField("subscriptions")),
            (#"{"schemaVersion":1,"subscriptions":{}}"#, .missingRequiredField("quotaSettings"))
        ]
    }

    private func assertImportRejected(
        _ payload: String,
        expectedError: PortablePreferencesError,
        defaults: UserDefaults,
        original: PortablePreferencesBundle
    ) {
        XCTAssertThrowsError(
            try PortablePreferencesStore.decode(from: Data(payload.utf8))
        ) { error in
            let prefError = error as? PortablePreferencesError
            XCTAssertNotNil(prefError)
            if case .malformedJSON = expectedError {
                if case .malformedJSON = prefError {} else {
                    XCTFail("Expected malformedJSON, got \(String(describing: prefError))")
                }
            } else {
                XCTAssertEqual(prefError, expectedError)
            }
        }
        XCTAssertEqual(QuotaDisplayPersistence.load(from: defaults), original.quotaSettings)
        XCTAssertEqual(SubscriptionPersistence.load(from: defaults), original.subscriptions)
    }

    func testSanitizesProviderKeysThresholdsAndSubscriptionsOnImport() throws {
        let (_, defaults) = try makeIsolatedDefaults()
        let dupID = UUID(uuidString: "33333333-3333-3333-3333-333333333333") ?? UUID()
        let rawJSON = """
        {
          "schemaVersion": 1,
          "quotaSettings": {
            "statusBarStyle": "rings", "ringStyle": "monochrome",
            "readoutMode": "percent", "quotaOrientation": "remaining",
            "providerStyles": { "CLAUDE": "monochromeBars", "  ": "bars" },
            "statusBarProviderKeys": ["CLAUDE", "claude", "codex", "glm", "gemini", "minimax"],
            "todayCardProviderKeys": ["gemini", "minimax"],
            "hiddenProviderKeys": ["GEMINI", "gemini"],
            "hasCustomized": true, "alertsEnabled": true,
            "lowThresholdPercent": 150, "notifyOnReset": true,
            "refreshInterval": "fifteenMinutes"
          },
          "subscriptions": {
            "  CLAUDE  ": [
              { "id": "\(dupID.uuidString)", "amount": 100, "currency": "usd", "cycle": "monthly" },
              { "id": "\(dupID.uuidString)", "amount": 100, "currency": "usd", "cycle": "monthly" },
              { "amount": 0, "currency": "usd", "cycle": "monthly" }
            ],
            "   ": [{ "amount": 50, "currency": "usd", "cycle": "monthly" }]
          }
        }
        """

        let decoded = try PortablePreferencesStore.decode(from: Data(rawJSON.utf8))
        let imported = try PortablePreferencesStore.applyBundle(decoded, into: defaults)
        XCTAssertEqual(imported.quotaSettings.hiddenProviderKeys, ["gemini"])
        XCTAssertEqual(imported.quotaSettings.statusBarProviderKeys, ["claude", "codex", "glm"])
        XCTAssertEqual(imported.quotaSettings.todayCardProviderKeys, ["minimax"])
        XCTAssertEqual(imported.quotaSettings.providerStyles, ["claude": .monochromeBars])
        XCTAssertEqual(imported.subscriptions.keys.sorted(), ["claude"])
        XCTAssertEqual(imported.subscriptions["claude"]?.count, 1)
        XCTAssertEqual(imported.subscriptions["claude"]?.first?.id, dupID)
    }

    func testExcludesSecretsLaunchAtLoginAndMachineLocalBinaryPaths() throws {
        let (_, sourceDefaults) = try makeIsolatedDefaults()
        let (_, targetDefaults) = try makeIsolatedDefaults()

        let sample = Self.makeSampleBundle()
        QuotaDisplayPersistence.save(sample.quotaSettings, to: sourceDefaults)
        SubscriptionPersistence.save(sample.subscriptions, to: sourceDefaults)
        sourceDefaults.set("/opt/homebrew/bin/tokscale", forKey: TokscaleService.CLITool.tokscale.defaultsKey)
        sourceDefaults.set("/opt/homebrew/bin/omp", forKey: TokscaleService.CLITool.omp.defaultsKey)
        sourceDefaults.set("/usr/local/bin/agy", forKey: TokscaleService.CLITool.agy.defaultsKey)

        let jsonData = try PortablePreferencesStore
            .encode(PortablePreferencesStore.exportBundle(from: sourceDefaults))
        let json = try XCTUnwrap(String(bytes: jsonData, encoding: .utf8))
        for forbidden in [
            "tokscalePath",
            "ompPath",
            "agyPath",
            "/opt/homebrew/bin",
            "apiKey",
            "keychain",
            "launchAtLogin"
        ] {
            XCTAssertFalse(json.contains(forbidden), "Exported JSON must not contain '\(forbidden)'")
        }

        targetDefaults.set("/custom/local/tokscale", forKey: TokscaleService.CLITool.tokscale.defaultsKey)
        targetDefaults.set("/custom/local/omp", forKey: TokscaleService.CLITool.omp.defaultsKey)

        let decoded = try PortablePreferencesStore.decode(from: jsonData)
        try PortablePreferencesStore.applyBundle(decoded, into: targetDefaults)
        XCTAssertEqual(
            targetDefaults.string(forKey: TokscaleService.CLITool.tokscale.defaultsKey),
            "/custom/local/tokscale"
        )
        XCTAssertEqual(targetDefaults.string(forKey: TokscaleService.CLITool.omp.defaultsKey), "/custom/local/omp")
        XCTAssertEqual(QuotaDisplayPersistence.load(from: targetDefaults), sample.quotaSettings)
        XCTAssertEqual(SubscriptionPersistence.load(from: targetDefaults), sample.subscriptions)
    }

    func testExportStripsLocalAPISettings() throws {
        let (_, sourceDefaults) = try makeIsolatedDefaults()

        var sourceSettings = Self.makeSampleBundle().quotaSettings
        sourceSettings.setLocalAPIEnabled(true)
        sourceSettings.setLocalAPIPort(20480)
        QuotaDisplayPersistence.save(sourceSettings, to: sourceDefaults)

        let exported = PortablePreferencesStore.exportBundle(from: sourceDefaults)
        XCTAssertFalse(exported.quotaSettings.localAPIEnabled)
        XCTAssertEqual(exported.quotaSettings.localAPIPort, QuotaDisplaySettings.defaultLocalAPIPort)

        let jsonData = try PortablePreferencesStore.encode(exported)
        let json = try XCTUnwrap(String(bytes: jsonData, encoding: .utf8))
        XCTAssertFalse(json.contains("\"localAPIEnabled\" : true"))
        XCTAssertFalse(json.contains("20480"))
    }

    func testImportPreservesMachineLocalAPISettingsForDisabledAndEnabledTargets() throws {
        let (_, freshDefaults) = try makeIsolatedDefaults()
        let (_, enabledDefaults) = try makeIsolatedDefaults()

        let craftedJSON = """
        {
          "schemaVersion": 1,
          "quotaSettings": {
            "statusBarStyle": "bars",
            "localAPIEnabled": true,
            "localAPIPort": 19999
          },
          "subscriptions": {}
        }
        """

        let decodedFresh = try PortablePreferencesStore.decode(from: Data(craftedJSON.utf8))
        let importedIntoFresh = try PortablePreferencesStore.applyBundle(
            decodedFresh,
            into: freshDefaults
        )
        XCTAssertEqual(importedIntoFresh.quotaSettings.statusBarStyle, .bars)
        XCTAssertFalse(importedIntoFresh.quotaSettings.localAPIEnabled)
        XCTAssertEqual(importedIntoFresh.quotaSettings.localAPIPort, QuotaDisplaySettings.defaultLocalAPIPort)
        let persistedFresh = QuotaDisplayPersistence.load(from: freshDefaults)
        XCTAssertFalse(persistedFresh.localAPIEnabled)
        XCTAssertEqual(persistedFresh.localAPIPort, QuotaDisplaySettings.defaultLocalAPIPort)

        var existingEnabled = QuotaDisplaySettings.default
        existingEnabled.setLocalAPIEnabled(true)
        existingEnabled.setLocalAPIPort(21234)
        QuotaDisplayPersistence.save(existingEnabled, to: enabledDefaults)

        let decodedEnabled = try PortablePreferencesStore.decode(from: Data(craftedJSON.utf8))
        let importedIntoEnabled = try PortablePreferencesStore.applyBundle(
            decodedEnabled,
            into: enabledDefaults
        )
        XCTAssertEqual(importedIntoEnabled.quotaSettings.statusBarStyle, .bars)
        XCTAssertTrue(importedIntoEnabled.quotaSettings.localAPIEnabled)
        XCTAssertEqual(importedIntoEnabled.quotaSettings.localAPIPort, 21234)
        let persistedEnabled = QuotaDisplayPersistence.load(from: enabledDefaults)
        XCTAssertTrue(persistedEnabled.localAPIEnabled)
        XCTAssertEqual(persistedEnabled.localAPIPort, 21234)
    }

    func testResetTimeDisplayStyleRoundTripsAndCountsInImportPreview() throws {
        var incomingSettings = QuotaDisplaySettings.default
        incomingSettings.setResetTimeDisplayStyle(.countdownAndClock)
        let bundle = PortablePreferencesBundle(
            schemaVersion: PortablePreferencesBundle.currentSchemaVersion,
            quotaSettings: incomingSettings,
            subscriptions: [:]
        )

        let encoded = try PortablePreferencesStore.encode(bundle)
        let decoded = try PortablePreferencesStore.decode(from: encoded)
        XCTAssertEqual(decoded.quotaSettings.resetTimeDisplayStyle, .countdownAndClock)

        let preview = PortablePreferencesImportPreview(
            fileURL: URL(filePath: "/tmp/zmeter-reset-style.json"),
            bundle: decoded,
            currentSettings: .default,
            currentSubscriptions: [:]
        )
        XCTAssertEqual(preview.displayChangeCount, 1)
    }
}
