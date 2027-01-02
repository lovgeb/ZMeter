import Foundation
import SwiftUI
import XCTest
@testable import ZMeterCore
@testable import ZMeterShared

final class StatusColorPropagationTests: XCTestCase {
    private func makePace(tier: QuotaPaceTier, paceRatio: Double) -> QuotaPaceAssessment {
        QuotaPaceAssessment(
            elapsedFraction: 0.5,
            remainingTimeFraction: 0.5,
            remainingFraction: 0.4,
            usedFraction: 0.6,
            timeUntilReset: 3600,
            paceRatio: paceRatio,
            tier: tier,
            projectedDepletionInterval: nil,
            projectedDepletionDate: nil,
            shortfallBeforeReset: nil,
            isExhausted: false,
            lastsUntilReset: true
        )
    }

    private func makeSnapshot(
        displaySettings: QuotaDisplaySettings,
        now: Date = Date(timeIntervalSince1970: 1_760_000_000)
    ) -> WidgetSnapshot {
        let quota = ProviderQuota(
            provider: "Claude",
            plan: "Max",
            sessionRemainingPercent: 75,
            sessionResetsAt: now.addingTimeInterval(3600),
            weeklyRemainingPercent: 45,
            weeklyResetsAt: now.addingTimeInterval(86400),
            metrics: []
        )
        return WidgetSnapshot(
            generatedAt: now,
            tokenTotals: WidgetTokenTotals(todayTokens: 1000, weekTokens: 5000),
            quotas: [quota],
            displaySettings: displaySettings
        )
    }

    func testHealthColorRespectsHighContrastPalette() {
        let hot = makePace(tier: .runningHot, paceRatio: 1.4)
        let warn = makePace(tier: .onTrack, paceRatio: 1.05)
        let onTrack = makePace(tier: .onTrack, paceRatio: 0.9)

        for scheme in [ColorScheme.dark, ColorScheme.light] {
            XCTAssertEqual(
                SharedQuotaColors.healthColor(
                    remainingPercent: 80,
                    pace: onTrack,
                    isWeekly: false,
                    colorScheme: scheme,
                    highContrast: true
                ),
                SharedQuotaColors.positive(for: scheme, highContrast: true)
            )
            XCTAssertEqual(
                SharedQuotaColors.healthColor(
                    remainingPercent: 80,
                    pace: onTrack,
                    isWeekly: true,
                    colorScheme: scheme,
                    highContrast: true
                ),
                SharedQuotaColors.maintenance(for: scheme, highContrast: true)
            )
            XCTAssertEqual(
                SharedQuotaColors.healthColor(
                    remainingPercent: 80,
                    pace: warn,
                    isWeekly: false,
                    colorScheme: scheme,
                    highContrast: true
                ),
                SharedQuotaColors.warning(for: scheme, highContrast: true)
            )
            XCTAssertEqual(
                SharedQuotaColors.healthColor(
                    remainingPercent: 80,
                    pace: hot,
                    isWeekly: false,
                    colorScheme: scheme,
                    highContrast: true
                ),
                SharedQuotaColors.critical(for: scheme, highContrast: true)
            )
        }
    }

    func testHealthColorRespectsOverridePrecedence() {
        let overrides = StatusColorOverrides(
            positive: "#11AA55",
            warning: "#EEAA00",
            critical: "#DD2244"
        )
        let hot = makePace(tier: .runningHot, paceRatio: 1.4)
        let warn = makePace(tier: .onTrack, paceRatio: 1.05)
        let onTrack = makePace(tier: .onTrack, paceRatio: 0.9)

        for scheme in [ColorScheme.dark, ColorScheme.light] {
            for highContrast in [false, true] {
                XCTAssertEqual(
                    SharedQuotaColors.healthColor(
                        remainingPercent: 80,
                        pace: onTrack,
                        isWeekly: false,
                        colorScheme: scheme,
                        highContrast: highContrast,
                        overrides: overrides
                    ),
                    SharedQuotaColors.positive(for: scheme, highContrast: highContrast, overrides: overrides)
                )
                XCTAssertEqual(
                    SharedQuotaColors.healthColor(
                        remainingPercent: 80,
                        pace: warn,
                        isWeekly: false,
                        colorScheme: scheme,
                        highContrast: highContrast,
                        overrides: overrides
                    ),
                    SharedQuotaColors.warning(for: scheme, highContrast: highContrast, overrides: overrides)
                )
                XCTAssertEqual(
                    SharedQuotaColors.healthColor(
                        remainingPercent: 80,
                        pace: hot,
                        isWeekly: true,
                        colorScheme: scheme,
                        highContrast: highContrast,
                        overrides: overrides
                    ),
                    SharedQuotaColors.critical(for: scheme, highContrast: highContrast, overrides: overrides)
                )
            }
        }
    }

    func testHealthColorMonochromeModeIgnoresHighContrastAndOverrides() {
        let overrides = StatusColorOverrides(
            positive: "#11AA55",
            warning: "#EEAA00",
            critical: "#DD2244"
        )
        let hot = makePace(tier: .runningHot, paceRatio: 1.4)

        for scheme in [ColorScheme.dark, ColorScheme.light] {
            XCTAssertEqual(
                SharedQuotaColors.healthColor(
                    remainingPercent: 10,
                    pace: hot,
                    isWeekly: false,
                    isFullColor: false,
                    colorScheme: scheme,
                    highContrast: true,
                    overrides: overrides
                ),
                .primary
            )
        }
    }

    func testWidgetSnapshotRenderFingerprintTracksStatusColorChanges() {
        let baseSettings = QuotaDisplaySettings.default
        let baseSnapshot = makeSnapshot(displaySettings: baseSettings)

        var highContrastSettings = baseSettings
        highContrastSettings.setHighContrastStatusColors(true)
        let highContrastSnapshot = makeSnapshot(displaySettings: highContrastSettings)

        var overrideSettings = highContrastSettings
        overrideSettings.setStatusColorOverride("#22C55E", for: .positive)
        let overrideSnapshot = makeSnapshot(displaySettings: overrideSettings)

        var warningOverrideSettings = overrideSettings
        warningOverrideSettings.setStatusColorOverride("#F59E0B", for: .warning)
        let warningOverrideSnapshot = makeSnapshot(displaySettings: warningOverrideSettings)

        var malformedSettings = baseSettings
        malformedSettings.setStatusColorOverride("#bad", for: .critical)
        let malformedSnapshot = makeSnapshot(displaySettings: malformedSettings)

        XCTAssertEqual(baseSnapshot.renderFingerprint, malformedSnapshot.renderFingerprint)
        XCTAssertNotEqual(baseSnapshot.renderFingerprint, highContrastSnapshot.renderFingerprint)
        XCTAssertNotEqual(highContrastSnapshot.renderFingerprint, overrideSnapshot.renderFingerprint)
        XCTAssertNotEqual(overrideSnapshot.renderFingerprint, warningOverrideSnapshot.renderFingerprint)
        XCTAssertTrue(highContrastSnapshot.renderFingerprint.highContrastStatusColors)
        XCTAssertEqual(
            overrideSnapshot.renderFingerprint.statusColorOverrides,
            StatusColorOverrides(positive: "#22C55E")
        )
        XCTAssertEqual(
            overrideSnapshot.displaySettings.statusColors,
            StatusColorPreferences(
                highContrast: true,
                overrides: StatusColorOverrides(positive: "#22C55E")
            )
        )
    }
}
