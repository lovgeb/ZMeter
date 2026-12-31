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
            showsEmptyFallback: false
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
            showsEmptyFallback: false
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
                showsEmptyFallback: false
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
            showsEmptyFallback: true
        )
    }

    let quota: ProviderQuota
    let orientation: StatusBarQuotaOrientation
    var resetTimeDisplayStyle: ResetTimeDisplayStyle = .countdown
    var paceSchedule: QuotaPaceSchedule = .default
    let now: Date
    let style: Style

    var body: some View {
        let sessionPace = QuotaPaceCalculator.evaluateSession(for: quota, now: now, schedule: paceSchedule)
        let weeklyPace = QuotaPaceCalculator.evaluateWeekly(for: quota, now: now, schedule: paceSchedule)

        if style.showsEmptyFallback,
           quota.sessionRemainingPercent == nil,
           quota.weeklyRemainingPercent == nil
        {
            Text(L("No quota"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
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
