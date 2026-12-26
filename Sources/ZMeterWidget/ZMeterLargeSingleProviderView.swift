import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

struct ZMeterLargeSingleProviderView: View {
    let item: StatusBarQuotaItem
    let tokenTotals: WidgetTokenTotals?
    let isStale: Bool
    let orientation: StatusBarQuotaOrientation
    var paceSchedule: QuotaPaceSchedule = .default
    let now: Date

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let quota = item.quota
        let dominantTier = QuotaPaceCalculator.dominantTier(for: quota, now: now, schedule: paceSchedule)
        let sessionPace = QuotaPaceCalculator.evaluateSession(for: quota, now: now, schedule: paceSchedule)
        let weeklyPace = QuotaPaceCalculator.evaluateWeekly(for: quota, now: now, schedule: paceSchedule)

        VStack(alignment: .leading, spacing: 12) {
            heroSection(quota: quota, dominantTier: dominantTier)

            VStack(spacing: 10) {
                if let session = quota.sessionRemainingPercent {
                    quotaWindowCard(
                        title: widgetL("5h Session", zh: "5h 窗口"),
                        remainingPercent: session,
                        resetsAt: quota.sessionResetsAt,
                        pace: sessionPace,
                        isWeekly: false
                    )
                }
                if let weekly = quota.weeklyRemainingPercent {
                    quotaWindowCard(
                        title: widgetL("Weekly", zh: "周配额"),
                        remainingPercent: weekly,
                        resetsAt: quota.weeklyResetsAt,
                        pace: weeklyPace,
                        isWeekly: true
                    )
                }
            }

            Spacer(minLength: 0)

            if let tokenTotals {
                tokenBreakdownStrip(totals: tokenTotals)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func heroSection(quota: ProviderQuota, dominantTier: QuotaPaceTier?) -> some View {
        let isFullColor = renderingMode.isFullColor
        let singleMode = StatusBarQuotaMode(
            items: [item],
            placeholderStyle: item.style,
            quotaOrientation: orientation,
            paceSchedule: paceSchedule
        ).adaptedForWidgetRendering(isFullColor: isFullColor)

        return HStack(alignment: .center, spacing: 12) {
            StatusBarQuotaGauge(
                mode: singleMode,
                isStale: isFullColor ? isStale : false,
                showsStaleBadge: false,
                quotaOrientation: orientation,
                paceSchedule: paceSchedule,
                now: now
            )
            .zmeterWidgetAccentable()
            .scaleEffect(2.8)
            .frame(width: 52, height: 52)

            VStack(alignment: .leading, spacing: 2) {
                Text(quota.provider)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if !quota.plan.isEmpty {
                    Text(quota.plan)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            if let dominantTier {
                paceBadge(for: dominantTier)
            }
        }
        .padding(.vertical, 2)
    }

    private func paceBadge(for tier: QuotaPaceTier) -> some View {
        let isFullColor = renderingMode.isFullColor
        let color = paceColor(for: tier)
        let textColor: Color = isFullColor ? color : .primary
        let fillColor: Color = isFullColor
            ? color.opacity(colorScheme == .dark ? 0.16 : 0.12)
            : Color.primary.opacity(0.14)
        let borderColor: Color = isFullColor
            ? color.opacity(0.28)
            : Color.primary.opacity(0.32)

        return Text(paceLabel(for: tier))
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(textColor)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background { Capsule().fill(fillColor) }
            .overlay { Capsule().stroke(borderColor, lineWidth: 0.75) }
            .zmeterWidgetAccentable()
    }

    private func quotaWindowCard(
        title: String,
        remainingPercent: Double,
        resetsAt: Date?,
        pace: QuotaPaceAssessment?,
        isWeekly: Bool
    ) -> some View {
        let isFullColor = renderingMode.isFullColor
        let fillOpacity: Double = isFullColor ? (colorScheme == .dark ? 0.065 : 0.045) : 0.10
        let strokeOpacity: Double = isFullColor ? (colorScheme == .dark ? 0.08 : 0.06) : 0.24
        let percentText = QuotaOrientationFormatter.labeledPercent(
            fromRemaining: remainingPercent,
            orientation: orientation
        ) ?? "—"
        let fillFraction = QuotaOrientationFormatter.barFillFraction(
            fromRemaining: remainingPercent,
            orientation: orientation
        ) ?? 0
        let barColor = windowBarColor(
            remainingPercent: remainingPercent,
            pace: pace,
            isWeekly: isWeekly
        )

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let resetsAt, resetsAt > now {
                    Text(WidgetResetFormatter.resetsLabel(for: resetsAt, now: now))
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Text(percentText)
                .font(.system(size: 17, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)

            progressBar(fraction: fillFraction, fillColor: barColor)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(fillOpacity))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.primary.opacity(strokeOpacity), lineWidth: 0.75)
        }
    }

    private func progressBar(fraction: Double, fillColor: Color) -> some View {
        let clamped = min(max(fraction, 0), 1)
        let trackOpacity: Double = renderingMode.isFullColor ? (colorScheme == .dark ? 0.10 : 0.08) : 0.18
        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(trackOpacity))
                if clamped > 0 {
                    Capsule()
                        .fill(fillColor)
                        .frame(width: max(6, proxy.size.width * clamped))
                        .zmeterWidgetAccentable()
                }
            }
        }
        .frame(height: 7)
    }

    private func tokenBreakdownStrip(totals: WidgetTokenTotals) -> some View {
        let isFullColor = renderingMode.isFullColor
        let fillOpacity: Double = isFullColor ? (colorScheme == .dark ? 0.065 : 0.045) : 0.10
        let strokeOpacity: Double = isFullColor ? (colorScheme == .dark ? 0.08 : 0.06) : 0.24
        let dividerOpacity: Double = isFullColor ? 0.12 : 0.28

        return HStack(spacing: 0) {
            tokenColumn(
                label: widgetL("Input", zh: "输入"),
                value: SharedTokenFormatter.tokens(totals.todayInputTokens)
            )
            Rectangle()
                .fill(Color.primary.opacity(dividerOpacity))
                .frame(width: 1, height: 14)
            tokenColumn(
                label: widgetL("Output", zh: "输出"),
                value: SharedTokenFormatter.tokens(totals.todayOutputTokens)
            )
            Rectangle()
                .fill(Color.primary.opacity(dividerOpacity))
                .frame(width: 1, height: 14)
            tokenColumn(
                label: widgetL("Cache", zh: "缓存"),
                value: SharedTokenFormatter.tokens(totals.todayCacheTokens)
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(fillOpacity))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(strokeOpacity), lineWidth: 0.75)
        }
    }

    private func tokenColumn(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity)
    }
}

private extension ZMeterLargeSingleProviderView {
    func paceLabel(for tier: QuotaPaceTier) -> String {
        switch tier {
        case .runningHot:
            L("Running hot")
        case .onTrack:
            L("On track")
        case .roomToSpare:
            L("Room to spare")
        }
    }

    func paceColor(for tier: QuotaPaceTier) -> Color {
        switch tier {
        case .runningHot:
            SharedQuotaColors.critical(for: colorScheme)
        case .onTrack, .roomToSpare:
            SharedQuotaColors.positive(for: colorScheme)
        }
    }

    func windowBarColor(
        remainingPercent: Double,
        pace: QuotaPaceAssessment?,
        isWeekly: Bool
    ) -> Color {
        guard renderingMode.isFullColor else { return .primary }
        let tone = QuotaBarPair.fillTone(
            remainingPercent: remainingPercent,
            pace: pace,
            monochrome: false
        )
        switch tone {
        case .primary:
            return .primary
        case .positive:
            return isWeekly
                ? SharedQuotaColors.maintenance(for: colorScheme)
                : SharedQuotaColors.positive(for: colorScheme)
        case .warning:
            return SharedQuotaColors.warning(for: colorScheme)
        case .critical:
            return SharedQuotaColors.critical(for: colorScheme)
        }
    }
}
