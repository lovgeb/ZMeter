import SwiftUI
import ZMeterCore
import ZMeterShared

extension DashboardView {
    var resolvedAllOverviewQuotas: [ProviderQuota] {
        let settings = store.quotaSettings
        let source = overrideQuotas ?? store.quotas
        return settings.resolvedAllOverviewQuotas(
            from: source,
            context: store.quotaDefaultContext
        )
    }

    @ViewBuilder
    var allProvidersOverviewSection: some View {
        let overviewQuotas = resolvedAllOverviewQuotas
        let settings = store.quotaSettings
        let now = Date()
        let restingCount = overviewQuotas.filter {
            QuotaDisplaySettings.isProviderResting($0, settings: settings)
        }.count
        let activeCount = max(0, overviewQuotas.count - restingCount)

        VStack(alignment: .leading, spacing: 8) {
            overviewHeaderStrip(
                activeCount: activeCount,
                restingCount: restingCount,
                settings: settings
            )
            if overviewQuotas.isEmpty {
                Text(L("No active quota providers"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2)
            } else if settings.popoverOverviewStyle == .rings {
                overviewRingsGrid(
                    quotas: overviewQuotas,
                    settings: settings,
                    now: now
                )
            } else {
                overviewBarsList(
                    quotas: overviewQuotas,
                    settings: settings,
                    now: now
                )
            }
        }
        .cardSurface(.quiet, verticalPadding: 10)
        .padding(.horizontal, ZMetrics.contentPadding)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private func overviewHeaderStrip(
        activeCount: Int,
        restingCount: Int,
        settings: QuotaDisplaySettings
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(L("All Providers"))
                    .font(ZType.rowTitleBold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(Self.overviewCountSubtitle(activeCount: activeCount, restingCount: restingCount))
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            CapsuleSegmentedPicker(
                options: PopoverQuotaOverviewStyle.allCases,
                title: { $0.displayTitle() },
                selection: Binding(
                    get: { store.quotaSettings.popoverOverviewStyle },
                    set: { store.setPopoverOverviewStyle($0) }
                )
            )
            overviewSortToggleButton(sortMode: settings.providerSortMode)
        }
    }

    private func overviewSortToggleButton(sortMode: QuotaProviderSortMode) -> some View {
        let isNextReset = sortMode == .nextReset
        return Button {
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                store.toggleProviderSortMode()
            }
        } label: {
            HStack(alignment: .center, spacing: 3.5) {
                Image(systemName: "clock")
                    .font(.system(size: 9.5, weight: .semibold))
                Text(sortMode.displayTitle())
                    .font(ZType.microMedium)
                    .lineLimit(1)
            }
            .foregroundStyle(isNextReset ? Color.accentColor : .secondary)
        }
        .buttonStyle(
            HoverPillButtonStyle(
                horizontalPadding: 7,
                verticalPadding: 3,
                cornerRadius: 7,
                baseOpacity: isNextReset ? 0.12 : 0.06
            )
        )
        .help(L("Sort providers by next reset"))
        .accessibilityLabel(L("Sort providers by next reset"))
    }

    private func overviewBarsList(
        quotas: [ProviderQuota],
        settings: QuotaDisplaySettings,
        now: Date
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(quotas.enumerated()), id: \.element.id) { index, quota in
                if index > 0 {
                    CardHairline()
                }
                overviewBarRow(quota: quota, allQuotas: quotas, settings: settings, now: now)
            }
        }
    }

    @ViewBuilder
    private func overviewBarRow(
        quota: ProviderQuota,
        allQuotas: [ProviderQuota],
        settings: QuotaDisplaySettings,
        now: Date
    ) -> some View {
        let isResting = QuotaDisplaySettings.isProviderResting(quota, settings: settings)
        let isDimmed = isResting && !state.isRestingOverridden(for: quota.accountKey)
        let title = quota.displayTitle(in: allQuotas, hidePersonalInfo: settings.hidePersonalInfo)
        let visibleMetrics = settings.visibleMetrics(for: quota)

        if isDimmed {
            overviewRestingRow(
                title: title,
                quota: quota,
                visibleMetrics: visibleMetrics,
                settings: settings,
                now: now
            )
        } else {
            let items = overviewMetricItems(for: quota, settings: settings, now: now)
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(ZType.captionMedium)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if isResting {
                        restingBadgePill
                    }
                }
                .frame(width: 68, alignment: .leading)

                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        overviewMetricBarLine(
                            item: item,
                            orientation: settings.quotaOrientation,
                            now: now
                        )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func overviewMetricBarLine(
        item: QuotaRowMetricItem,
        orientation: StatusBarQuotaOrientation,
        now: Date
    ) -> some View {
        let healthColor = quotaHealthColor(percent: item.percent, pace: item.pace)
        if let pct = item.percent {
            let displayed = QuotaOrientationFormatter.roundedPercent(
                fromRemaining: pct,
                orientation: orientation
            ) ?? 0
            let countdown = item.resetsAt.flatMap { date in
                date > now ? Fmt.resetCountdown(until: date, now: now) : nil
            }
            HStack(alignment: .center, spacing: 6) {
                Text(Self.compactMetricLabel(item.label))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: 26, alignment: .leading)
                quotaPaceBar(
                    percent: pct,
                    orientation: orientation,
                    pace: item.pace,
                    healthColor: healthColor
                )
                HStack(alignment: .center, spacing: 4) {
                    Text("\(displayed)%")
                        .font(ZType.microSemibold.monospacedDigit())
                        .foregroundStyle(healthColor)
                        .lineLimit(1)
                    if let countdown {
                        Text(countdown)
                            .font(ZType.micro.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(minWidth: 74, alignment: .trailing)
            }
        } else {
            HStack(alignment: .center, spacing: 6) {
                Text(item.label)
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(item.value)
                    .font(ZType.microSemibold.monospacedDigit())
                    .foregroundStyle(Color.primary.opacity(0.88))
                    .lineLimit(1)
            }
        }
    }

    private func overviewRestingRow(
        title: String,
        quota: ProviderQuota,
        visibleMetrics: [QuotaMetricItem],
        settings: QuotaDisplaySettings,
        now: Date
    ) -> some View {
        let subtitle = Self.restingSubtitle(
            quota: quota,
            visibleMetrics: visibleMetrics,
            settings: settings,
            now: now
        )
        return HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .center, spacing: 6) {
                    Text(title)
                        .font(ZType.captionMedium)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    restingBadgePill
                }
                Text(subtitle)
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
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
        .opacity(0.68)
    }

    var restingBadgePill: some View {
        Text(L("RESTING"))
            .font(.system(size: 9, weight: .semibold))
            .tracking(0.5)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06),
                in: Capsule()
            )
            .overlay {
                Capsule().strokeBorder(
                    Color.primary.opacity(colorScheme == .dark ? 0.20 : 0.14),
                    lineWidth: 0.5
                )
            }
    }

    func allOverviewToggleButton() -> some View {
        let enabled = store.quotaSettings.popoverOverviewEnabled
        return Button {
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                store.togglePopoverOverview()
            }
        } label: {
            Text(L("All"))
                .font(ZType.microSemibold)
                .foregroundStyle(enabled ? Color.accentColor : .secondary)
        }
        .buttonStyle(
            HoverPillButtonStyle(
                horizontalPadding: 7,
                verticalPadding: 4,
                cornerRadius: 7,
                baseOpacity: enabled ? 0.14 : 0.06
            )
        )
        .help(L("All-Providers overview (0)"))
        .accessibilityLabel(L("All-Providers overview"))
    }

    private func overviewMetricItems(
        for quota: ProviderQuota,
        settings: QuotaDisplaySettings,
        now: Date
    ) -> [QuotaRowMetricItem] {
        settings.visibleMetrics(for: quota).compactMap { metric in
            Self.quotaRowMetricItem(
                for: metric,
                orientation: settings.quotaOrientation,
                paceSchedule: settings.paceSchedule,
                spendOverageLabel: quota.spendOverage?.label,
                now: now
            )
        }
    }

    static func overviewCountSubtitle(
        activeCount: Int,
        restingCount: Int,
        chinese: Bool = prefersChinese
    ) -> String {
        let activePart = chinese ? "\(activeCount) 活跃" : "\(activeCount) active"
        guard restingCount > 0 else { return activePart }
        let restingPart = chinese ? "\(restingCount) 休眠" : "\(restingCount) resting"
        return "\(activePart) · \(restingPart)"
    }

    static func restingSubtitle(
        quota: ProviderQuota,
        visibleMetrics: [QuotaMetricItem],
        settings: QuotaDisplaySettings,
        now: Date,
        chinese: Bool = prefersChinese
    ) -> String {
        let zeroText = QuotaOrientationFormatter.labeledPercent(
            fromRemaining: 0,
            orientation: settings.quotaOrientation,
            chinese: chinese
        ) ?? (chinese ? "剩余 0%" : "0% remaining")
        guard let nextReset = QuotaDisplaySettings.earliestUpcomingResetDate(
            for: quota,
            visibleMetrics: visibleMetrics,
            now: now
        ) else { return zeroText }
        let resetText = SharedDateFormatter.resetsLabel(
            for: nextReset,
            style: settings.resetTimeDisplayStyle,
            now: now,
            detailed: false,
            capitalized: true,
            chinese: chinese
        )
        guard let resetText else { return zeroText }
        return "\(zeroText) · \(resetText)"
    }

    static func compactMetricLabel(_ label: String) -> String {
        let lower = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "weekly" || lower == "7-day" || lower == "7 day" {
            return "7d"
        }
        if lower == "session" || lower == "5-hour" || lower == "5 hour" {
            return "5h"
        }
        return label
    }
}
