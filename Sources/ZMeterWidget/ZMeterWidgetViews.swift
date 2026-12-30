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
                            selectedProviderKey: entry.selectedProviderKey
                        )
                    case .systemMedium:
                        ZMeterMediumWidgetView(
                            snapshot: snapshot,
                            now: entry.date,
                            selectedProviderKey: entry.selectedProviderKey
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
        .widgetURL(WidgetDeepLink.dashboardURL)
        .zmeterWidgetBackground()
    }
}

struct ZMeterSmallWidgetView: View {
    let snapshot: WidgetSnapshot
    let now: Date
    var selectedProviderKey: String?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let resolution = snapshot.resolveProvider(forProviderKey: selectedProviderKey, uncapped: false)
        if let name = resolution.unavailableProviderName, let reason = resolution.unavailableReason {
            ZMeterPinnedUnavailableView(
                providerName: name,
                reason: reason,
                isCompact: true
            )
        } else {
            smallQuotaContent(primaryItem: resolution.items.first)
        }
    }

    private func smallQuotaContent(primaryItem: StatusBarQuotaItem?) -> some View {
        let isStale = snapshot.isStale(now: now)
        let orientation = snapshot.displaySettings.quotaOrientation
        let nextReset = primaryItem.flatMap {
            WidgetResetFormatter.nextResetDate(for: $0.quota, after: now)
        }

        return VStack(alignment: .leading, spacing: 8) {
            smallHeaderRow(primaryItem: primaryItem, isStale: isStale, nextReset: nextReset)
            smallGaugeRow(primaryItem: primaryItem, isStale: isStale, orientation: orientation)
            Spacer(minLength: 0)
            smallFooter(nextReset: nextReset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func smallHeaderRow(
        primaryItem: StatusBarQuotaItem?,
        isStale: Bool,
        nextReset: Date?
    ) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text(primaryItem?.quota.displayTitle ?? "ZMeter")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if isStale {
                ZMeterWidgetStaleBadge(
                    snapshot: snapshot,
                    now: now,
                    isFullColor: renderingMode.isFullColor,
                    colorScheme: colorScheme
                )
            } else if let nextReset {
                Text(
                    WidgetResetFormatter.shortStamp(
                        for: nextReset,
                        now: now,
                        style: snapshot.displaySettings.resetTimeDisplayStyle
                    )
                )
                .font(.system(size: 10, weight: .regular).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .minimumScaleFactor(0.85)
            }
        }
    }

    private func smallGaugeRow(
        primaryItem: StatusBarQuotaItem?,
        isStale: Bool,
        orientation: StatusBarQuotaOrientation
    ) -> some View {
        let isFullColor = renderingMode.isFullColor
        let placeholderStyle = snapshot.displaySettings.defaultProviderStyle
        let paceSchedule = snapshot.displaySettings.paceSchedule
        let baseMode = StatusBarQuotaMode(
            items: primaryItem.map { [$0] } ?? [],
            placeholderStyle: placeholderStyle,
            quotaOrientation: orientation,
            paceSchedule: paceSchedule
        )
        let singleMode = baseMode.adaptedForWidgetRendering(isFullColor: isFullColor)

        return HStack(alignment: .center, spacing: 10) {
            StatusBarQuotaGauge(
                mode: singleMode,
                isStale: isFullColor ? isStale : false,
                showsStaleBadge: false,
                quotaOrientation: orientation,
                paceSchedule: paceSchedule,
                now: now
            )
            .zmeterWidgetAccentable()
            .scaleEffect(1.45)
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                if let quota = primaryItem?.quota {
                    if let session = quota.sessionRemainingPercent {
                        metricLine(label: L("5h"), remainingPercent: session, orientation: orientation)
                    }
                    if let weekly = quota.weeklyRemainingPercent {
                        metricLine(label: L("Wk"), remainingPercent: weekly, orientation: orientation)
                    }
                } else {
                    Text(L("No quota"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func smallFooter(nextReset: Date?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(formattedTodayTokens)
                    .font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.primary)
                    .zmeterWidgetAccentable()
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(L("today"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            if let nextReset {
                Text(
                    WidgetResetFormatter.resetsLabel(
                        for: nextReset,
                        now: now,
                        style: snapshot.displaySettings.resetTimeDisplayStyle
                    )
                )
                .font(.system(size: 10, weight: .regular).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .minimumScaleFactor(0.85)
            }
        }
    }

    private var formattedTodayTokens: String {
        snapshot.tokenTotals.map { SharedTokenFormatter.tokens($0.todayTokens) } ?? "—"
    }

    private func metricLine(
        label: String,
        remainingPercent: Double,
        orientation: StatusBarQuotaOrientation
    ) -> some View {
        let formatted = QuotaOrientationFormatter.labeledPercent(
            fromRemaining: remainingPercent,
            orientation: orientation
        ) ?? "—"
        return HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(formatted)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary)
                .minimumScaleFactor(0.85)
        }
        .lineLimit(1)
    }
}

struct ZMeterMediumWidgetView: View {
    let snapshot: WidgetSnapshot
    let now: Date
    var selectedProviderKey: String?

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
                ZMeterMediumSingleProviderView(
                    item: singleItem,
                    isStale: isStale,
                    orientation: orientation,
                    resetTimeDisplayStyle: snapshot.displaySettings.resetTimeDisplayStyle,
                    paceSchedule: snapshot.displaySettings.paceSchedule,
                    now: now
                )
            } else {
                let isCompactList = items.count >= 3
                let rowSpacing: CGFloat = isCompactList ? 5 : 6
                VStack(alignment: .leading, spacing: rowSpacing) {
                    if !isCompactList {
                        ZMeterWidgetQuotaSectionHeader(orientation: orientation)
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
                title: quota.displayTitle,
                plan: quota.plan,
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
                compactPercent(label: L("Wk"), remainingPercent: weekly, orientation: orientation)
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
