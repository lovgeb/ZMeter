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

    var body: some View {
        let mode = snapshot.statusBarQuotaMode
        let orientation = snapshot.displaySettings.quotaOrientation
        let primaryItem = mode.items.first
        let singleMode = primaryItem.map {
            StatusBarQuotaMode(
                items: [$0],
                placeholderStyle: mode.placeholderStyle,
                quotaOrientation: orientation
            )
        } ?? StatusBarQuotaMode(
            items: [],
            placeholderStyle: mode.placeholderStyle,
            quotaOrientation: orientation
        )

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Text(primaryItem?.quota.provider ?? "ZMeter")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if snapshot.isQuotaStale {
                    Circle()
                        .fill(SharedQuotaColors.warning(for: colorScheme))
                        .frame(width: 6, height: 6)
                }
            }

            HStack(alignment: .center, spacing: 10) {
                StatusBarQuotaGauge(
                    mode: singleMode,
                    isStale: snapshot.isQuotaStale,
                    quotaOrientation: orientation,
                    now: now
                )
                .scaleEffect(1.45)
                .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 2) {
                    if let quota = primaryItem?.quota {
                        if let session = quota.sessionRemainingPercent {
                            metricLine(label: "5h", remainingPercent: session, orientation: orientation)
                        }
                        if let weekly = quota.weeklyRemainingPercent {
                            metricLine(label: "Wk", remainingPercent: weekly, orientation: orientation)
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

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let mode = snapshot.statusBarQuotaMode
        let orientation = snapshot.displaySettings.quotaOrientation
        let items = Array(mode.items.prefix(QuotaDisplaySettings.maxStatusBarProviders))

        VStack(alignment: .leading, spacing: 8) {
            headerRow(orientation: orientation, showsOrientation: !items.isEmpty)

            if items.isEmpty {
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    StatusBarQuotaGauge(
                        mode: StatusBarQuotaMode(
                            items: [],
                            placeholderStyle: mode.placeholderStyle,
                            quotaOrientation: orientation
                        ),
                        isStale: snapshot.isQuotaStale,
                        quotaOrientation: orientation,
                        now: now
                    )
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
                        providerRow(item: item, orientation: orientation)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func headerRow(
        orientation: StatusBarQuotaOrientation,
        showsOrientation: Bool
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("ZMeter")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                if showsOrientation {
                    Text("· \(QuotaOrientationFormatter.suffixLabel(orientation: orientation))")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if let totals = snapshot.tokenTotals {
                HStack(spacing: 6) {
                    tokenPill(title: "Today", value: SharedTokenFormatter.tokens(totals.todayTokens))
                    tokenPill(title: "Week", value: SharedTokenFormatter.tokens(totals.weekTokens))
                }
            }

            Spacer(minLength: 4)

            if let refreshURL = WidgetDeepLink.refreshURL {
                Link(destination: refreshURL) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Refresh ZMeter")
            }
        }
    }

    private func tokenPill(title: String, value: String) -> some View {
        HStack(spacing: 3) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06))
        )
        .lineLimit(1)
    }

    private func providerRow(
        item: StatusBarQuotaItem,
        orientation: StatusBarQuotaOrientation
    ) -> some View {
        let singleMode = StatusBarQuotaMode(items: [item], placeholderStyle: item.style, quotaOrientation: orientation)
        let quota = item.quota
        let nextReset = WidgetResetFormatter.nextResetDate(for: quota, after: now)

        return HStack(alignment: .center, spacing: 8) {
            StatusBarQuotaGauge(
                mode: singleMode,
                isStale: snapshot.isQuotaStale,
                quotaOrientation: orientation,
                now: now
            )
            .frame(width: 20, height: 20)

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

            Spacer(minLength: 4)

            HStack(spacing: 8) {
                if let session = quota.sessionRemainingPercent {
                    compactPercent(label: "5h", remainingPercent: session, orientation: orientation)
                }
                if let weekly = quota.weeklyRemainingPercent {
                    compactPercent(label: "Wk", remainingPercent: weekly, orientation: orientation)
                }
            }

            if let nextReset {
                Text(WidgetResetFormatter.shortStamp(for: nextReset))
                    .font(.system(size: 10, weight: .regular).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 38, alignment: .trailing)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04))
        )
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

struct ZMeterEmptyWidgetView: View {
    let isCompact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                StatusBarQuotaGauge(
                    mode: StatusBarQuotaMode(
                        items: [],
                        placeholderStyle: .rainbowRings,
                        quotaOrientation: .remaining
                    ),
                    isStale: false,
                    quotaOrientation: .remaining
                )
                .frame(width: 20, height: 20)
                Text("ZMeter")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
            }

            Spacer(minLength: 0)

            Text(isCompact ? "Open ZMeter" : "Open ZMeter to sync quotas")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)

            Text("Tap to launch and refresh usage.")
                .font(.system(size: 10.5, weight: .regular))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private extension View {
    @ViewBuilder
    func zmeterWidgetBackground() -> some View {
        if #available(macOS 14.0, *) {
            containerBackground(.fill.tertiary, for: .widget)
        } else {
            padding(12)
                .background(.regularMaterial)
        }
    }
}
