import Foundation

#if canImport(SwiftUI)
    import SwiftUI

    /// User preferences controlling status color contrast and per-level hex overrides.
    public struct StatusColorPreferences: Equatable, Hashable, Sendable {
        public var highContrast: Bool
        public var overrides: StatusColorOverrides

        public static let `default` = StatusColorPreferences()

        public init(
            highContrast: Bool = false,
            overrides: StatusColorOverrides = .empty
        ) {
            self.highContrast = highContrast
            self.overrides = overrides.sanitized
        }

        public func effectiveHighContrast(for colorSchemeContrast: ColorSchemeContrast) -> Bool {
            highContrast || colorSchemeContrast == .increased
        }
    }

    public extension QuotaDisplaySettings {
        var statusColors: StatusColorPreferences {
            StatusColorPreferences(
                highContrast: highContrastStatusColors,
                overrides: statusColorOverrides
            )
        }
    }

    private struct StatusColorPreferencesKey: EnvironmentKey {
        static let defaultValue = StatusColorPreferences.default
    }

    public extension EnvironmentValues {
        var statusColorPreferences: StatusColorPreferences {
            get { self[StatusColorPreferencesKey.self] }
            set { self[StatusColorPreferencesKey.self] = newValue }
        }
    }

    public extension View {
        func statusColorPreferences(_ preferences: StatusColorPreferences) -> some View {
            environment(\.statusColorPreferences, preferences)
        }
    }

    public enum SharedQuotaColors {
        public struct RGBColor: Equatable, Sendable {
            public let red: Double
            public let green: Double
            public let blue: Double

            public init(red: Double, green: Double, blue: Double) {
                self.red = red
                self.green = green
                self.blue = blue
            }

            public var color: Color {
                Color(red: red, green: green, blue: blue)
            }

            /// WCAG 2.1 relative luminance for sRGB `[0, 1]` channel values.
            public var relativeLuminance: Double {
                func linearize(_ channel: Double) -> Double {
                    let clamped = min(max(channel, 0), 1)
                    return clamped <= 0.03928
                        ? clamped / 12.92
                        : pow((clamped + 0.055) / 1.055, 2.4)
                }
                return 0.2126 * linearize(red)
                    + 0.7152 * linearize(green)
                    + 0.0722 * linearize(blue)
            }

            /// WCAG 2.1 contrast ratio between two sRGB colors (1.0 to 21.0).
            public func contrastRatio(against other: RGBColor) -> Double {
                let lhsLuminance = relativeLuminance
                let rhsLuminance = other.relativeLuminance
                let lighter = max(lhsLuminance, rhsLuminance)
                let darker = min(lhsLuminance, rhsLuminance)
                return (lighter + 0.05) / (darker + 0.05)
            }
        }

        /// High-contrast dark palette (clears 4.5:1 against dark menu bars and elevated dark surfaces).
        private static let darkHighContrastPositive = RGBColor(
            red: 0x4A / 255.0,
            green: 0xDE / 255.0,
            blue: 0x80 / 255.0
        )
        private static let darkHighContrastWarning = RGBColor(
            red: 0xFB / 255.0,
            green: 0xBF / 255.0,
            blue: 0x24 / 255.0
        )
        private static let darkHighContrastCritical = RGBColor(
            red: 0xFF / 255.0,
            green: 0x6B / 255.0,
            blue: 0x6B / 255.0
        )
        private static let darkHighContrastMaintenance = RGBColor(
            red: 0x60 / 255.0,
            green: 0xA5 / 255.0,
            blue: 0xFA / 255.0
        )
        private static let darkHighContrastPartialOutage = RGBColor(
            red: 0xFB / 255.0,
            green: 0x92 / 255.0,
            blue: 0x3C / 255.0
        )

        /// High-contrast light palette (clears 4.5:1 against light menu bars and translucent light surfaces).
        private static let lightHighContrastPositive = RGBColor(
            red: 0x0D / 255.0,
            green: 0x6E / 255.0,
            blue: 0x36 / 255.0
        )
        private static let lightHighContrastWarning = RGBColor(
            red: 0x8A / 255.0,
            green: 0x4B / 255.0,
            blue: 0x00 / 255.0
        )
        private static let lightHighContrastCritical = RGBColor(
            red: 0xB9 / 255.0,
            green: 0x1C / 255.0,
            blue: 0x1C / 255.0
        )
        private static let lightHighContrastMaintenance = RGBColor(
            red: 0x1D / 255.0,
            green: 0x4E / 255.0,
            blue: 0xD8 / 255.0
        )
        private static let lightHighContrastPartialOutage = RGBColor(
            red: 0xA8 / 255.0,
            green: 0x38 / 255.0,
            blue: 0x00 / 255.0
        )

        private static let standardLightPositive = RGBColor(red: 0.08, green: 0.54, blue: 0.27)
        private static let standardLightWarning = RGBColor(red: 0.78, green: 0.40, blue: 0.02)
        private static let standardLightCritical = RGBColor(red: 0.80, green: 0.14, blue: 0.14)
        private static let standardDarkCritical = RGBColor(red: 1.0, green: 0.38, blue: 0.34)
        private static let standardDarkPositiveApprox = RGBColor(red: 0.20, green: 0.78, blue: 0.35)
        private static let standardDarkWarningApprox = RGBColor(red: 1.0, green: 0.62, blue: 0.04)

        public static func highContrastRGB(
            for level: StatusColorLevel,
            colorScheme: ColorScheme
        ) -> RGBColor {
            switch (level, colorScheme) {
            case (.positive, .dark): darkHighContrastPositive
            case (.positive, _): lightHighContrastPositive
            case (.warning, .dark): darkHighContrastWarning
            case (.warning, _): lightHighContrastWarning
            case (.critical, .dark): darkHighContrastCritical
            case (.critical, _): lightHighContrastCritical
            }
        }

        public static func highContrastMaintenanceRGB(for colorScheme: ColorScheme) -> RGBColor {
            colorScheme == .dark ? darkHighContrastMaintenance : lightHighContrastMaintenance
        }

        public static func highContrastPartialOutageRGB(for colorScheme: ColorScheme) -> RGBColor {
            colorScheme == .dark ? darkHighContrastPartialOutage : lightHighContrastPartialOutage
        }

        public static func resolvedOverrideRGB(
            for level: StatusColorLevel,
            overrides: StatusColorOverrides
        ) -> RGBColor? {
            guard let components = StatusColorOverrides.parseRGBComponents(overrides.hex(for: level)) else {
                return nil
            }
            return RGBColor(red: components.red, green: components.green, blue: components.blue)
        }

        /// Resolves the effective sRGB color for a semantic status level using the precedence order:
        /// valid user override hex -> 4.5:1 high-contrast palette -> standard palette.
        public static func resolvedRGB(
            for level: StatusColorLevel,
            colorScheme: ColorScheme,
            highContrast: Bool = false,
            overrides: StatusColorOverrides = .empty
        ) -> RGBColor {
            if let overrideRGB = resolvedOverrideRGB(for: level, overrides: overrides) {
                return overrideRGB
            }
            if highContrast {
                return highContrastRGB(for: level, colorScheme: colorScheme)
            }
            switch (level, colorScheme) {
            case (.positive, .dark): return standardDarkPositiveApprox
            case (.positive, _): return standardLightPositive
            case (.warning, .dark): return standardDarkWarningApprox
            case (.warning, _): return standardLightWarning
            case (.critical, .dark): return standardDarkCritical
            case (.critical, _): return standardLightCritical
            }
        }

        public static func color(
            for level: StatusColorLevel,
            colorScheme: ColorScheme,
            highContrast: Bool = false,
            overrides: StatusColorOverrides = .empty
        ) -> Color {
            switch level {
            case .positive:
                positive(for: colorScheme, highContrast: highContrast, overrides: overrides)
            case .warning:
                warning(for: colorScheme, highContrast: highContrast, overrides: overrides)
            case .critical:
                critical(for: colorScheme, highContrast: highContrast, overrides: overrides)
            }
        }

        public static func positive(
            for colorScheme: ColorScheme,
            highContrast: Bool = false,
            overrides: StatusColorOverrides = .empty
        ) -> Color {
            if let overrideRGB = resolvedOverrideRGB(for: .positive, overrides: overrides) {
                return overrideRGB.color
            }
            if highContrast {
                return highContrastRGB(for: .positive, colorScheme: colorScheme).color
            }
            return colorScheme == .dark
                ? Color.green.opacity(0.95)
                : standardLightPositive.color
        }

        public static func warning(
            for colorScheme: ColorScheme,
            highContrast: Bool = false,
            overrides: StatusColorOverrides = .empty
        ) -> Color {
            if let overrideRGB = resolvedOverrideRGB(for: .warning, overrides: overrides) {
                return overrideRGB.color
            }
            if highContrast {
                return highContrastRGB(for: .warning, colorScheme: colorScheme).color
            }
            return colorScheme == .dark
                ? Color.orange
                : standardLightWarning.color
        }

        public static func critical(
            for colorScheme: ColorScheme,
            highContrast: Bool = false,
            overrides: StatusColorOverrides = .empty
        ) -> Color {
            if let overrideRGB = resolvedOverrideRGB(for: .critical, overrides: overrides) {
                return overrideRGB.color
            }
            if highContrast {
                return highContrastRGB(for: .critical, colorScheme: colorScheme).color
            }
            return colorScheme == .dark
                ? standardDarkCritical.color
                : standardLightCritical.color
        }

        public static func maintenance(
            for colorScheme: ColorScheme,
            highContrast: Bool = false
        ) -> Color {
            if highContrast {
                return highContrastMaintenanceRGB(for: colorScheme).color
            }
            return colorScheme == .dark
                ? Color(red: 0.38, green: 0.68, blue: 1.0)
                : Color(red: 0.12, green: 0.44, blue: 0.88)
        }

        public static func outageColor(
            for severity: ProviderServiceSeverity,
            colorScheme: ColorScheme,
            highContrast: Bool = false,
            overrides: StatusColorOverrides = .empty
        ) -> Color {
            switch severity {
            case .operational:
                return positive(for: colorScheme, highContrast: highContrast, overrides: overrides)
            case .maintenance:
                return maintenance(for: colorScheme, highContrast: highContrast)
            case .degraded:
                return warning(for: colorScheme, highContrast: highContrast, overrides: overrides)
            case .partialOutage:
                if highContrast {
                    return highContrastPartialOutageRGB(for: colorScheme).color
                }
                if colorScheme == .dark {
                    return Color(red: 1.0, green: 0.48, blue: 0.18)
                } else {
                    return Color(red: 0.84, green: 0.28, blue: 0.04)
                }
            case .majorOutage:
                return critical(for: colorScheme, highContrast: highContrast, overrides: overrides)
            }
        }
    }

    public extension SharedQuotaColors {
        static func healthColor(
            remainingPercent: Double?,
            pace: QuotaPaceAssessment? = nil,
            isWeekly: Bool = false,
            isFullColor: Bool = true,
            colorScheme: ColorScheme,
            highContrast: Bool = false,
            overrides: StatusColorOverrides = .empty
        ) -> Color {
            guard isFullColor else { return .primary }
            let tone = QuotaBarPair.fillTone(
                remainingPercent: remainingPercent,
                pace: pace,
                monochrome: false
            )
            switch tone {
            case .primary:
                return .primary
            case .positive:
                return isWeekly
                    ? maintenance(for: colorScheme, highContrast: highContrast)
                    : positive(for: colorScheme, highContrast: highContrast, overrides: overrides)
            case .warning:
                return warning(for: colorScheme, highContrast: highContrast, overrides: overrides)
            case .critical:
                return critical(for: colorScheme, highContrast: highContrast, overrides: overrides)
            }
        }
    }
#endif
