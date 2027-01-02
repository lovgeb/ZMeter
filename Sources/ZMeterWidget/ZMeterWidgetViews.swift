import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

struct ZMeterWidgetEntryView: View {
    let entry: ZMeterWidgetEntry

    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if let snapshot = entry.snapshot {
                if #available(macOS 14.0, *), family == .systemExtraLarge {
                    ZMeterExtraLargeWidgetView(
                        snapshot: snapshot,
                        now: entry.date,
                        selectedProviderKey: entry.selectedProviderKey
                    )
                } else {
                    switch family {
                    case .systemLarge:
                        ZMeterLargeWidgetView(
                            snapshot: snapshot,
                            now: entry.date,
                            selectedProviderKey: entry.selectedProviderKey,
                            showExtendedQuotaDetails: entry.showExtendedQuotaDetails
                        )
                    case .systemMedium:
                        ZMeterMediumWidgetView(
                            snapshot: snapshot,
                            now: entry.date,
                            selectedProviderKey: entry.selectedProviderKey,
                            showExtendedQuotaDetails: entry.showExtendedQuotaDetails
                        )
                    default:
                        ZMeterSmallWidgetView(
                            snapshot: snapshot,
                            now: entry.date,
                            selectedProviderKey: entry.selectedProviderKey
                        )
                    }
                }
            } else {
                ZMeterEmptyWidgetView(isCompact: family == .systemSmall)
            }
        }
        .statusColorPreferences(entry.snapshot?.displaySettings.statusColors ?? .default)
        .widgetURL(WidgetDeepLink.dashboardURL)
        .zmeterWidgetBackground()
    }
}

struct ZMeterMediumWidgetView: View {
    let snapshot: WidgetSnapshot
    let now: Date
    var selectedProviderKey: String?
    var showExtendedQuotaDetails: Bool = false

    var body: some View {
        let isStale = snapshot.isStale(now: now)
        let orientation = snapshot.displaySettings.quotaOrientation
        let resolution = snapshot.resolveProvider(forProviderKey: selectedProviderKey, uncapped: false)
        let items = Array(resolution.items.prefix(QuotaDisplaySettings.maxStatusBarProviders))

        ZMeterWidgetStateContainer(
            snapshot: snapshot,
            now: now,
            resolution: resolution,
            hasItems: !items.isEmpty,
            headerSpacing: 8,
            emptyGaugeScale: 1.2,
            emptyGaugeFrameSize: 24,
            emptyFontSize: 12
        ) {
            if items.count == 1, let singleItem = items.first {
                ZMeterSingleProviderView(
                    item: singleItem,
                    allQuotas: snapshot.quotas,
                    hidePersonalInfo: snapshot.displaySettings.hidePersonalInfo,
                    isStale: isStale,
                    orientation: orientation,
                    resetTimeDisplayStyle: snapshot.displaySettings.resetTimeDisplayStyle,
                    paceSchedule: snapshot.displaySettings.paceSchedule,
                    now: now,
                    layout: .medium,
                    showExtendedQuotaDetails: showExtendedQuotaDetails
                )
            } else {
                let isCompactList = items.count >= 3
                let rowSpacing: CGFloat = isCompactList ? 5 : 6
                VStack(alignment: .leading, spacing: rowSpacing) {
                    if !isCompactList {
                        ZMeterWidgetQuotaSectionHeader(
                            orientation: orientation,
                            showsResetColumn: true,
                            horizontalPadding: 10,
                            trailingSpacing: 7
                        )
                    }
                    ForEach(items) { item in
                        providerRow(
                            item: item,
                            isStale: isStale,
                            orientation: orientation,
                            isCompact: isCompactList
                        )
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
    }

    private func providerRow(
        item: StatusBarQuotaItem,
        isStale: Bool,
        orientation: StatusBarQuotaOrientation,
        isCompact: Bool
    ) -> some View {
        let quota = item.quota
        let nextReset = WidgetResetFormatter.nextResetDate(for: quota, after: now)
        let hidePersonalInfo = snapshot.displaySettings.hidePersonalInfo
        let displayTitle = PersonalInfoRedaction.displayTitle(
            for: quota,
            in: snapshot.quotas,
            hidePersonalInfo: hidePersonalInfo
        )
        let visiblePlan = PersonalInfoRedaction.visiblePlan(
            for: quota,
            hidePersonalInfo: hidePersonalInfo
        ) ?? ""
        let gaugeFrameSize: CGFloat = isCompact ? 20 : 22
        let gaugeScale: CGFloat = isCompact ? 1.0 : 1.1
        let horizontalPadding: CGFloat = isCompact ? 8 : 10
        let verticalPadding: CGFloat = isCompact ? 4 : 6

        return HStack(alignment: .center, spacing: 8) {
            ZMeterWidgetSingleProviderGauge(
                item: item,
                isStale: isStale,
                orientation: orientation,
                paceSchedule: snapshot.displaySettings.paceSchedule,
                now: now,
                scale: gaugeScale,
                frameSize: gaugeFrameSize
            )

            ZMeterProviderIdentityView(
                title: displayTitle,
                plan: visiblePlan,
                spacing: 1,
                providerFontSize: isCompact ? 11.5 : 12,
                planFontSize: 9.5,
                minWidth: 64
            )
            .layoutPriority(0)

            Spacer(minLength: 6)

            providerMetrics(quota: quota, nextReset: nextReset, orientation: orientation)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
        .frame(maxWidth: .infinity, minHeight: isCompact ? 28 : 36, maxHeight: .infinity, alignment: .leading)
        .zmeterWidgetCardChrome(cornerRadius: isCompact ? 8 : 10)
    }

    private func providerMetrics(
        quota: ProviderQuota,
        nextReset: Date?,
        orientation: StatusBarQuotaOrientation
    ) -> some View {
        HStack(spacing: 7) {
            if let session = quota.sessionRemainingPercent {
                compactPercent(label: L("5h"), remainingPercent: session, orientation: orientation)
            }
            if let weekly = quota.weeklyRemainingPercent {
                compactPercent(label: "7d", remainingPercent: weekly, orientation: orientation)
            }
            if let nextReset {
                ZMeterWidgetResetStampView(
                    resetDate: nextReset,
                    now: now,
                    style: snapshot.displaySettings.resetTimeDisplayStyle
                )
            }
        }
    }

    private func compactPercent(
        label: String,
        remainingPercent: Double,
        orientation: StatusBarQuotaOrientation
    ) -> some View {
        let formatted = QuotaOrientationFormatter.percentText(
            fromRemaining: remainingPercent,
            orientation: orientation
        ) ?? "—"
        return HStack(spacing: 2) {
            Text(label)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(formatted)
                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary)
                .frame(minWidth: 32, alignment: .trailing)
        }
        .lineLimit(1)
    }
}
