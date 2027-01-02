import SwiftUI
import ZMeterCore
import ZMeterShared

extension DashboardView {
    func overviewRingsGrid(
        quotas: [ProviderQuota],
        settings: QuotaDisplaySettings,
        now: Date
    ) -> some View {
        let columns = [
            GridItem(.flexible(), spacing: 8),
            GridItem(.flexible(), spacing: 8)
        ]
        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(quotas) { quota in
                overviewRingCard(quota: quota, allQuotas: quotas, settings: settings, now: now)
            }
        }
    }

    private func overviewRingCard(
        quota: ProviderQuota,
        allQuotas: [ProviderQuota],
        settings: QuotaDisplaySettings,
        now: Date
    ) -> some View {
        let isResting = QuotaDisplaySettings.isProviderResting(quota, settings: settings)
        let isDimmed = isResting && !state.isRestingOverridden(for: quota.accountKey)
        let title = quota.displayTitle(in: allQuotas, hidePersonalInfo: settings.hidePersonalInfo)
        let visibleMetrics = settings.visibleMetrics(for: quota)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        return Group {
            if isDimmed {
                overviewRestingRingCardContent(
                    title: title,
                    quota: quota,
                    visibleMetrics: visibleMetrics,
                    now: now
                )
                .opacity(0.68)
            } else {
                overviewActiveRingCardContent(
                    title: title,
                    quota: quota,
                    visibleMetrics: visibleMetrics,
                    settings: settings,
                    now: now
                )
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.035),
            in: shape
        )
        .overlay {
            shape.strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08),
                lineWidth: 0.5
            )
        }
    }

    private func overviewActiveRingCardContent(
        title: String,
        quota: ProviderQuota,
        visibleMetrics: [QuotaMetricItem],
        settings: QuotaDisplaySettings,
        now: Date
    ) -> some View {
        let ringStyle = settings.resolvedStyle(forProvider: quota.accountKey).ringStyle ?? settings.ringStyle
        let tightestPercent = visibleMetrics.compactMap(\.remainingPercent).filter(\.isFinite).min()
        let percentText = QuotaOrientationFormatter.roundedPercent(
            fromRemaining: tightestPercent,
            orientation: settings.quotaOrientation
        ).map { "\($0)%" } ?? visibleMetrics.first?.remainingLabel ?? "—"
        let countdown = QuotaDisplaySettings.earliestUpcomingResetDate(
            for: quota,
            visibleMetrics: visibleMetrics,
            now: now
        ).flatMap { Fmt.resetCountdown(until: $0, now: now) }
        let healthColor = quotaHealthColor(percent: tightestPercent)

        return HStack(alignment: .center, spacing: 8) {
            QuotaRings(
                session: quota.sessionRemainingPercent,
                weekly: quota.weeklyRemainingPercent,
                ringStyle: ringStyle,
                compact: true,
                quotaOrientation: settings.quotaOrientation,
                sessionResetsAt: quota.sessionResetsAt,
                sessionWindowDuration: quota.sessionWindowDuration,
                weeklyResetsAt: quota.weeklyResetsAt,
                weeklyWindowDuration: quota.weeklyWindowDuration,
                now: now,
                paceSchedule: settings.paceSchedule
            )
            .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(ZType.captionMedium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                HStack(alignment: .center, spacing: 4) {
                    Text(percentText)
                        .font(ZType.microSemibold.monospacedDigit())
                        .foregroundStyle(tightestPercent != nil ? healthColor : .secondary)
                        .lineLimit(1)
                    if let countdown {
                        Text("· \(countdown)")
                            .font(ZType.micro.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    private func overviewRestingRingCardContent(
        title: String,
        quota: ProviderQuota,
        visibleMetrics: [QuotaMetricItem],
        now: Date
    ) -> some View {
        let countdown = QuotaDisplaySettings.earliestUpcomingResetDate(
            for: quota,
            visibleMetrics: visibleMetrics,
            now: now
        ).flatMap { Fmt.resetCountdown(until: $0, now: now) }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 5) {
                Text(title)
                    .font(ZType.captionMedium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                restingBadgePill
            }
            HStack(alignment: .center, spacing: 4) {
                Text(countdown ?? "0%")
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Button {
                    withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                        state.setRestingOverride(true, for: quota.accountKey)
                    }
                } label: {
                    Text(L("Show anyway"))
                        .font(ZType.microMedium)
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
