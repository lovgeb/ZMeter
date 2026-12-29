import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

struct ZMeterMediumSingleProviderView: View {
    let item: StatusBarQuotaItem
    let isStale: Bool
    let orientation: StatusBarQuotaOrientation
    var resetTimeDisplayStyle: ResetTimeDisplayStyle = .countdown
    var paceSchedule: QuotaPaceSchedule = .default
    let now: Date

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let quota = item.quota
        let dominantTier = QuotaPaceCalculator.dominantTier(for: quota, now: now, schedule: paceSchedule)
        let sessionPace = QuotaPaceCalculator.evaluateSession(for: quota, now: now, schedule: paceSchedule)
        let weeklyPace = QuotaPaceCalculator.evaluateWeekly(for: quota, now: now, schedule: paceSchedule)

        VStack(alignment: .leading, spacing: 8) {
            heroSection(quota: quota, dominantTier: dominantTier)

            HStack(spacing: 8) {
                if let session = quota.sessionRemainingPercent {
                    quotaWindowCard(
                        title: widgetL("5h Session", zh: "5h 窗口"),
                        remainingPercent: session,
                        resetsAt: quota.sessionResetsAt,
                        pace: sessionPace,
                        isWeekly: false
                    )
                }
                if let weekly = quota.weeklyRemainingPercent {
                    quotaWindowCard(
                        title: widgetL("Weekly", zh: "周配额"),
                        remainingPercent: weekly,
                        resetsAt: quota.weeklyResetsAt,
                        pace: weeklyPace,
                        isWeekly: true
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func heroSection(quota: ProviderQuota, dominantTier: QuotaPaceTier?) -> some View {
        HStack(alignment: .center, spacing: 10) {
            ZMeterWidgetSingleProviderGauge(
                item: item,
                isStale: isStale,
                orientation: orientation,
                paceSchedule: paceSchedule,
                now: now,
                scale: 1.7,
                frameSize: 32
            )

            VStack(alignment: .leading, spacing: 1) {
                Text(quota.displayTitle)
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !quota.plan.isEmpty {
                    Text(quota.plan)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .layoutPriority(0)

            Spacer(minLength: 6)

            if let dominantTier {
                ZMeterWidgetPaceBadge(
                    tier: dominantTier,
                    fontSize: 10,
                    horizontalPadding: 8,
                    verticalPadding: 3
                )
                .layoutPriority(1)
            }
        }
        .padding(.horizontal, 2)
    }

    private func quotaWindowCard(
        title: String,
        remainingPercent: Double,
        resetsAt: Date?,
        pace: QuotaPaceAssessment?,
        isWeekly: Bool
    ) -> some View {
        let isFullColor = renderingMode.isFullColor
        let percentText = QuotaOrientationFormatter.labeledPercent(
            fromRemaining: remainingPercent,
            orientation: orientation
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
            colorScheme: colorScheme
        )

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 4) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let resetsAt, resetsAt > now {
                    Text(WidgetResetFormatter.shortStamp(for: resetsAt, now: now, style: resetTimeDisplayStyle))
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .minimumScaleFactor(0.85)
                }
            }

            Text(percentText)
                .font(.system(size: 17, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)

            ZMeterWidgetQuotaProgressBar(fraction: fillFraction, fillColor: barColor, height: 6)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .zmeterWidgetCardChrome(cornerRadius: 10)
    }
}
