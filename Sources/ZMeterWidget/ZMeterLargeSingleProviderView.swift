import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

struct ZMeterLargeSingleProviderView: View {
    let item: StatusBarQuotaItem
    let tokenTotals: WidgetTokenTotals?
    let isStale: Bool
    let orientation: StatusBarQuotaOrientation
    var resetTimeDisplayStyle: ResetTimeDisplayStyle = .countdown
    var paceSchedule: QuotaPaceSchedule = .default
    let now: Date

    var body: some View {
        let quota = item.quota
        let dominantTier = QuotaPaceCalculator.dominantTier(for: quota, now: now, schedule: paceSchedule)
        let sessionPace = QuotaPaceCalculator.evaluateSession(for: quota, now: now, schedule: paceSchedule)
        let weeklyPace = QuotaPaceCalculator.evaluateWeekly(for: quota, now: now, schedule: paceSchedule)

        VStack(alignment: .leading, spacing: 12) {
            heroSection(quota: quota, dominantTier: dominantTier)

            VStack(spacing: 10) {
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

            Spacer(minLength: 0)

            if let tokenTotals {
                ZMeterWidgetTokenBreakdownStrip(totals: tokenTotals)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func heroSection(quota: ProviderQuota, dominantTier: QuotaPaceTier?) -> some View {
        let compactPlan = SharedPlanFormatter.compactLabel(quota.plan)
        return HStack(alignment: .center, spacing: 12) {
            ZMeterWidgetSingleProviderGauge(
                item: item,
                isStale: isStale,
                orientation: orientation,
                paceSchedule: paceSchedule,
                now: now,
                scale: 2.8,
                frameSize: 52
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(quota.displayTitle)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !compactPlan.isEmpty {
                    Text(compactPlan)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .layoutPriority(0)

            Spacer(minLength: 6)

            if let dominantTier {
                ZMeterWidgetPaceBadge(tier: dominantTier)
                    .layoutPriority(1)
            }
        }
        .padding(.vertical, 2)
    }

    private func quotaWindowCard(
        title: String,
        remainingPercent: Double,
        resetsAt: Date?,
        pace: QuotaPaceAssessment?,
        isWeekly: Bool
    ) -> some View {
        ZMeterWidgetWindowMeter(
            title: title,
            remainingPercent: remainingPercent,
            resetsAt: resetsAt,
            pace: pace,
            isWeekly: isWeekly,
            orientation: orientation,
            resetTimeDisplayStyle: resetTimeDisplayStyle,
            now: now,
            showsOrientationLabel: true,
            useFullResetLabel: true,
            titleFontSize: 12.5,
            titleWeight: .semibold,
            titleIsPrimary: true,
            resetFontSize: 11.5,
            valueFontSize: 17,
            barHeight: 7,
            contentSpacing: 8
        )
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .zmeterWidgetCardChrome(cornerRadius: 14)
    }
}
