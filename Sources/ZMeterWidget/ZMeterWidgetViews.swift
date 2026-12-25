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

    private var isFullColor: Bool {
        renderingMode == .fullColor
    }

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
                    isFullColor: isFullColor,
                    colorScheme: colorScheme
                )
            } else if let nextReset {
                Text(WidgetResetFormatter.shortStamp(for: nextReset))
                    .font(.system(size: 10, weight: .regular).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func smallGaugeRow(
        primaryItem: StatusBarQuotaItem?,
        isStale: Bool,
        orientation: StatusBarQuotaOrientation
    ) -> some View {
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
                Text(WidgetResetFormatter.resetsLabel(for: nextReset, now: now))
                    .font(.system(size: 10, weight: .regular).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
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

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var isFullColor: Bool {
        renderingMode == .fullColor
    }

    var body: some View {
        let isStale = snapshot.isStale(now: now)
        let orientation = snapshot.displaySettings.quotaOrientation
        let resolution = snapshot.resolveProvider(forProviderKey: selectedProviderKey, uncapped: false)
        let baseMode = StatusBarQuotaMode(
            items: Array(resolution.items.prefix(QuotaDisplaySettings.maxStatusBarProviders)),
            placeholderStyle: snapshot.displaySettings.defaultProviderStyle,
            quotaOrientation: orientation
        ).adaptedForWidgetRendering(isFullColor: isFullColor)
        let items = baseMode.items

        VStack(alignment: .leading, spacing: 8) {
            ZMeterWidgetHeaderView(
                snapshot: snapshot,
                now: now,
                showsOrientation: !items.isEmpty
            )

            if let name = resolution.unavailableProviderName, let reason = resolution.unavailableReason {
                ZMeterPinnedUnavailableView(
                    providerName: name,
                    reason: reason,
                    isCompact: false
                )
            } else if items.isEmpty {
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    StatusBarQuotaGauge(
                        mode: StatusBarQuotaMode(
                            items: [],
                            placeholderStyle: baseMode.placeholderStyle,
                            quotaOrientation: orientation
                        ),
                        isStale: isFullColor ? isStale : false,
                        showsStaleBadge: false,
                        quotaOrientation: orientation,
                        now: now
                    )
                    .zmeterWidgetAccentable()
                    .scaleEffect(1.2)
                    .frame(width: 24, height: 24)
                    Text(L("No active quota providers"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items) { item in
                        providerRow(item: item, isStale: isStale, orientation: orientation)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func providerRow(
        item: StatusBarQuotaItem,
        isStale: Bool,
        orientation: StatusBarQuotaOrientation
    ) -> some View {
        let singleMode = StatusBarQuotaMode(
            items: [item],
            placeholderStyle: item.style,
            quotaOrientation: orientation,
            paceSchedule: snapshot.displaySettings.paceSchedule
        )
        let quota = item.quota
        let nextReset = WidgetResetFormatter.nextResetDate(for: quota, after: now)
        let fillOpacity: Double = isFullColor ? (colorScheme == .dark ? 0.06 : 0.04) : 0.10
        let strokeOpacity: Double = isFullColor ? (colorScheme == .dark ? 0.08 : 0.06) : 0.24

        return HStack(alignment: .center, spacing: 8) {
            StatusBarQuotaGauge(
                mode: singleMode,
                isStale: isFullColor ? isStale : false,
                showsStaleBadge: false,
                quotaOrientation: orientation,
                paceSchedule: snapshot.displaySettings.paceSchedule,
                now: now
            )
            .zmeterWidgetAccentable()
            .frame(width: 20, height: 20)

            providerIdentity(quota: quota)
            Spacer(minLength: 4)
            providerMetrics(quota: quota, nextReset: nextReset, orientation: orientation)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(fillOpacity))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.primary.opacity(strokeOpacity), lineWidth: 0.75)
        }
    }

    private func providerIdentity(quota: ProviderQuota) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(quota.displayTitle)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            if !quota.plan.isEmpty {
                Text(quota.plan)
                    .font(.system(size: 9.5, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(minWidth: 72, alignment: .leading)
    }

    private func providerMetrics(
        quota: ProviderQuota,
        nextReset: Date?,
        orientation: StatusBarQuotaOrientation
    ) -> some View {
        HStack(spacing: 8) {
            if let session = quota.sessionRemainingPercent {
                compactPercent(label: L("5h"), remainingPercent: session, orientation: orientation)
            }
            if let weekly = quota.weeklyRemainingPercent {
                compactPercent(label: L("Wk"), remainingPercent: weekly, orientation: orientation)
            }
            if let nextReset {
                Text(WidgetResetFormatter.shortStamp(for: nextReset, now: now))
                    .font(.system(size: 10, weight: .regular).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 38, alignment: .trailing)
                    .lineLimit(1)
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
        return HStack(spacing: 2.5) {
            Text(label)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(formatted)
                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary)
        }
        .lineLimit(1)
    }
}
