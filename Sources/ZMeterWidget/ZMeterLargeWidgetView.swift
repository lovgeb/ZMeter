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
        let isCompactLayout = slice.items.count > 5 || slice.overflowCount > 0
        let rowSpacing: CGFloat = isCompactLayout ? 5 : 8
        let verticalPadding: CGFloat = isCompactLayout ? 5 : 7

        ZMeterWidgetStateContainer(
            snapshot: snapshot,
            now: now,
            resolution: resolution,
            hasItems: !slice.items.isEmpty,
            headerSpacing: 10,
            emptyGaugeScale: 1.25,
            emptyGaugeFrameSize: 26,
            emptyFontSize: 12.5
        ) {
            if slice.items.count == 1, slice.overflowCount == 0, let singleItem = slice.items.first {
                ZMeterLargeSingleProviderView(
                    item: singleItem,
                    tokenTotals: snapshot.tokenTotals,
                    isStale: isStale,
                    orientation: orientation,
                    paceSchedule: snapshot.displaySettings.paceSchedule,
                    now: now
                )
            } else {
                VStack(alignment: .leading, spacing: rowSpacing) {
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
    }

    private func largeProviderRow(
        item: StatusBarQuotaItem,
        isStale: Bool,
        orientation: StatusBarQuotaOrientation,
        verticalPadding: CGFloat
    ) -> some View {
        let quota = item.quota
        let nextReset = WidgetResetFormatter.nextResetDate(for: quota, after: now)

        return HStack(alignment: .center, spacing: 10) {
            ZMeterWidgetSingleProviderGauge(
                item: item,
                isStale: isStale,
                orientation: orientation,
                paceSchedule: snapshot.displaySettings.paceSchedule,
                now: now,
                scale: 1.3,
                frameSize: 26
            )

            ZMeterProviderIdentityView(
                title: quota.provider,
                plan: quota.plan,
                spacing: 1.5,
                providerFontSize: 12,
                planFontSize: 10,
                minWidth: 84
            )

            Spacer(minLength: 6)

            quotaMetricsStack(quota: quota, orientation: orientation)

            if let nextReset {
                ZMeterWidgetResetStampView(resetDate: nextReset, now: now)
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

struct ZMeterWidgetHeaderView: View {
    let snapshot: WidgetSnapshot
    var now: Date = .init()
    var showsOrientation: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let isStale = snapshot.isStale(now: now)
        HStack(alignment: .center, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("ZMeter")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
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
                HStack(spacing: 5) {
                    tokenPill(title: L("Today"), value: SharedTokenFormatter.tokens(totals.todayTokens))
                    tokenPill(title: L("Week"), value: SharedTokenFormatter.tokens(totals.weekTokens))
                }
            }

            if isStale {
                ZMeterWidgetStaleBadge(
                    snapshot: snapshot,
                    now: now,
                    isFullColor: renderingMode.isFullColor,
                    colorScheme: colorScheme
                )
            }

            Spacer(minLength: 4)

            ZMeterWidgetRefreshButton()
        }
    }

    private func tokenPill(title: String, value: String) -> some View {
        let isFullColor = renderingMode.isFullColor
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
        .background {
            Capsule().fill(Color.primary.opacity(fillOpacity))
        }
        .overlay {
            Capsule().stroke(Color.primary.opacity(strokeOpacity), lineWidth: 0.75)
        }
        .lineLimit(1)
    }
}

struct ZMeterWidgetRefreshButton: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        #if canImport(AppIntents)
            if #available(macOS 14.0, *) {
                Button(intent: RefreshQuotaIntent()) {
                    refreshIcon
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Refresh ZMeter"))
            } else {
                legacyRefreshLink
            }
        #else
            legacyRefreshLink
        #endif
    }

    @ViewBuilder
    private var legacyRefreshLink: some View {
        if let refreshURL = WidgetDeepLink.silentRefreshURL {
            Link(destination: refreshURL) {
                refreshIcon
            }
            .accessibilityLabel(L("Refresh ZMeter"))
        }
    }

    private var refreshIcon: some View {
        let isFullColor = renderingMode.isFullColor
        return Image(systemName: "arrow.clockwise")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(isFullColor ? .secondary : .primary)
            .frame(width: 22, height: 22)
            .background {
                Circle()
                    .fill(Color.primary.opacity(isFullColor ? (colorScheme == .dark ? 0.10 : 0.06) : 0.12))
            }
            .overlay {
                Circle()
                    .stroke(
                        Color.primary.opacity(isFullColor ? 0.10 : 0.30),
                        lineWidth: 0.75
                    )
            }
    }
}
