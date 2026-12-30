import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

struct ZMeterSpendBudgetWidgetEntryView: View {
    let entry: ZMeterWidgetEntry

    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if let snapshot = entry.snapshot {
                ZMeterSpendBudgetWidgetView(
                    snapshot: snapshot,
                    now: entry.date,
                    isMedium: family == .systemMedium
                )
            } else {
                ZMeterEmptyWidgetView(isCompact: family == .systemSmall)
            }
        }
        .widgetURL(WidgetDeepLink.dashboardURL)
        .zmeterWidgetBackground()
    }
}

struct ZMeterSpendBudgetWidgetView: View {
    let snapshot: WidgetSnapshot
    let now: Date
    let isMedium: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        if isMedium {
            mediumContent
        } else {
            smallContent
        }
    }

    private var smallContent: some View {
        let summary = snapshot.spendBudget
        let dailyEval = summary?.dailyEvaluation
        let monthlyEval = summary?.monthlyEvaluation
        let dailySpent = summary?.dailySpentUSD ?? 0
        let monthlySpent = summary?.monthlySpentUSD ?? 0

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(widgetL("Spend Budget", zh: "费用预算"))
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(formatUSD(dailySpent))
                    .font(.system(size: 26, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(capSubtitle(evaluation: dailyEval, periodLabel: L("today")))
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let dailyEval {
                        Text("\(dailyEval.percentUsed)%")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(severityColor(dailyEval.severity))
                            .zmeterWidgetAccentable()
                    }
                }

                if let dailyEval {
                    ZMeterWidgetQuotaProgressBar(
                        fraction: dailyEval.clampedProgress,
                        fillColor: severityColor(dailyEval.severity),
                        height: 5.5
                    )
                }
            }

            Spacer(minLength: 2)

            monthlySubCard(monthlySpent: monthlySpent, monthlyEval: monthlyEval)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var mediumContent: some View {
        let summary = snapshot.spendBudget
        let dailySpent = summary?.dailySpentUSD ?? 0
        let monthlySpent = summary?.monthlySpentUSD ?? 0

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(widgetL("Spend Budget", zh: "费用预算"))
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if snapshot.isStale(now: now) {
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

            HStack(spacing: 10) {
                periodBudgetCard(
                    title: L("Today"),
                    spentUSD: dailySpent,
                    evaluation: summary?.dailyEvaluation,
                    periodSuffix: L("today")
                )
                periodBudgetCard(
                    title: widgetL("Month", zh: "本月"),
                    spentUSD: monthlySpent,
                    evaluation: summary?.monthlyEvaluation,
                    periodSuffix: widgetL("mo", zh: "月")
                )
            }
            .frame(maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func monthlySubCard(
        monthlySpent: Double,
        monthlyEval: WidgetSpendBudgetEvaluation?
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(formatUSD(monthlySpent))
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let pace = monthlyEval?.pace {
                    Text(paceLabel(pace))
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(paceColor(pace))
                        .zmeterWidgetAccentable()
                        .lineLimit(1)
                }
            }
            Text(capSubtitle(evaluation: monthlyEval, periodLabel: widgetL("mo", zh: "月")))
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .zmeterWidgetCardChrome(cornerRadius: 11)
    }

    private func periodBudgetCard(
        title: String,
        spentUSD: Double,
        evaluation: WidgetSpendBudgetEvaluation?,
        periodSuffix: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if let pace = evaluation?.pace {
                    Text(paceLabel(pace))
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(paceColor(pace))
                        .zmeterWidgetAccentable()
                        .lineLimit(1)
                }
            }

            Text(formatUSD(spentUSD))
                .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(capSubtitle(evaluation: evaluation, periodLabel: periodSuffix))
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let evaluation {
                    Text("\(evaluation.percentUsed)%")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(severityColor(evaluation.severity))
                        .zmeterWidgetAccentable()
                }
            }

            Spacer(minLength: 0)

            if let evaluation {
                ZMeterWidgetQuotaProgressBar(
                    fraction: evaluation.clampedProgress,
                    fillColor: severityColor(evaluation.severity),
                    height: 6
                )
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .zmeterWidgetCardChrome(cornerRadius: 12)
    }

    private func capSubtitle(evaluation: WidgetSpendBudgetEvaluation?, periodLabel: String) -> String {
        guard let evaluation else {
            return widgetL("No cap set", zh: "未设上限")
        }
        return "/ \(formatUSD(evaluation.capUSD)) \(periodLabel)"
    }

    private func formatUSD(_ value: Double) -> String {
        let safe = value.isFinite ? max(0, value) : 0
        return String(format: "$%.2f", safe)
    }

    private func severityColor(_ severity: SpendBudgetSeverity) -> Color {
        guard renderingMode.isFullColor else { return .primary }
        switch severity {
        case .normal:
            return SharedQuotaColors.positive(for: colorScheme)
        case .warning:
            return SharedQuotaColors.warning(for: colorScheme)
        case .overage:
            return SharedQuotaColors.critical(for: colorScheme)
        }
    }

    private func paceLabel(_ pace: SpendBudgetPace) -> String {
        switch pace {
        case .onPace:
            widgetL("On pace", zh: "进度正常")
        case .aheadOfPace:
            widgetL("Ahead", zh: "偏快")
        case .overBudget:
            widgetL("Over", zh: "超额")
        }
    }

    private func paceColor(_ pace: SpendBudgetPace) -> Color {
        guard renderingMode.isFullColor else { return .primary }
        switch pace {
        case .onPace:
            return SharedQuotaColors.positive(for: colorScheme)
        case .aheadOfPace:
            return SharedQuotaColors.warning(for: colorScheme)
        case .overBudget:
            return SharedQuotaColors.critical(for: colorScheme)
        }
    }
}
