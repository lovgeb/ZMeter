import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

struct ZMeterSmallWidgetView: View {
    let snapshot: WidgetSnapshot
    let now: Date
    var selectedProviderKey: String?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let resolution = snapshot.resolveProvider(forProviderKey: selectedProviderKey, uncapped: false)
        switch resolution {
        case let .pinnedHidden(_, name):
            ZMeterPinnedUnavailableView(providerName: name, reason: .hidden, isCompact: true)
        case let .pinnedAbsent(_, name):
            ZMeterPinnedUnavailableView(providerName: name, reason: .absent, isCompact: true)
        case let .pinned(item):
            smallPinnedContent(item: item)
        case let .followMenuBar(items):
            smallFollowMenuBarContent(primaryItem: items.first)
        }
    }

    private func smallPinnedContent(item: StatusBarQuotaItem) -> some View {
        let isStale = snapshot.isStale(now: now)
        let orientation = snapshot.displaySettings.quotaOrientation
        let paceSchedule = snapshot.displaySettings.paceSchedule
        let quota = item.quota
        let dominantTier = QuotaPaceCalculator.dominantTier(for: quota, now: now, schedule: paceSchedule)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                ZMeterWidgetSingleProviderGauge(
                    item: item,
                    isStale: isStale,
                    orientation: orientation,
                    paceSchedule: paceSchedule,
                    now: now,
                    scale: 1.1,
                    frameSize: 22
                )
                Text(quota.displayTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                smallHeaderStatus(isStale: isStale, dominantTier: dominantTier)
            }

            Spacer(minLength: 2)
            smallPinnedWindows(quota: quota, orientation: orientation, paceSchedule: paceSchedule)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func smallPinnedWindows(
        quota: ProviderQuota,
        orientation: StatusBarQuotaOrientation,
        paceSchedule: QuotaPaceSchedule
    ) -> some View {
        let sessionPace = QuotaPaceCalculator.evaluateSession(for: quota, now: now, schedule: paceSchedule)
        let weeklyPace = QuotaPaceCalculator.evaluateWeekly(for: quota, now: now, schedule: paceSchedule)
        if quota.sessionRemainingPercent != nil || quota.weeklyRemainingPercent != nil {
            VStack(alignment: .leading, spacing: 10) {
                if let session = quota.sessionRemainingPercent {
                    ZMeterWidgetWindowMeter(
                        title: L("5h"),
                        remainingPercent: session,
                        resetsAt: quota.sessionResetsAt,
                        pace: sessionPace,
                        isWeekly: false,
                        orientation: orientation,
                        resetTimeDisplayStyle: snapshot.displaySettings.resetTimeDisplayStyle,
                        now: now,
                        showsOrientationLabel: true,
                        valueFontSize: 16,
                        barHeight: 5.5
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
                        resetTimeDisplayStyle: snapshot.displaySettings.resetTimeDisplayStyle,
                        now: now,
                        showsOrientationLabel: true,
                        valueFontSize: 16,
                        barHeight: 5.5
                    )
                }
            }
        } else {
            Text(L("No quota"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }

    private func smallFollowMenuBarContent(primaryItem: StatusBarQuotaItem?) -> some View {
        let isStale = snapshot.isStale(now: now)
        let orientation = snapshot.displaySettings.quotaOrientation
        let paceSchedule = snapshot.displaySettings.paceSchedule
        let dominantTier = primaryItem.flatMap {
            QuotaPaceCalculator.dominantTier(for: $0.quota, now: now, schedule: paceSchedule)
        }
        let nextReset = primaryItem.flatMap {
            WidgetResetFormatter.nextResetDate(for: $0.quota, after: now)
        }

        return VStack(alignment: .leading, spacing: 8) {
            smallHeaderRow(primaryItem: primaryItem, isStale: isStale, dominantTier: dominantTier)
            smallGaugeRow(primaryItem: primaryItem, isStale: isStale, orientation: orientation)
            Spacer(minLength: 0)
            smallFooter(nextReset: nextReset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func smallHeaderStatus(isStale: Bool, dominantTier: QuotaPaceTier?) -> some View {
        if isStale {
            ZMeterWidgetStaleBadge(
                snapshot: snapshot,
                now: now,
                isFullColor: renderingMode.isFullColor,
                colorScheme: colorScheme
            )
        } else if dominantTier == .runningHot {
            ZMeterWidgetRunningHotIcon(fontSize: 10.5)
        }
    }

    private func smallHeaderRow(
        primaryItem: StatusBarQuotaItem?,
        isStale: Bool,
        dominantTier: QuotaPaceTier?
    ) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text(primaryItem?.quota.displayTitle ?? "ZMeter")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            smallHeaderStatus(isStale: isStale, dominantTier: dominantTier)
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
        let singleMode = StatusBarQuotaMode(
            items: primaryItem.map { [$0] } ?? [],
            placeholderStyle: placeholderStyle,
            quotaOrientation: orientation,
            paceSchedule: paceSchedule
        ).adaptedForWidgetRendering(isFullColor: isFullColor)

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
                Text(widgetL("today total", zh: "今日总计"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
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
