import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

enum ZMeterWidgetQuotaStyling {
    static func paceLabel(for tier: QuotaPaceTier) -> String {
        switch tier {
        case .runningHot:
            L("Running hot")
        case .onTrack:
            L("On track")
        case .roomToSpare:
            L("Room to spare")
        }
    }

    static func paceColor(
        for tier: QuotaPaceTier,
        colorScheme: ColorScheme,
        contrast: ColorSchemeContrast = .standard,
        preferences: StatusColorPreferences = .default
    ) -> Color {
        let highContrast = preferences.effectiveHighContrast(for: contrast)
        let overrides = preferences.overrides
        switch tier {
        case .runningHot:
            return SharedQuotaColors.critical(
                for: colorScheme,
                highContrast: highContrast,
                overrides: overrides
            )
        case .onTrack, .roomToSpare:
            return SharedQuotaColors.positive(
                for: colorScheme,
                highContrast: highContrast,
                overrides: overrides
            )
        }
    }

    static func windowBarColor(
        remainingPercent: Double,
        pace: QuotaPaceAssessment?,
        isWeekly: Bool,
        isFullColor: Bool,
        colorScheme: ColorScheme,
        contrast: ColorSchemeContrast = .standard,
        preferences: StatusColorPreferences = .default
    ) -> Color {
        SharedQuotaColors.healthColor(
            remainingPercent: remainingPercent,
            pace: pace,
            isWeekly: isWeekly,
            isFullColor: isFullColor,
            colorScheme: colorScheme,
            highContrast: preferences.effectiveHighContrast(for: contrast),
            overrides: preferences.overrides
        )
    }

    static func paceMarkerFraction(
        pace: QuotaPaceAssessment?,
        orientation: StatusBarQuotaOrientation
    ) -> Double? {
        guard let pace, pace.hasElapsedMarker else { return nil }
        let raw = orientation == .used ? pace.elapsedFraction : pace.remainingTimeFraction
        guard raw.isFinite else { return nil }
        return min(max(raw, 0.02), 0.98)
    }
}

struct ZMeterWidgetPaceBadge: View {
    let tier: QuotaPaceTier
    var fontSize: CGFloat = 11
    var horizontalPadding: CGFloat = 9
    var verticalPadding: CGFloat = 4

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.statusColorPreferences) private var statusColorPreferences
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let isFullColor = renderingMode.isFullColor
        let color = ZMeterWidgetQuotaStyling.paceColor(
            for: tier,
            colorScheme: colorScheme,
            contrast: colorSchemeContrast,
            preferences: statusColorPreferences
        )
        let textColor: Color = isFullColor ? color : .primary
        let fillColor: Color = isFullColor
            ? color.opacity(colorScheme == .dark ? 0.16 : 0.12)
            : Color.primary.opacity(0.14)
        let borderColor: Color = isFullColor
            ? color.opacity(0.28)
            : Color.primary.opacity(0.32)

        Text(ZMeterWidgetQuotaStyling.paceLabel(for: tier))
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(textColor)
            .lineLimit(1)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background { Capsule().fill(fillColor) }
            .overlay { Capsule().stroke(borderColor, lineWidth: 0.75) }
            .zmeterWidgetAccentable()
            .fixedSize(horizontal: true, vertical: false)
    }
}

struct ZMeterWidgetQuotaProgressBar: View {
    let fraction: Double
    let fillColor: Color
    var height: CGFloat = 7
    var markerFraction: Double?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let clamped = min(max(fraction, 0), 1)
        let isFullColor = renderingMode.isFullColor
        let trackOpacity: Double = isFullColor ? (colorScheme == .dark ? 0.10 : 0.08) : 0.18
        let markerColor: Color = isFullColor
            ? (colorScheme == .dark ? Color.white.opacity(0.85) : Color.black.opacity(0.65))
            : Color.primary.opacity(0.85)
        let markerHalo: Color = colorScheme == .dark ? Color.black.opacity(0.45) : Color.white.opacity(0.75)

        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(trackOpacity))
                if clamped > 0 {
                    Capsule()
                        .fill(fillColor)
                        .frame(width: max(height - 1, proxy.size.width * clamped))
                        .zmeterWidgetAccentable()
                }
                if let markerFraction, markerFraction.isFinite, proxy.size.width > 8 {
                    let clampedMarker = min(max(markerFraction, 0.02), 0.98)
                    let tickX = max(1, min(proxy.size.width - 1, proxy.size.width * clampedMarker))
                    RoundedRectangle(cornerRadius: 0.75, style: .continuous)
                        .fill(markerColor)
                        .frame(width: 1.5, height: height + 3)
                        .shadow(color: markerHalo, radius: 0.5, x: 0, y: 0)
                        .offset(x: tickX - 0.75)
                }
            }
            .frame(height: height)
        }
        .frame(height: height)
    }
}

struct ZMeterWidgetTokenBreakdownStrip: View {
    let totals: WidgetTokenTotals

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let dividerOpacity: Double = renderingMode.isFullColor ? 0.12 : 0.28

        HStack(spacing: 0) {
            Text(L("Today"))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.trailing, 8)
            Rectangle()
                .fill(Color.primary.opacity(dividerOpacity))
                .frame(width: 1, height: 12)
            tokenColumn(
                label: widgetL("Input", zh: "输入"),
                value: SharedTokenFormatter.tokens(totals.todayInputTokens)
            )
            Rectangle()
                .fill(Color.primary.opacity(dividerOpacity))
                .frame(width: 1, height: 12)
            tokenColumn(
                label: widgetL("Output", zh: "输出"),
                value: SharedTokenFormatter.tokens(totals.todayOutputTokens)
            )
            Rectangle()
                .fill(Color.primary.opacity(dividerOpacity))
                .frame(width: 1, height: 12)
            tokenColumn(
                label: widgetL("Cache", zh: "缓存"),
                value: SharedTokenFormatter.tokens(totals.todayCacheTokens)
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .zmeterWidgetCardChrome(cornerRadius: 11)
    }

    private func tokenColumn(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity)
    }
}

struct ZMeterWidgetRunningHotIcon: View {
    var fontSize: CGFloat = 10.5

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.statusColorPreferences) private var statusColorPreferences
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let highContrast = statusColorPreferences.effectiveHighContrast(for: colorSchemeContrast)
        let color: Color = renderingMode.isFullColor
            ? SharedQuotaColors.critical(
                for: colorScheme,
                highContrast: highContrast,
                overrides: statusColorPreferences.overrides
            )
            : .primary
        Image(systemName: "flame.fill")
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(color)
            .zmeterWidgetAccentable()
            .accessibilityLabel(L("Running hot"))
    }
}
