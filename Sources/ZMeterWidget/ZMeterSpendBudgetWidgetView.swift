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
        .statusColorPreferences(entry.snapshot?.displaySettings.statusColors ?? .default)
        .widgetURL(WidgetDeepLink.dashboardURL)
        .zmeterWidgetBackground()
    }
}

struct ZMeterSpendBudgetWidgetView: View {
    let snapshot: WidgetSnapshot
    let now: Date
    let isMedium: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.statusColorPreferences) private var statusColorPreferences
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        if isMedium {
            mediumContent
        } else {
            smallContent
        }
    }

    private var smallContent: some View {
        let currencyContext = snapshot.resolvedCurrencyDisplayContext
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(widgetL("Spend Budget", zh: "费用预算"))
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if snapshot.isStale(now: now) {
                    ZMeterWidgetStaleBadge(
                        snapshot: snapshot,
                        now: now,
                        isFullColor: renderingMode.isFullColor,
                        colorScheme: colorScheme
                    )
                }
            }

            if let summary = snapshot.spendBudget {
                smallBudgetBody(summary: summary, currencyContext: currencyContext)
            } else {
                emptySpendView(isCompact: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func smallBudgetBody(
        summary: WidgetSpendBudgetSummary,
        currencyContext: CurrencyDisplayContext
    ) -> some View {
        let dailyEval = summary.dailyEvaluation
        let monthlyEval = summary.monthlyEvaluation

        return Group {
            VStack(alignment: .leading, spacing: 4) {
                Text(formatSpend(summary.dailySpentUSD, currencyContext: currencyContext))
                    .font(.system(size: 26, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(
                        capSubtitle(
                            evaluation: dailyEval,
                            periodLabel: L("today"),
                            currencyContext: currencyContext
                        )
                    )
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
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

            monthlySubCard(
                monthlySpent: summary.monthlySpentUSD,
                monthlyEval: monthlyEval,
                currencyContext: currencyContext
            )
        }
    }

    private var mediumContent: some View {
        let currencyContext = snapshot.resolvedCurrencyDisplayContext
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

            if let summary = snapshot.spendBudget {
                HStack(spacing: 10) {
                    periodBudgetCard(
                        title: L("Today"),
                        spentUSD: summary.dailySpentUSD,
                        evaluation: summary.dailyEvaluation,
                        periodSuffix: L("today"),
                        currencyContext: currencyContext
                    )
                    periodBudgetCard(
                        title: widgetL("Month", zh: "本月"),
                        spentUSD: summary.monthlySpentUSD,
                        evaluation: summary.monthlyEvaluation,
                        periodSuffix: widgetL("mo", zh: "月"),
                        currencyContext: currencyContext
                    )
                }
                .frame(maxHeight: .infinity)
            } else {
                emptySpendView(isCompact: false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

extension ZMeterSpendBudgetWidgetView {
    private func emptySpendView(isCompact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Spacer(minLength: 0)
            Text(widgetL("No spend data yet", zh: "暂无费用数据"))
                .font(.system(size: isCompact ? 11.5 : 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Text(
                widgetL(
                    "Open ZMeter to track coding spend or set budget caps.",
                    zh: "打开 ZMeter 以统计编码费用或设置预算上限。"
                )
            )
            .font(.system(size: isCompact ? 10 : 10.5))
            .foregroundStyle(.secondary)
            .lineLimit(3)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func monthlySubCard(
        monthlySpent: Double,
        monthlyEval: WidgetSpendBudgetEvaluation?,
        currencyContext: CurrencyDisplayContext
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(formatSpend(monthlySpent, currencyContext: currencyContext))
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 4)
                if let pace = monthlyEval?.pace {
                    Text(paceLabel(pace))
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(paceColor(pace))
                        .zmeterWidgetAccentable()
                        .lineLimit(1)
                }
            }
            Text(
                capSubtitle(
                    evaluation: monthlyEval,
                    periodLabel: widgetL("mo", zh: "月"),
                    currencyContext: currencyContext
                )
            )
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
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
        periodSuffix: String,
        currencyContext: CurrencyDisplayContext
    ) -> some View {
        let subtitle = capSubtitle(evaluation: evaluation, periodLabel: periodSuffix, currencyContext: currencyContext)
        return VStack(alignment: .leading, spacing: 6) {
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

            Text(formatSpend(spentUSD, currencyContext: currencyContext))
                .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.65)

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(subtitle)
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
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

    private func capSubtitle(
        evaluation: WidgetSpendBudgetEvaluation?,
        periodLabel: String,
        currencyContext: CurrencyDisplayContext
    ) -> String {
        guard let evaluation else {
            return widgetL("No cap set", zh: "未设上限")
        }
        let capText = SpendBudgetFormatter.cap(evaluation.capUSD, currencyContext: currencyContext)
        return "/ \(capText) \(periodLabel)"
    }

    private func formatSpend(_ usdValue: Double, currencyContext: CurrencyDisplayContext) -> String {
        let safe = usdValue.isFinite ? max(0, usdValue) : 0
        return Fmt.currency(
            safe,
            currency: currencyContext.currency,
            exchangeRates: currencyContext.exchangeRates
        )
    }

    private func severityColor(_ severity: SpendBudgetSeverity) -> Color {
        guard renderingMode.isFullColor else { return .primary }
        let highContrast = statusColorPreferences.effectiveHighContrast(for: colorSchemeContrast)
        let overrides = statusColorPreferences.overrides
        switch severity {
        case .normal:
            return SharedQuotaColors.positive(
                for: colorScheme,
                highContrast: highContrast,
                overrides: overrides
            )
        case .warning:
            return SharedQuotaColors.warning(
                for: colorScheme,
                highContrast: highContrast,
                overrides: overrides
            )
        case .overage:
            return SharedQuotaColors.critical(
                for: colorScheme,
                highContrast: highContrast,
                overrides: overrides
            )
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
        let highContrast = statusColorPreferences.effectiveHighContrast(for: colorSchemeContrast)
        let overrides = statusColorPreferences.overrides
        switch pace {
        case .onPace:
            return SharedQuotaColors.positive(
                for: colorScheme,
                highContrast: highContrast,
                overrides: overrides
            )
        case .aheadOfPace:
            return SharedQuotaColors.warning(
                for: colorScheme,
                highContrast: highContrast,
                overrides: overrides
            )
        case .overBudget:
            return SharedQuotaColors.critical(
                for: colorScheme,
                highContrast: highContrast,
                overrides: overrides
            )
        }
    }
}
