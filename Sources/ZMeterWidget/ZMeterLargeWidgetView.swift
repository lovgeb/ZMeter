import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

struct ZMeterLargeWidgetView: View {
    let snapshot: WidgetSnapshot
    let now: Date
    let selectedProviderKey: String?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var isFullColor: Bool {
        renderingMode == .fullColor
    }

    var body: some View {
        let isStale = snapshot.isStale(now: now)
        let orientation = snapshot.displaySettings.quotaOrientation
        let resolution = snapshot.resolveProvider(forProviderKey: selectedProviderKey, uncapped: true)
        let slice = snapshot.largeWidgetDisplaySlice(forProviderKey: selectedProviderKey)
        let isCompactLayout = slice.items.count > 5 || slice.overflowCount > 0
        let rowSpacing: CGFloat = isCompactLayout ? 5 : 8
        let verticalPadding: CGFloat = isCompactLayout ? 5 : 7
        let placeholderStyle = isFullColor
            ? snapshot.displaySettings.defaultProviderStyle
            : snapshot.displaySettings.defaultProviderStyle.desktopMonochromeVariant

        VStack(alignment: .leading, spacing: 10) {
            ZMeterWidgetHeaderView(
                snapshot: snapshot,
                now: now,
                showsOrientation: !slice.items.isEmpty
            )

            if let name = resolution.unavailableProviderName, let reason = resolution.unavailableReason {
                ZMeterPinnedUnavailableView(
                    providerName: name,
                    reason: reason,
                    isCompact: false
                )
            } else if slice.items.isEmpty {
                emptyQuotaState(
                    placeholderStyle: placeholderStyle,
                    isStale: isStale,
                    orientation: orientation
                )
            } else if slice.items.count == 1, slice.overflowCount == 0, let singleItem = slice.items.first {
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
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func emptyQuotaState(
        placeholderStyle: StatusBarProviderStyle,
        isStale: Bool,
        orientation: StatusBarQuotaOrientation
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                StatusBarQuotaGauge(
                    mode: StatusBarQuotaMode(
                        items: [],
                        placeholderStyle: placeholderStyle,
                        quotaOrientation: orientation
                    ),
                    isStale: isFullColor ? isStale : false,
                    showsStaleBadge: false,
                    quotaOrientation: orientation,
                    now: now
                )
                .zmeterWidgetAccentable()
                .scaleEffect(1.25)
                .frame(width: 26, height: 26)
                Text(L("No active quota providers"))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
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
        let singleMode = StatusBarQuotaMode(
            items: [item],
            placeholderStyle: item.style,
            quotaOrientation: orientation,
            paceSchedule: snapshot.displaySettings.paceSchedule
        ).adaptedForWidgetRendering(isFullColor: isFullColor)
        let quota = item.quota
        let nextReset = WidgetResetFormatter.nextResetDate(for: quota, after: now)
        let fillOpacity: Double = isFullColor ? (colorScheme == .dark ? 0.06 : 0.04) : 0.10
        let strokeOpacity: Double = isFullColor ? (colorScheme == .dark ? 0.08 : 0.06) : 0.24

        return HStack(alignment: .center, spacing: 10) {
            StatusBarQuotaGauge(
                mode: singleMode,
                isStale: isFullColor ? isStale : false,
                showsStaleBadge: false,
                quotaOrientation: orientation,
                paceSchedule: snapshot.displaySettings.paceSchedule,
                now: now
            )
            .zmeterWidgetAccentable()
            .scaleEffect(1.3)
            .frame(width: 26, height: 26)

            largeProviderIdentity(quota: quota)

            Spacer(minLength: 6)

            quotaMetricsStack(quota: quota, orientation: orientation)

            if let nextReset {
                Text(WidgetResetFormatter.shortStamp(for: nextReset, now: now))
                    .font(.system(size: 10, weight: .regular).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 38, alignment: .trailing)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, verticalPadding)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(fillOpacity))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(strokeOpacity), lineWidth: 0.75)
        }
    }

    private func largeProviderIdentity(quota: ProviderQuota) -> some View {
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

    private var isFullColor: Bool {
        renderingMode == .fullColor
    }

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
                    isFullColor: isFullColor,
                    colorScheme: colorScheme
                )
            }

            Spacer(minLength: 4)

            ZMeterWidgetRefreshButton()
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

    private var isFullColor: Bool {
        renderingMode == .fullColor
    }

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
        Image(systemName: "arrow.clockwise")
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
