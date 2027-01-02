import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

struct ZMeterWidgetQuotaWindowPair: View {
    enum Axis {
        case horizontal
        case vertical
    }

    struct CardChrome {
        let horizontalPadding: CGFloat
        let verticalPadding: CGFloat
        let cornerRadius: CGFloat
        let expandsHeight: Bool
    }

    struct Style {
        let axis: Axis
        let spacing: CGFloat
        let expandsContainer: Bool
        let useFullResetLabel: Bool
        let titleFontSize: CGFloat
        let titleWeight: Font.Weight
        let titleIsPrimary: Bool
        let resetFontSize: CGFloat
        let valueFontSize: CGFloat
        let barHeight: CGFloat
        let contentSpacing: CGFloat
        let pushesValueToBottom: Bool
        let cardChrome: CardChrome?
        let showsEmptyFallback: Bool
        let supportsExtendedSummary: Bool

        static let largeSingleProvider = Style(
            axis: .vertical,
            spacing: 10,
            expandsContainer: false,
            useFullResetLabel: true,
            titleFontSize: 12.5,
            titleWeight: .semibold,
            titleIsPrimary: true,
            resetFontSize: 11.5,
            valueFontSize: 17,
            barHeight: 7,
            contentSpacing: 8,
            pushesValueToBottom: false,
            cardChrome: CardChrome(
                horizontalPadding: 13,
                verticalPadding: 11,
                cornerRadius: 14,
                expandsHeight: false
            ),
            showsEmptyFallback: false,
            supportsExtendedSummary: true
        )

        static let mediumSingleProvider = Style(
            axis: .horizontal,
            spacing: 8,
            expandsContainer: true,
            useFullResetLabel: true,
            titleFontSize: 11,
            titleWeight: .semibold,
            titleIsPrimary: true,
            resetFontSize: 9.5,
            valueFontSize: 18,
            barHeight: 6,
            contentSpacing: 6,
            pushesValueToBottom: true,
            cardChrome: CardChrome(
                horizontalPadding: 10,
                verticalPadding: 9,
                cornerRadius: 11,
                expandsHeight: true
            ),
            showsEmptyFallback: false,
            supportsExtendedSummary: true
        )

        static func richCard(compact: Bool) -> Style {
            Style(
                axis: .horizontal,
                spacing: 12,
                expandsContainer: false,
                useFullResetLabel: true,
                titleFontSize: 10,
                titleWeight: .medium,
                titleIsPrimary: false,
                resetFontSize: 9.5,
                valueFontSize: compact ? 14.5 : 16,
                barHeight: compact ? 5.5 : 6,
                contentSpacing: 2.5,
                pushesValueToBottom: false,
                cardChrome: nil,
                showsEmptyFallback: false,
                supportsExtendedSummary: true
            )
        }

        static let smallPinned = Style(
            axis: .vertical,
            spacing: 10,
            expandsContainer: false,
            useFullResetLabel: false,
            titleFontSize: 10,
            titleWeight: .medium,
            titleIsPrimary: false,
            resetFontSize: 9.5,
            valueFontSize: 16,
            barHeight: 5.5,
            contentSpacing: 2.5,
            pushesValueToBottom: false,
            cardChrome: nil,
            showsEmptyFallback: true,
            supportsExtendedSummary: false
        )
    }

    let quota: ProviderQuota
    let orientation: StatusBarQuotaOrientation
    var resetTimeDisplayStyle: ResetTimeDisplayStyle = .countdown
    var paceSchedule: QuotaPaceSchedule = .default
    let now: Date
    let style: Style
    var showExtendedSummary: Bool = false

    var body: some View {
        let sessionPace = QuotaPaceCalculator.evaluateSession(for: quota, now: now, schedule: paceSchedule)
        let weeklyPace = QuotaPaceCalculator.evaluateWeekly(for: quota, now: now, schedule: paceSchedule)
        let extendedSummary: WidgetExtendedQuotaSummary? = if showExtendedSummary, style.supportsExtendedSummary {
            WidgetExtendedQuotaSummary.build(from: quota, orientation: orientation)
        } else {
            nil
        }

        if style.showsEmptyFallback,
           quota.sessionRemainingPercent == nil,
           quota.weeklyRemainingPercent == nil
        {
            Text(L("No quota"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
        } else if let extendedSummary {
            VStack(alignment: .leading, spacing: 7) {
                windowsStack(sessionPace: sessionPace, weeklyPace: weeklyPace)
                ZMeterWidgetExtendedSummaryStrip(summary: extendedSummary)
            }
            .frame(
                maxWidth: style.expandsContainer ? .infinity : nil,
                maxHeight: style.expandsContainer ? .infinity : nil
            )
        } else {
            windowsStack(sessionPace: sessionPace, weeklyPace: weeklyPace)
        }
    }

    @ViewBuilder
    private func windowsStack(
        sessionPace: QuotaPaceAssessment?,
        weeklyPace: QuotaPaceAssessment?
    ) -> some View {
        switch style.axis {
        case .horizontal:
            HStack(spacing: style.spacing) {
                windowItems(sessionPace: sessionPace, weeklyPace: weeklyPace)
            }
            .frame(
                maxWidth: style.expandsContainer ? .infinity : nil,
                maxHeight: style.expandsContainer ? .infinity : nil
            )
        case .vertical:
            VStack(alignment: .leading, spacing: style.spacing) {
                windowItems(sessionPace: sessionPace, weeklyPace: weeklyPace)
            }
            .frame(
                maxWidth: style.expandsContainer ? .infinity : nil,
                maxHeight: style.expandsContainer ? .infinity : nil
            )
        }
    }

    @ViewBuilder
    private func windowItems(
        sessionPace: QuotaPaceAssessment?,
        weeklyPace: QuotaPaceAssessment?
    ) -> some View {
        if let session = quota.sessionRemainingPercent {
            windowMeter(
                title: L("5h"),
                remainingPercent: session,
                resetsAt: quota.sessionResetsAt,
                pace: sessionPace,
                isWeekly: false
            )
        }
        if let weekly = quota.weeklyRemainingPercent {
            windowMeter(
                title: "7d",
                remainingPercent: weekly,
                resetsAt: quota.weeklyResetsAt,
                pace: weeklyPace,
                isWeekly: true
            )
        }
    }

    @ViewBuilder
    private func windowMeter(
        title: String,
        remainingPercent: Double,
        resetsAt: Date?,
        pace: QuotaPaceAssessment?,
        isWeekly: Bool
    ) -> some View {
        let meter = ZMeterWidgetWindowMeter(
            title: title,
            remainingPercent: remainingPercent,
            resetsAt: resetsAt,
            pace: pace,
            isWeekly: isWeekly,
            orientation: orientation,
            resetTimeDisplayStyle: resetTimeDisplayStyle,
            now: now,
            showsOrientationLabel: true,
            useFullResetLabel: style.useFullResetLabel,
            titleFontSize: style.titleFontSize,
            titleWeight: style.titleWeight,
            titleIsPrimary: style.titleIsPrimary,
            resetFontSize: style.resetFontSize,
            valueFontSize: style.valueFontSize,
            barHeight: style.barHeight,
            contentSpacing: style.contentSpacing,
            pushesValueToBottom: style.pushesValueToBottom
        )

        if let chrome = style.cardChrome {
            meter
                .padding(.horizontal, chrome.horizontalPadding)
                .padding(.vertical, chrome.verticalPadding)
                .frame(
                    maxWidth: chrome.expandsHeight ? .infinity : nil,
                    maxHeight: chrome.expandsHeight ? .infinity : nil,
                    alignment: .leading
                )
                .zmeterWidgetCardChrome(cornerRadius: chrome.cornerRadius)
        } else {
            meter
        }
    }
}

private struct ZMeterWidgetExtendedSummaryStrip: View {
    let summary: WidgetExtendedQuotaSummary

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.statusColorPreferences) private var statusColorPreferences
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let isFullColor = renderingMode.isFullColor
        let dividerColor = Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.10)

        VStack(alignment: .leading, spacing: 5) {
            Rectangle()
                .fill(dividerColor)
                .frame(height: 0.5)

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let label = summary.leadingLabel, let value = summary.leadingValue {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(label)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(value)
                            .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(leadingValueColor(isFullColor: isFullColor))
                            .lineLimit(1)
                            .fixedSize()
                    }
                }

                Spacer(minLength: 4)

                if let label = summary.trailingLabel, let value = summary.trailingValue {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(label)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text(value)
                            .font(
                                summary.trailingIsMonospace
                                    ? .system(size: 10, weight: .semibold, design: .monospaced)
                                    : .system(size: 10, weight: .semibold, design: .rounded).monospacedDigit()
                            )
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
        }
    }

    private func leadingValueColor(isFullColor: Bool) -> Color {
        guard isFullColor else { return .primary }
        let highContrast = statusColorPreferences.effectiveHighContrast(for: colorSchemeContrast)
        let overrides = statusColorPreferences.overrides
        switch summary.leadingTone {
        case .neutral:
            return .primary
        case .warning:
            return SharedQuotaColors.warning(
                for: colorScheme,
                highContrast: highContrast,
                overrides: overrides
            )
        case .critical:
            return SharedQuotaColors.critical(
                for: colorScheme,
                highContrast: highContrast,
                overrides: overrides
            )
        }
    }
}
