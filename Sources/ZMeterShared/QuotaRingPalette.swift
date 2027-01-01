#if canImport(SwiftUI)
    import SwiftUI

    public enum QuotaRingPalette {
        private struct RGBStop {
            let red: Double
            let green: Double
            let blue: Double
        }

        private static let darkStops: [RGBStop] = [
            RGBStop(red: 1.00, green: 0.27, blue: 0.27),
            RGBStop(red: 1.00, green: 0.60, blue: 0.10),
            RGBStop(red: 1.00, green: 0.87, blue: 0.12),
            RGBStop(red: 0.20, green: 0.86, blue: 0.42),
            RGBStop(red: 0.18, green: 0.82, blue: 0.96),
            RGBStop(red: 0.26, green: 0.54, blue: 1.00),
            RGBStop(red: 0.74, green: 0.38, blue: 1.00)
        ]

        private static let lightStops: [RGBStop] = [
            RGBStop(red: 0.90, green: 0.18, blue: 0.20),
            RGBStop(red: 0.94, green: 0.47, blue: 0.04),
            RGBStop(red: 0.86, green: 0.68, blue: 0.00),
            RGBStop(red: 0.10, green: 0.68, blue: 0.32),
            RGBStop(red: 0.00, green: 0.62, blue: 0.76),
            RGBStop(red: 0.13, green: 0.42, blue: 0.94),
            RGBStop(red: 0.58, green: 0.25, blue: 0.92)
        ]

        /// Seven ROYGBIV spectrum stops (index 0 = Red ... 6 = Violet),
        /// tuned for legibility on both Dark and Light appearances.
        public static func color(at index: Int, colorScheme: ColorScheme) -> Color {
            let clamped = ((index % 7) + 7) % 7
            let stop = (colorScheme == .dark ? darkStops : lightStops)[clamped]
            return Color(red: stop.red, green: stop.green, blue: stop.blue)
        }

        public static func dimmedOpacity(for colorScheme: ColorScheme) -> Double {
            colorScheme == .dark ? 0.24 : 0.20
        }
    }
#endif
