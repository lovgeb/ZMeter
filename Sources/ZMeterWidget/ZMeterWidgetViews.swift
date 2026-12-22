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
                case .systemMedium:
                    ZMeterMediumWidgetView(snapshot: snapshot, now: entry.date)
                default:
                    ZMeterSmallWidgetView(snapshot: snapshot, now: entry.date)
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

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var isFullColor: Bool {
        renderingMode == .fullColor
    }

    var body: some View {
        let isStale = snapshot.isStale(now: now)
        let mode = snapshot.statusBarQuotaMode.adaptedForWidgetRendering(isFullColor: isFullColor)
        let primaryItem = mode.items.first
        let singleMode = primaryItem.map {
            StatusBarQuotaMode(items: [$0], placeholderStyle: mode.placeholderStyle)
        } ?? StatusBarQuotaMode(items: [], placeholderStyle: mode.placeholderStyle)

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Text(primaryItem?.quota.provider ?? "ZMeter")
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
                }
            }

            HStack(alignment: .center, spacing: 10) {
                StatusBarQuotaGauge(
                    mode: singleMode,
                    isStale: isFullColor ? isStale : false,
                    showsStaleBadge: false,
                    now: now
                )
                .zmeterWidgetAccentable()
                .scaleEffect(1.45)
                .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 2) {
                    if let quota = primaryItem?.quota {
                        if let session = quota.sessionRemainingPercent {
                            metricLine(label: "5h", percent: session)
                        }
                        if let weekly = quota.weeklyRemainingPercent {
                            metricLine(label: "Wk", percent: weekly)
                        }
                    } else {
                        Text("No quota")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(formattedTodayTokens)
                        .font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.primary)
                        .zmeterWidgetAccentable()
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text("today")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }

                if let nextReset = primaryItem.flatMap({
                    WidgetResetFormatter.nextResetDate(for: $0.quota, after: now)
                }) {
                    Text("Resets \(WidgetResetFormatter.shortStamp(for: nextReset))")
                        .font(.system(size: 10, weight: .regular).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var formattedTodayTokens: String {
        snapshot.tokenTotals.map { SharedTokenFormatter.tokens($0.todayTokens) } ?? "—"
    }

    private func metricLine(label: String, percent: Double) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(SharedPercentFormatter.roundedPercent(percent))
                .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary)
        }
        .lineLimit(1)
    }
}

struct ZMeterMediumWidgetView: View {
    let snapshot: WidgetSnapshot
    let now: Date

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var isFullColor: Bool {
        renderingMode == .fullColor
    }

    var body: some View {
        let isStale = snapshot.isStale(now: now)
        let mode = snapshot.statusBarQuotaMode.adaptedForWidgetRendering(isFullColor: isFullColor)
        let items = Array(mode.items.prefix(QuotaDisplaySettings.maxStatusBarProviders))

        VStack(alignment: .leading, spacing: 8) {
            headerRow(isStale: isStale)

            if items.isEmpty {
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    StatusBarQuotaGauge(
                        mode: StatusBarQuotaMode(items: [], placeholderStyle: mode.placeholderStyle),
                        isStale: isFullColor ? isStale : false,
                        showsStaleBadge: false,
                        now: now
                    )
                    .zmeterWidgetAccentable()
                    .scaleEffect(1.2)
                    .frame(width: 24, height: 24)
                    Text("No active quota providers")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items) { item in
                        providerRow(item: item, isStale: isStale)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func headerRow(isStale: Bool) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text("ZMeter")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)
                .lineLimit(1)

            if let totals = snapshot.tokenTotals {
                HStack(spacing: 5) {
                    tokenPill(title: "Today", value: SharedTokenFormatter.tokens(totals.todayTokens))
                    tokenPill(title: "Week", value: SharedTokenFormatter.tokens(totals.weekTokens))
                }
            }

            if isStale {
                ZMeterWidgetStaleBadge(
                    snapshot: snapshot,
                    now: now,
                    isFullColor: isFullColor,
                    colorScheme: colorScheme
                )
            }

            Spacer(minLength: 4)

            if let refreshURL = WidgetDeepLink.refreshURL {
                Link(destination: refreshURL) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isFullColor ? .secondary : .primary)
                        .frame(width: 20, height: 20)
                        .background(
                            Circle()
                                .fill(Color.primary.opacity(isFullColor ? 0.08 : 0.12))
                        )
                        .overlay(
                            Circle()
                                .stroke(
                                    Color.primary.opacity(isFullColor ? 0.10 : 0.30),
                                    lineWidth: 0.75
                                )
                        )
                }
                .accessibilityLabel("Refresh ZMeter")
            }
        }
    }

    private func tokenPill(title: String, value: String) -> some View {
        let fillOpacity: Double = isFullColor ? (colorScheme == .dark ? 0.10 : 0.06) : 0.12
        let strokeOpacity: Double = isFullColor ? (colorScheme == .dark ? 0.10 : 0.08) : 0.30
        return HStack(spacing: 3) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(isFullColor ? .secondary : .primary)
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            Capsule().fill(Color.primary.opacity(fillOpacity))
        )
        .overlay(
            Capsule().stroke(Color.primary.opacity(strokeOpacity), lineWidth: 0.75)
        )
        .lineLimit(1)
    }

    private func providerRow(item: StatusBarQuotaItem, isStale: Bool) -> some View {
        let singleMode = StatusBarQuotaMode(items: [item], placeholderStyle: item.style)
        let quota = item.quota
        let nextReset = WidgetResetFormatter.nextResetDate(for: quota, after: now)
        let fillOpacity: Double = isFullColor ? (colorScheme == .dark ? 0.06 : 0.04) : 0.10
        let strokeOpacity: Double = isFullColor ? (colorScheme == .dark ? 0.08 : 0.06) : 0.24

        return HStack(alignment: .center, spacing: 8) {
            StatusBarQuotaGauge(
                mode: singleMode,
                isStale: isFullColor ? isStale : false,
                showsStaleBadge: false,
                now: now
            )
            .zmeterWidgetAccentable()
            .frame(width: 20, height: 20)

            providerIdentity(quota: quota)
            Spacer(minLength: 4)
            providerMetrics(quota: quota, nextReset: nextReset)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(fillOpacity))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.primary.opacity(strokeOpacity), lineWidth: 0.75)
        )
    }

    private func providerIdentity(quota: ProviderQuota) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(quota.provider)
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

    private func providerMetrics(quota: ProviderQuota, nextReset: Date?) -> some View {
        HStack(spacing: 8) {
            if let session = quota.sessionRemainingPercent {
                compactPercent(label: "5h", percent: session)
            }
            if let weekly = quota.weeklyRemainingPercent {
                compactPercent(label: "Wk", percent: weekly)
            }
            if let nextReset {
                Text(WidgetResetFormatter.shortStamp(for: nextReset))
                    .font(.system(size: 10, weight: .regular).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 38, alignment: .trailing)
                    .lineLimit(1)
            }
        }
    }

    private func compactPercent(label: String, percent: Double) -> some View {
        HStack(spacing: 2.5) {
            Text(label)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(SharedPercentFormatter.roundedPercent(percent))
                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary)
        }
        .lineLimit(1)
    }
}
