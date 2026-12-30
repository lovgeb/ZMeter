import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

struct ZMeterWidgetHeaderView: View {
    let snapshot: WidgetSnapshot
    var now: Date = .init()

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let isStale = snapshot.isStale(now: now)
        HStack(alignment: .center, spacing: 8) {
            Text("ZMeter")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)
                .lineLimit(1)

            if let totals = snapshot.tokenTotals {
                tokenSummaryLine(totals: totals)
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

    private func tokenSummaryLine(totals: WidgetTokenTotals) -> some View {
        let isFullColor = renderingMode.isFullColor
        let labelColor: Color = isFullColor ? .secondary : .primary.opacity(0.85)
        let separatorColor: Color = isFullColor ? Color.secondary.opacity(0.55) : .primary
        return HStack(alignment: .firstTextBaseline, spacing: 5) {
            tokenStat(
                title: L("Today"),
                value: SharedTokenFormatter.tokens(totals.todayTokens),
                labelColor: labelColor
            )
            Text("·")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(separatorColor)
            tokenStat(
                title: L("Week"),
                value: SharedTokenFormatter.tokens(totals.weekTokens),
                labelColor: labelColor
            )
        }
        .lineLimit(1)
        .minimumScaleFactor(0.85)
    }

    private func tokenStat(title: String, value: String, labelColor: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(labelColor)
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary)
        }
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
