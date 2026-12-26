import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class MultiTierAlertSettingsTests: XCTestCase {
    func testAlertThresholdsSanitizationDeduplicationAndFiveItemCap() {
        let sanitized = QuotaDisplaySettings.sanitizeThresholds([5, 100, 25, 0, -3, 15, 25, 42, 10, 1, 99])
        XCTAssertEqual(sanitized, [99, 42, 25, 15, 10])

        var settings = QuotaDisplaySettings(alertThresholds: [10, 25, 10, 5, 0, 100])
        XCTAssertEqual(settings.alertThresholds, [25, 10, 5])
        XCTAssertEqual(settings.lowThresholdPercent, 25)
        XCTAssertFalse(settings.paceAlertsEnabled)

        XCTAssertTrue(settings.addAlertThreshold(20))
        XCTAssertEqual(settings.alertThresholds, [25, 20, 10, 5])
        XCTAssertFalse(settings.addAlertThreshold(20))
        XCTAssertFalse(settings.addAlertThreshold(0))
        XCTAssertFalse(settings.addAlertThreshold(100))

        XCTAssertTrue(settings.toggleAlertThreshold(15))
        XCTAssertEqual(settings.alertThresholds, [25, 20, 15, 10, 5])

        XCTAssertFalse(settings.addAlertThreshold(1))
        XCTAssertFalse(settings.toggleAlertThreshold(1))
        XCTAssertTrue(settings.toggleAlertThreshold(15))
        XCTAssertEqual(settings.alertThresholds, [25, 20, 10, 5])

        settings.removeAlertThreshold(5)
        XCTAssertEqual(settings.alertThresholds, [25, 20, 10])

        settings.setPaceAlertsEnabled(true)
        XCTAssertTrue(settings.paceAlertsEnabled)
    }

    func testLegacyLowThresholdDecodingInQuotaDisplaySettings() throws {
        let legacyJSON = """
        {
          "alertsEnabled": true,
          "lowThresholdPercent": 25,
          "notifyOnReset": true
        }
        """
        let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.alertThresholds, [25])
        XCTAssertEqual(decoded.lowThresholdPercent, 25)
        XCTAssertFalse(decoded.paceAlertsEnabled)

        let customLegacyJSON = """
        {
          "alertsEnabled": true,
          "lowThresholdPercent": 42,
          "notifyOnReset": false
        }
        """
        let decodedCustom = try JSONDecoder().decode(QuotaDisplaySettings.self, from: Data(customLegacyJSON.utf8))
        XCTAssertEqual(decodedCustom.alertThresholds, [42])
        XCTAssertEqual(decodedCustom.lowThresholdPercent, 42)
        XCTAssertFalse(decodedCustom.paceAlertsEnabled)
    }

    func testPortablePreferencesV1BackwardCompatibilityAndRoundTrip() throws {
        let portableV1JSON = """
        {
          "schemaVersion": 1,
          "quotaSettings": {
            "alertsEnabled": true,
            "lowThresholdPercent": 10,
            "notifyOnReset": true
          },
          "subscriptions": {}
        }
        """
        let bundle = try PortablePreferencesStore.decode(from: Data(portableV1JSON.utf8))
        XCTAssertEqual(bundle.schemaVersion, 1)
        XCTAssertEqual(bundle.quotaSettings.alertThresholds, [10])
        XCTAssertEqual(bundle.quotaSettings.lowThresholdPercent, 10)
        XCTAssertFalse(bundle.quotaSettings.paceAlertsEnabled)

        let modern = PortablePreferencesBundle(
            quotaSettings: QuotaDisplaySettings(
                alertsEnabled: true,
                alertThresholds: [25, 10, 5],
                paceAlertsEnabled: true,
                notifyOnReset: true
            ),
            subscriptions: [:]
        )
        let encoded = try PortablePreferencesStore.encode(modern)
        let roundTripped = try PortablePreferencesStore.decode(from: encoded)
        XCTAssertEqual(roundTripped.quotaSettings.alertThresholds, [25, 10, 5])
        XCTAssertTrue(roundTripped.quotaSettings.paceAlertsEnabled)
    }

    func testAlertThresholdInputParserValidation() {
        XCTAssertEqual(QuotaAlertThresholdInputParser.parse("20"), 20)
        XCTAssertEqual(QuotaAlertThresholdInputParser.parse("20%"), 20)
        XCTAssertEqual(QuotaAlertThresholdInputParser.parse("  5 % "), 5)
        XCTAssertEqual(QuotaAlertThresholdInputParser.parse("1"), 1)
        XCTAssertEqual(QuotaAlertThresholdInputParser.parse("99%"), 99)
        XCTAssertNil(QuotaAlertThresholdInputParser.parse(""))
        XCTAssertNil(QuotaAlertThresholdInputParser.parse("0"))
        XCTAssertNil(QuotaAlertThresholdInputParser.parse("100"))
        XCTAssertNil(QuotaAlertThresholdInputParser.parse("-5"))
        XCTAssertNil(QuotaAlertThresholdInputParser.parse("abc"))
        XCTAssertNil(QuotaAlertThresholdInputParser.parse("15.5"))
    }
}
