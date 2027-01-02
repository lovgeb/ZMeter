import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

struct ZMeterWidgetWindowMeter: View {
    let title: String
    let remainingPercent: Double
    let resetsAt: Date?
    let pace: QuotaPaceAssessment?
    let isWeekly: Bool
    let orientation: StatusBarQuotaOrientation
    var resetTimeDisplayStyle: ResetTimeDisplayStyle = .clockTime
    let now: Date
    var showsOrientationLabel: Bool = false
    var useFullResetLabel: Bool = false
    var titleFontSize: CGFloat = 10
    var titleWeight: Font.Weight = .medium
    var titleIsPrimary: Bool = false
    var resetFontSize: CGFloat = 9.5
    var valueFontSize: CGFloat = 16
    var barHeight: CGFloat = 6
    var contentSpacing: CGFloat = 2.5
    var pushesValueToBottom: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.statusColorPreferences) private var statusColorPreferences
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let isFullColor = renderingMode.isFullColor
        let percentText = (
            showsOrientationLabel
                ? QuotaOrientationFormatter.labeledPercent(fromRemaining: remainingPercent, orientation: orientation)
                : QuotaOrientationFormatter.percentText(fromRemaining: remainingPercent, orientation: orientation)
        ) ?? "—"
        let fillFraction = QuotaOrientationFormatter.barFillFraction(
            fromRemaining: remainingPercent,
            orientation: orientation
        ) ?? 0
        let barColor = ZMeterWidgetQuotaStyling.windowBarColor(
            remainingPercent: remainingPercent,
            pace: pace,
            isWeekly: isWeekly,
            isFullColor: isFullColor,
            colorScheme: colorScheme,
            contrast: colorSchemeContrast,
            preferences: statusColorPreferences
        )
        let markerFraction = ZMeterWidgetQuotaStyling.paceMarkerFraction(
            pace: pace,
            orientation: orientation
        )

        VStack(alignment: .leading, spacing: contentSpacing) {
            headerRow
            if pushesValueToBottom {
                Spacer(minLength: 0)
            }
            Text(percentText)
                .font(.system(size: valueFontSize, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.bottom, pushesValueToBottom ? 1 : 1.5)
            ZMeterWidgetQuotaProgressBar(
                fraction: fillFraction,
                fillColor: barColor,
                height: barHeight,
                markerFraction: markerFraction
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 4) {
            Text(title)
                .font(.system(size: titleFontSize, weight: titleWeight))
                .foregroundStyle(titleIsPrimary ? .primary : .secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let resetsAt, resetsAt > now {
                let resetText = useFullResetLabel
                    ? WidgetResetFormatter.resetsLabel(for: resetsAt, now: now, style: resetTimeDisplayStyle)
                    : WidgetResetFormatter.shortStamp(for: resetsAt, now: now, style: resetTimeDisplayStyle)
                Text(resetText)
                    .font(.system(size: resetFontSize, weight: .regular).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.8)
            }
        }
    }
}
