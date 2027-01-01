import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore
@testable import ZMeterShared

@MainActor
final class StatusColorOverridesTests: XCTestCase {
    func testLegacyQuotaDisplaySettingsJSONDefaultsToStandardStatusColors() throws {
        let legacyJSON = Data(#"{"statusBarStyle":"bars","readoutMode":"tokens"}"#.utf8)
        let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: legacyJSON)

        XCTAssertFalse(decoded.highContrastStatusColors)
        XCTAssertEqual(decoded.statusColorOverrides, .empty)
        XCTAssertTrue(decoded.statusColorOverrides.isEmpty)
    }

    func testQuotaDisplaySettingsStatusColorsRoundTripAndSanitization() throws {
        var settings = QuotaDisplaySettings.default
        settings.setHighContrastStatusColors(true)
        settings.setStatusColorOverride("  #12ab34 ", for: .positive)
        settings.setStatusColorOverride("ffaa00", for: .warning)
        settings.setStatusColorOverride("#nothex", for: .critical)

        XCTAssertTrue(settings.highContrastStatusColors)
        XCTAssertEqual(settings.statusColorOverrides.positive, "#12AB34")
        XCTAssertEqual(settings.statusColorOverrides.warning, "#FFAA00")
        XCTAssertNil(settings.statusColorOverrides.critical)

        let sanitized = settings.sanitized
        XCTAssertTrue(sanitized.highContrastStatusColors)
        XCTAssertEqual(sanitized.statusColorOverrides, settings.statusColorOverrides)

        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: encoded)
        XCTAssertEqual(decoded.highContrastStatusColors, true)
        XCTAssertEqual(decoded.statusColorOverrides.positive, "#12AB34")
        XCTAssertEqual(decoded.statusColorOverrides.warning, "#FFAA00")
        XCTAssertNil(decoded.statusColorOverrides.critical)

        settings.resetStatusColorOverrides()
        XCTAssertTrue(settings.statusColorOverrides.isEmpty)
        XCTAssertTrue(settings.highContrastStatusColors)
    }

    func testStatusColorOverridesHexNormalizationAndMalformedRejection() throws {
        XCTAssertEqual(StatusColorOverrides.normalizeHex("#00aaff"), "#00AAFF")
        XCTAssertEqual(StatusColorOverrides.normalizeHex("00aaff"), "#00AAFF")
        XCTAssertEqual(StatusColorOverrides.normalizeHex("  #AbCdEf \n"), "#ABCDEF")

        let invalidInputs: [String?] = [
            nil,
            "",
            "   ",
            "#",
            "#F00",
            "F00",
            "#12345",
            "#1234567",
            "#11223344",
            "#GGGGGG",
            "rgb(0,0,0)",
            "#12345Z"
        ]
        for invalid in invalidInputs {
            XCTAssertNil(StatusColorOverrides.normalizeHex(invalid), "Expected nil for \(String(describing: invalid))")
            XCTAssertNil(StatusColorOverrides.parseRGBComponents(invalid))
        }

        let malformedJSON = Data(
            ##"{"positive":"#00ff88","warning":"#FFF","critical":"invalid","extra":123}"##.utf8
        )
        let decoded = try JSONDecoder().decode(StatusColorOverrides.self, from: malformedJSON)
        XCTAssertEqual(decoded.positive, "#00FF88")
        XCTAssertNil(decoded.warning)
        XCTAssertNil(decoded.critical)
    }

    func testPortablePreferencesSanitizesMalformedStatusColorOverrides() throws {
        let bundleJSON = Data(
            """
            {
              "schemaVersion": \(PortablePreferencesBundle.currentSchemaVersion),
              "quotaSettings": {
                "highContrastStatusColors": true,
                "statusColorOverrides": {
                  "positive": "10b981",
                  "warning": "#FFF",
                  "critical": "#ZZZZZZ"
                }
              },
              "subscriptions": {}
            }
            """.utf8
        )
        let decodedBundle = try PortablePreferencesStore.decode(from: bundleJSON)
        XCTAssertTrue(decodedBundle.quotaSettings.highContrastStatusColors)
        XCTAssertEqual(decodedBundle.quotaSettings.statusColorOverrides.positive, "#10B981")
        XCTAssertNil(decodedBundle.quotaSettings.statusColorOverrides.warning)
        XCTAssertNil(decodedBundle.quotaSettings.statusColorOverrides.critical)

        let preview = PortablePreferencesImportPreview(
            fileURL: URL(filePath: "/tmp/zmeter-status-colors.json"),
            bundle: decodedBundle,
            currentSettings: .default,
            currentSubscriptions: [:]
        )
        XCTAssertEqual(preview.displayChangeCount, 2)
    }

    func testSharedQuotaColorsPrecedenceAndIncreaseContrast() {
        let overrides = StatusColorOverrides(positive: "#112233", warning: "#FFF", critical: nil)
        let expectedOverride = SharedQuotaColors.RGBColor(
            red: 0x11 / 255.0,
            green: 0x22 / 255.0,
            blue: 0x33 / 255.0
        )

        // 1. Valid user override beats both high-contrast and standard palettes.
        for scheme in [ColorScheme.light, .dark] {
            for highContrast in [false, true] {
                let resolved = SharedQuotaColors.resolvedRGB(
                    for: .positive,
                    colorScheme: scheme,
                    highContrast: highContrast,
                    overrides: overrides
                )
                XCTAssertEqual(resolved, expectedOverride)
            }
        }

        // 2. Missing or malformed override falls back to high-contrast when enabled.
        for scheme in [ColorScheme.light, .dark] {
            for level in [StatusColorLevel.warning, .critical] {
                let resolvedHighContrast = SharedQuotaColors.resolvedRGB(
                    for: level,
                    colorScheme: scheme,
                    highContrast: true,
                    overrides: overrides
                )
                XCTAssertEqual(
                    resolvedHighContrast,
                    SharedQuotaColors.highContrastRGB(for: level, colorScheme: scheme)
                )

                let resolvedStandard = SharedQuotaColors.resolvedRGB(
                    for: level,
                    colorScheme: scheme,
                    highContrast: false,
                    overrides: overrides
                )
                XCTAssertNotEqual(resolvedHighContrast, resolvedStandard)
            }
        }

        // 3. System Increase Contrast activates high-contrast palette automatically.
        let standardPrefs = StatusColorPreferences(highContrast: false, overrides: .empty)
        XCTAssertFalse(standardPrefs.effectiveHighContrast(for: .standard))
        XCTAssertTrue(standardPrefs.effectiveHighContrast(for: .increased))

        let highContrastPrefs = StatusColorPreferences(highContrast: true, overrides: .empty)
        XCTAssertTrue(highContrastPrefs.effectiveHighContrast(for: .standard))
        XCTAssertTrue(highContrastPrefs.effectiveHighContrast(for: .increased))

        // 4. Monochrome bars continue to ignore status color tones.
        XCTAssertEqual(QuotaBarPair.fillTone(remainingPercent: 5, pace: nil, monochrome: true), .primary)
        XCTAssertEqual(QuotaBarPair.fillTone(remainingPercent: 30, pace: nil, monochrome: true), .primary)
        XCTAssertEqual(QuotaBarPair.fillTone(remainingPercent: 90, pace: nil, monochrome: true), .primary)
    }

    func testHighContrastPalettesClearWCAG45To1ContrastRatio() {
        let darkBackgrounds = [
            SharedQuotaColors.RGBColor(red: 0, green: 0, blue: 0),
            SharedQuotaColors.RGBColor(red: 0x1E / 255.0, green: 0x1E / 255.0, blue: 0x1E / 255.0),
            SharedQuotaColors.RGBColor(red: 0x26 / 255.0, green: 0x26 / 255.0, blue: 0x26 / 255.0)
        ]
        let lightBackgrounds = [
            SharedQuotaColors.RGBColor(red: 1, green: 1, blue: 1),
            SharedQuotaColors.RGBColor(red: 0xF2 / 255.0, green: 0xF2 / 255.0, blue: 0xF7 / 255.0),
            SharedQuotaColors.RGBColor(red: 0xE8 / 255.0, green: 0xE8 / 255.0, blue: 0xED / 255.0)
        ]

        let darkColors: [(String, SharedQuotaColors.RGBColor)] = [
            ("dark.positive", SharedQuotaColors.highContrastRGB(for: .positive, colorScheme: .dark)),
            ("dark.warning", SharedQuotaColors.highContrastRGB(for: .warning, colorScheme: .dark)),
            ("dark.critical", SharedQuotaColors.highContrastRGB(for: .critical, colorScheme: .dark)),
            ("dark.maintenance", SharedQuotaColors.highContrastMaintenanceRGB(for: .dark)),
            ("dark.partialOutage", SharedQuotaColors.highContrastPartialOutageRGB(for: .dark))
        ]
        for (name, color) in darkColors {
            for background in darkBackgrounds {
                let ratio = color.contrastRatio(against: background)
                XCTAssertGreaterThanOrEqual(
                    ratio,
                    4.5,
                    "\(name) contrast ratio \(ratio) fell below 4.5:1"
                )
            }
        }

        let lightColors: [(String, SharedQuotaColors.RGBColor)] = [
            ("light.positive", SharedQuotaColors.highContrastRGB(for: .positive, colorScheme: .light)),
            ("light.warning", SharedQuotaColors.highContrastRGB(for: .warning, colorScheme: .light)),
            ("light.critical", SharedQuotaColors.highContrastRGB(for: .critical, colorScheme: .light)),
            ("light.maintenance", SharedQuotaColors.highContrastMaintenanceRGB(for: .light)),
            ("light.partialOutage", SharedQuotaColors.highContrastPartialOutageRGB(for: .light))
        ]
        for (name, color) in lightColors {
            for background in lightBackgrounds {
                let ratio = color.contrastRatio(against: background)
                XCTAssertGreaterThanOrEqual(
                    ratio,
                    4.5,
                    "\(name) contrast ratio \(ratio) fell below 4.5:1"
                )
            }
        }
    }

    func testStatusBarContentEqualityAndSlicingPreserveStatusColorPreferences() {
        let quota = ProviderQuota(
            provider: "Claude",
            plan: "Max",
            sessionRemainingPercent: 75,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 45,
            weeklyResetsAt: nil,
            metrics: []
        )
        let mode = StatusBarQuotaMode.bars([quota])
        let base = StatusBarContent(
            mode: mode,
            formattedTodayTokens: "12.3K"
        )
        let highContrast = StatusBarContent(
            mode: mode,
            formattedTodayTokens: "12.3K",
            highContrastStatusColors: true
        )
        let customOverride = StatusBarContent(
            mode: mode,
            formattedTodayTokens: "12.3K",
            highContrastStatusColors: true,
            statusColorOverrides: StatusColorOverrides(positive: "#22C55E")
        )

        XCTAssertNotEqual(base, highContrast)
        XCTAssertNotEqual(highContrast, customOverride)

        guard let item = mode.items.first else {
            XCTFail("Expected status bar item")
            return
        }
        let sliced = customOverride.sliced(for: item)
        XCTAssertTrue(sliced.highContrastStatusColors)
        XCTAssertEqual(sliced.statusColorOverrides, StatusColorOverrides(positive: "#22C55E"))
    }

    func testHexStringConversionFromSwiftUIColor() {
        let color = Color(red: 0x3A / 255.0, green: 0x7F / 255.0, blue: 0xC1 / 255.0)
        XCTAssertEqual(QuotaSettingsView.hexString(from: color), "#3A7FC1")
    }
}
