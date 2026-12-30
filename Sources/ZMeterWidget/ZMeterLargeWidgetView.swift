import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

struct ZMeterLargeWidgetView: View {
    let snapshot: WidgetSnapshot
    let now: Date
    let selectedProviderKey: String?

    var body: some View {
        let isStale = snapshot.isStale(now: now)
        let orientation = snapshot.displaySettings.quotaOrientation
        let resolution = snapshot.resolveProvider(forProviderKey: selectedProviderKey, uncapped: true)
        let slice = snapshot.largeWidgetDisplaySlice(forProviderKey: selectedProviderKey)
        let usesRichCards = slice.overflowCount == 0 && (2 ... 3).contains(slice.items.count)

        ZMeterWidgetStateContainer(
            snapshot: snapshot,
            now: now,
            resolution: resolution,
            hasItems: !slice.items.isEmpty,
            headerSpacing: usesRichCards ? 8 : 10,
            emptyGaugeScale: 1.25,
            emptyGaugeFrameSize: 26,
            emptyFontSize: 12.5
        ) {
            contentView(slice: slice, isStale: isStale, orientation: orientation, usesRichCards: usesRichCards)
        }
    }

    @ViewBuilder
    private func contentView(
        slice: WidgetLargeDisplaySlice,
        isStale: Bool,
        orientation: StatusBarQuotaOrientation,
        usesRichCards: Bool
    ) -> some View {
        if slice.items.count == 1, slice.overflowCount == 0, let singleItem = slice.items.first {
            ZMeterLargeSingleProviderView(
                item: singleItem,
                tokenTotals: snapshot.tokenTotals,
                isStale: isStale,
                orientation: orientation,
                resetTimeDisplayStyle: snapshot.displaySettings.resetTimeDisplayStyle,
                paceSchedule: snapshot.displaySettings.paceSchedule,
                now: now
            )
        } else if usesRichCards {
            richCardsList(items: slice.items, isStale: isStale, orientation: orientation)
        } else {
            compactRowsList(slice: slice, isStale: isStale, orientation: orientation)
        }
    }

    private func richCardsList(
        items: [StatusBarQuotaItem],
        isStale: Bool,
        orientation: StatusBarQuotaOrientation
    ) -> some View {
        let isThreeCards = items.count == 3
        return VStack(alignment: .leading, spacing: isThreeCards ? 8 : 10) {
            ForEach(items) { item in
                ZMeterLargeRichProviderCard(
                    item: item,
                    isStale: isStale,
                    orientation: orientation,
                    resetTimeDisplayStyle: snapshot.displaySettings.resetTimeDisplayStyle,
                    paceSchedule: snapshot.displaySettings.paceSchedule,
                    now: now,
                    compact: isThreeCards
                )
            }
            Spacer(minLength: 0)
            if items.count == 2, let totals = snapshot.tokenTotals {
                ZMeterWidgetTokenBreakdownStrip(totals: totals)
            }
        }
    }

    private func compactRowsList(
        slice: WidgetLargeDisplaySlice,
        isStale: Bool,
        orientation: StatusBarQuotaOrientation
    ) -> some View {
        let isCompactLayout = slice.items.count > 5 || slice.overflowCount > 0
        let rowSpacing: CGFloat = isCompactLayout ? 5 : 8
        let verticalPadding: CGFloat = isCompactLayout ? 5 : 7
        return VStack(alignment: .leading, spacing: rowSpacing) {
            ZMeterWidgetQuotaSectionHeader(
                orientation: orientation,
                showsResetColumn: true,
                horizontalPadding: 10,
                trailingSpacing: 10
            )
            ForEach(slice.items) { item in
                largeProviderRow(
                    item: item,
                    isStale: isStale,
                    orientation: orientation,
                    verticalPadding: verticalPadding
                )
            }
            if slice.overflowCount > 0 {
                HStack(spacing: 4) {
                    Text(String(format: L("+%d more"), slice.overflowCount))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 4)
            }
            Spacer(minLength: 0)
        }
    }

    private func largeProviderRow(
        item: StatusBarQuotaItem,
        isStale: Bool,
        orientation: StatusBarQuotaOrientation,
        verticalPadding: CGFloat
    ) -> some View {
        let quota = item.quota
        let paceSchedule = snapshot.displaySettings.paceSchedule
        let dominantTier = QuotaPaceCalculator.dominantTier(for: quota, now: now, schedule: paceSchedule)
        let nextReset = WidgetResetFormatter.nextResetDate(for: quota, after: now)

        return HStack(alignment: .center, spacing: 10) {
            ZMeterWidgetSingleProviderGauge(
                item: item,
                isStale: isStale,
                orientation: orientation,
                paceSchedule: paceSchedule,
                now: now,
                scale: 1.3,
                frameSize: 26
            )
            ZMeterProviderIdentityView(
                title: quota.displayTitle,
                plan: quota.plan,
                spacing: 1.5,
                providerFontSize: 12,
                planFontSize: 10,
                minWidth: 84
            )
            .layoutPriority(0)
            Spacer(minLength: 6)
            if dominantTier == .runningHot {
                ZMeterWidgetRunningHotIcon(fontSize: 10)
            }
            quotaMetricsStack(quota: quota, orientation: orientation)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
            if let nextReset {
                ZMeterWidgetResetStampView(
                    resetDate: nextReset,
                    now: now,
                    style: snapshot.displaySettings.resetTimeDisplayStyle
                )
                .layoutPriority(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, verticalPadding)
        .zmeterWidgetCardChrome(cornerRadius: 10)
    }

    private func quotaMetricsStack(
        quota: ProviderQuota,
        orientation: StatusBarQuotaOrientation
    ) -> some View {
        VStack(alignment: .trailing, spacing: 1.5) {
            if let session = quota.sessionRemainingPercent {
                let formatted = QuotaOrientationFormatter.percentText(
                    fromRemaining: session,
                    orientation: orientation
                ) ?? "—"
                Text("\(L("5h")) \(formatted)")
                    .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            if let weekly = quota.weeklyRemainingPercent {
                let formatted = QuotaOrientationFormatter.percentText(
                    fromRemaining: weekly,
                    orientation: orientation
                ) ?? "—"
                Text("\(L("Wk")) \(formatted)")
                    .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

private struct ZMeterLargeRichProviderCard: View {
    let item: StatusBarQuotaItem
    let isStale: Bool
    let orientation: StatusBarQuotaOrientation
    let resetTimeDisplayStyle: ResetTimeDisplayStyle
    let paceSchedule: QuotaPaceSchedule
    let now: Date
    let compact: Bool

    var body: some View {
        let quota = item.quota
        let dominantTier = QuotaPaceCalculator.dominantTier(for: quota, now: now, schedule: paceSchedule)

        VStack(alignment: .leading, spacing: compact ? 7 : 10) {
            headerRow(quota: quota, dominantTier: dominantTier)
            windowsRow(quota: quota)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, compact ? 9 : 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .zmeterWidgetCardChrome(cornerRadius: 12)
    }

    private func headerRow(quota: ProviderQuota, dominantTier: QuotaPaceTier?) -> some View {
        let compactPlan = SharedPlanFormatter.compactLabel(quota.plan)
        return HStack(alignment: .center, spacing: 10) {
            ZMeterWidgetSingleProviderGauge(
                item: item,
                isStale: isStale,
                orientation: orientation,
                paceSchedule: paceSchedule,
                now: now,
                scale: compact ? 1.35 : 1.5,
                frameSize: compact ? 26 : 30
            )
            VStack(alignment: .leading, spacing: 1) {
                Text(quota.displayTitle)
                    .font(.system(size: compact ? 13 : 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !compactPlan.isEmpty {
                    Text(compactPlan)
                        .font(.system(size: compact ? 10 : 10.5, weight: .regular))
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
                    fontSize: 9.5,
                    horizontalPadding: 7,
                    verticalPadding: 2.5
                )
                .layoutPriority(1)
            }
        }
    }

    private func windowsRow(quota: ProviderQuota) -> some View {
        let sessionPace = QuotaPaceCalculator.evaluateSession(for: quota, now: now, schedule: paceSchedule)
        let weeklyPace = QuotaPaceCalculator.evaluateWeekly(for: quota, now: now, schedule: paceSchedule)
        return HStack(spacing: 12) {
            if let session = quota.sessionRemainingPercent {
                ZMeterWidgetWindowMeter(
                    title: L("5h"),
                    remainingPercent: session,
                    resetsAt: quota.sessionResetsAt,
                    pace: sessionPace,
                    isWeekly: false,
                    orientation: orientation,
                    resetTimeDisplayStyle: resetTimeDisplayStyle,
                    now: now,
                    showsOrientationLabel: true,
                    useFullResetLabel: true,
                    valueFontSize: compact ? 14.5 : 16,
                    barHeight: compact ? 5.5 : 6
                )
            }
            if let weekly = quota.weeklyRemainingPercent {
                ZMeterWidgetWindowMeter(
                    title: widgetL("Weekly", zh: "周配额"),
                    remainingPercent: weekly,
                    resetsAt: quota.weeklyResetsAt,
                    pace: weeklyPace,
                    isWeekly: true,
                    orientation: orientation,
                    resetTimeDisplayStyle: resetTimeDisplayStyle,
                    now: now,
                    showsOrientationLabel: true,
                    useFullResetLabel: true,
                    valueFontSize: compact ? 14.5 : 16,
                    barHeight: compact ? 5.5 : 6
                )
            }
        }
    }
}
