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

    static func paceColor(for tier: QuotaPaceTier, colorScheme: ColorScheme) -> Color {
        switch tier {
        case .runningHot:
            SharedQuotaColors.critical(for: colorScheme)
        case .onTrack, .roomToSpare:
            SharedQuotaColors.positive(for: colorScheme)
        }
    }

    static func windowBarColor(
        remainingPercent: Double,
        pace: QuotaPaceAssessment?,
        isWeekly: Bool,
        isFullColor: Bool,
        colorScheme: ColorScheme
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
                ? SharedQuotaColors.maintenance(for: colorScheme)
                : SharedQuotaColors.positive(for: colorScheme)
        case .warning:
            return SharedQuotaColors.warning(for: colorScheme)
        case .critical:
            return SharedQuotaColors.critical(for: colorScheme)
        }
    }
}

struct ZMeterWidgetPaceBadge: View {
    let tier: QuotaPaceTier
    var fontSize: CGFloat = 11
    var horizontalPadding: CGFloat = 9
    var verticalPadding: CGFloat = 4

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let isFullColor = renderingMode.isFullColor
        let color = ZMeterWidgetQuotaStyling.paceColor(for: tier, colorScheme: colorScheme)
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

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let clamped = min(max(fraction, 0), 1)
        let trackOpacity: Double = renderingMode.isFullColor ? (colorScheme == .dark ? 0.10 : 0.08) : 0.18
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
            }
        }
        .frame(height: height)
    }
}
