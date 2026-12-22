import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

struct ZMeterLargeWidgetView: View {
    let snapshot: WidgetSnapshot
    let now: Date
    let selectedProviderKey: String?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let slice = snapshot.largeWidgetDisplaySlice(forProviderKey: selectedProviderKey)
        let isCompactLayout = slice.items.count > 5 || slice.overflowCount > 0
        let rowSpacing: CGFloat = isCompactLayout ? 5 : 8
        let verticalPadding: CGFloat = isCompactLayout ? 5 : 7

        VStack(alignment: .leading, spacing: 10) {
            ZMeterWidgetHeaderView(snapshot: snapshot)

            if slice.items.isEmpty {
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    StatusBarQuotaGauge(
                        mode: StatusBarQuotaMode(
                            items: [],
                            placeholderStyle: snapshot.displaySettings.defaultProviderStyle
                        ),
                        isStale: snapshot.isQuotaStale,
                        now: now
                    )
                    .scaleEffect(1.25)
                    .frame(width: 26, height: 26)
                    Text("No active quota providers")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: rowSpacing) {
                    ForEach(slice.items) { item in
                        largeProviderRow(item: item, verticalPadding: verticalPadding)
                    }
                    if slice.overflowCount > 0 {
                        HStack(spacing: 4) {
                            Text("+\(slice.overflowCount) more")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 4)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func largeProviderRow(item: StatusBarQuotaItem, verticalPadding: CGFloat) -> some View {
        let singleMode = StatusBarQuotaMode(items: [item], placeholderStyle: item.style)
        let quota = item.quota
        let nextReset = WidgetResetFormatter.nextResetDate(for: quota, after: now)

        return HStack(alignment: .center, spacing: 10) {
            StatusBarQuotaGauge(
                mode: singleMode,
                isStale: snapshot.isQuotaStale,
                now: now
            )
            .scaleEffect(1.3)
            .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(quota.provider)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if !quota.plan.isEmpty {
                    Text(quota.plan)
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(minWidth: 84, alignment: .leading)

            Spacer(minLength: 6)

            quotaMetricsStack(quota: quota)

            if let nextReset {
                Text(WidgetResetFormatter.shortStamp(for: nextReset))
                    .font(.system(size: 10, weight: .regular).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 38, alignment: .trailing)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, verticalPadding)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04))
        )
    }

    private func quotaMetricsStack(quota: ProviderQuota) -> some View {
        VStack(alignment: .trailing, spacing: 1.5) {
            if let session = quota.sessionRemainingPercent {
                Text("5h \(SharedPercentFormatter.roundedPercent(session))")
                    .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            if let weekly = quota.weeklyRemainingPercent {
                Text("Wk \(SharedPercentFormatter.roundedPercent(weekly))")
                    .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

struct ZMeterWidgetHeaderView: View {
    let snapshot: WidgetSnapshot
    var showsOrientation: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("ZMeter")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                if showsOrientation {
                    let suffix = QuotaOrientationFormatter.suffixLabel(
                        orientation: snapshot.displaySettings.quotaOrientation
                    )
                    Text("· \(suffix)")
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

            ZMeterWidgetRefreshButton()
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
            Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06),
            in: Capsule()
        )
        .lineLimit(1)
    }
}

struct ZMeterWidgetRefreshButton: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        #if canImport(AppIntents)
            if #available(macOS 14.0, *) {
                Button(intent: RefreshQuotaIntent()) {
                    refreshIcon
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Refresh ZMeter")
            } else {
                legacyRefreshLink
            }
        #else
            legacyRefreshLink
        #endif
    }

    @ViewBuilder
    private var legacyRefreshLink: some View {
        if let refreshURL = WidgetDeepLink.refreshURL {
            Link(destination: refreshURL) {
                refreshIcon
            }
            .accessibilityLabel("Refresh ZMeter")
        }
    }

    private var refreshIcon: some View {
        Image(systemName: "arrow.clockwise")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 22, height: 22)
            .background(
                Circle().fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06))
            )
    }
}
