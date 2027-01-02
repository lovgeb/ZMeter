import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

struct ZMeterExtraLargeWidgetView: View {
    let snapshot: WidgetSnapshot
    let now: Date
    let selectedProviderKey: String?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.statusColorPreferences) private var statusColorPreferences
    @Environment(\.widgetRenderingMode) private var renderingMode

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        let isStale = snapshot.isStale(now: now)
        let orientation = snapshot.displaySettings.quotaOrientation
        let resolution = snapshot.resolveProvider(forProviderKey: selectedProviderKey, uncapped: true)
        let slice = snapshot.extraLargeWidgetDisplaySlice(forProviderKey: selectedProviderKey)

        VStack(alignment: .leading, spacing: 10) {
            extraLargeHeader(isStale: isStale)

            if let name = resolution.unavailableProviderName, let reason = resolution.unavailableReason {
                ZMeterPinnedUnavailableView(
                    providerName: name,
                    reason: reason,
                    isCompact: false
                )
            } else if slice.items.isEmpty {
                ZMeterEmptyQuotaStateView(
                    placeholderStyle: snapshot.displaySettings.defaultProviderStyle,
                    isStale: isStale,
                    orientation: orientation,
                    now: now,
                    gaugeScale: 1.35,
                    gaugeFrameSize: 28,
                    fontSize: 13
                )
            } else {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(slice.items) { item in
                        providerCard(item: item, isStale: isStale, orientation: orientation)
                    }
                }
                if slice.overflowCount > 0 {
                    HStack(spacing: 4) {
                        Text(String(format: L("+%d more"), slice.overflowCount))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 4)
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func extraLargeHeader(isStale: Bool) -> some View {
        let isFullColor = renderingMode.isFullColor
        let highContrast = statusColorPreferences.effectiveHighContrast(for: colorSchemeContrast)
        let positiveColor = isFullColor
            ? SharedQuotaColors.positive(
                for: colorScheme,
                highContrast: highContrast,
                overrides: statusColorPreferences.overrides
            )
            : .primary
        return HStack(alignment: .center, spacing: 8) {
            Text("ZMeter")
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)
                .lineLimit(1)

            if isStale {
                ZMeterWidgetStaleBadge(
                    snapshot: snapshot,
                    now: now,
                    isFullColor: isFullColor,
                    colorScheme: colorScheme
                )
            }

            Spacer(minLength: 6)

            if let totals = snapshot.tokenTotals {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(SharedTokenFormatter.tokens(totals.todayTokens))
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(positiveColor)
                        .zmeterWidgetAccentable()
                    Text(L("today"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("·")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(SharedTokenFormatter.tokens(totals.weekTokens))
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.primary)
                    Text("7d")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
            }

            ZMeterWidgetRefreshButton()
        }
    }

    private func providerCard(
        item: StatusBarQuotaItem,
        isStale: Bool,
        orientation: StatusBarQuotaOrientation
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
        let compactPlan = SharedPlanFormatter.compactLabel(visiblePlan)
        let title = compactPlan.isEmpty ? displayTitle : "\(displayTitle) \(compactPlan)"

        return HStack(alignment: .center, spacing: 10) {
            ZMeterWidgetSingleProviderGauge(
                item: item,
                isStale: isStale,
                orientation: orientation,
                paceSchedule: snapshot.displaySettings.paceSchedule,
                now: now,
                scale: 1.55,
                frameSize: 34
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                cardMetricsLine(quota: quota, orientation: orientation)

                if let nextReset {
                    Text(
                        WidgetResetFormatter.shortStamp(
                            for: nextReset,
                            now: now,
                            style: snapshot.displaySettings.resetTimeDisplayStyle
                        )
                    )
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .zmeterWidgetCardChrome(cornerRadius: 12)
    }

    private func metricColor(for quota: ProviderQuota, isWeekly: Bool) -> Color {
        let schedule = snapshot.displaySettings.paceSchedule
        let remaining = isWeekly ? quota.weeklyRemainingPercent : quota.sessionRemainingPercent
        let pace = isWeekly
            ? QuotaPaceCalculator.evaluateWeekly(for: quota, now: now, schedule: schedule)
            : QuotaPaceCalculator.evaluateSession(for: quota, now: now, schedule: schedule)
        return SharedQuotaColors.healthColor(
            remainingPercent: remaining,
            pace: pace,
            isWeekly: isWeekly,
            isFullColor: renderingMode.isFullColor,
            colorScheme: colorScheme,
            highContrast: statusColorPreferences.effectiveHighContrast(for: colorSchemeContrast),
            overrides: statusColorPreferences.overrides
        )
    }

    private func cardMetricsLine(
        quota: ProviderQuota,
        orientation: StatusBarQuotaOrientation
    ) -> some View {
        let sessionColor = metricColor(for: quota, isWeekly: false)
        let weeklyColor = metricColor(for: quota, isWeekly: true)

        return HStack(spacing: 4) {
            if let session = quota.sessionRemainingPercent {
                let text = QuotaOrientationFormatter.percentText(
                    fromRemaining: session,
                    orientation: orientation
                ) ?? "—"
                Text(L("5h"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(text)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(sessionColor)
                    .zmeterWidgetAccentable()
            }
            if quota.sessionRemainingPercent != nil, quota.weeklyRemainingPercent != nil {
                Text("·")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            if let weekly = quota.weeklyRemainingPercent {
                let text = QuotaOrientationFormatter.percentText(
                    fromRemaining: weekly,
                    orientation: orientation
                ) ?? "—"
                Text("7d")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(text)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(weeklyColor)
                    .zmeterWidgetAccentable()
            }
        }
        .lineLimit(1)
    }
}
