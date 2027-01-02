import SwiftUI
import ZMeterCore

/// Card-level spend budget progress bar rendered inside `SubscriptionSectionView`
/// whenever a daily or monthly USD spend cap is configured for the active period.
struct CardSpendBudgetProgressView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.statusColorPreferences) private var statusColorPreferences
    let evaluation: SpendBudgetEvaluation
    var currencyContext: CurrencyDisplayContext = .usdFallback

    private var titleText: String {
        switch evaluation.period {
        case .day: L("Daily budget")
        case .month: L("Monthly budget")
        }
    }

    private var statusColor: Color {
        switch evaluation.severity {
        case .normal:
            .secondary
        case .warning:
            ZColor.warning(
                for: colorScheme,
                contrast: colorSchemeContrast,
                preferences: statusColorPreferences
            )
        case .overage:
            ZColor.critical(
                for: colorScheme,
                contrast: colorSchemeContrast,
                preferences: statusColorPreferences
            )
        }
    }

    var body: some View {
        let spentText = Fmt.currency(
            evaluation.spentUSD,
            currency: currencyContext.currency,
            exchangeRates: currencyContext.exchangeRates
        )
        let capText = SpendBudgetFormatter.cap(evaluation.capUSD, currencyContext: currencyContext)
        let summaryText = SpendBudgetFormatter.statusSummary(
            for: evaluation,
            currencyContext: currencyContext,
            chinese: prefersChinese
        )

        VStack(alignment: .leading, spacing: 4) {
            Text(titleText)
                .font(ZType.rowTitleBold)
                .foregroundStyle(.primary)
                .lineLimit(1)

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(spentText) / \(capText)")
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(summaryText)
                    .font(ZType.microMedium.monospacedDigit())
                    .foregroundStyle(statusColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }

            budgetBarTrack(height: 6)

            if evaluation.hasPartialCostCoverage {
                Text(L("Partial API pricing · USD estimates only"))
                    .font(ZType.micro)
                    .foregroundStyle(Color.secondary.opacity(0.8))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .padding(.top, 2)
        .accessibilityElement(children: .combine)
    }

    private func budgetBarTrack(height: CGFloat) -> some View {
        GeometryReader { geo in
            let fillWidth = evaluation.clampedProgress > 0
                ? max(4, geo.size.width * CGFloat(evaluation.clampedProgress))
                : 0
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08))
                if fillWidth > 0 {
                    fillCapsule
                        .frame(width: fillWidth)
                }
            }
        }
        .frame(height: height)
    }

    @ViewBuilder
    private var fillCapsule: some View {
        switch evaluation.severity {
        case .normal:
            Capsule()
                .fill(
                    LinearGradient(
                        colors: [
                            Color.accentColor,
                            ZColor.positive(
                                for: colorScheme,
                                contrast: colorSchemeContrast,
                                preferences: statusColorPreferences
                            )
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
        case .warning:
            Capsule().fill(
                ZColor.warning(
                    for: colorScheme,
                    contrast: colorSchemeContrast,
                    preferences: statusColorPreferences
                )
            )
        case .overage:
            Capsule().fill(
                ZColor.critical(
                    for: colorScheme,
                    contrast: colorSchemeContrast,
                    preferences: statusColorPreferences
                )
            )
        }
    }
}

/// Slim inline per-agent monthly spend budget progress sub-bar for agent rows in `SubscriptionSectionView`.
struct AgentSpendBudgetSubbarView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.statusColorPreferences) private var statusColorPreferences
    let evaluation: SpendBudgetEvaluation
    var currencyContext: CurrencyDisplayContext = .usdFallback

    private var accentColor: Color {
        switch evaluation.severity {
        case .normal:
            ZColor.positive(
                for: colorScheme,
                contrast: colorSchemeContrast,
                preferences: statusColorPreferences
            )
        case .warning:
            ZColor.warning(
                for: colorScheme,
                contrast: colorSchemeContrast,
                preferences: statusColorPreferences
            )
        case .overage:
            ZColor.critical(
                for: colorScheme,
                contrast: colorSchemeContrast,
                preferences: statusColorPreferences
            )
        }
    }

    var body: some View {
        let badgeText = SpendBudgetFormatter.agentCapBadgeText(
            for: evaluation,
            currencyContext: currencyContext,
            chinese: prefersChinese
        )
        let spentFormatted = Fmt.currency(
            evaluation.spentUSD,
            currency: currencyContext.currency,
            exchangeRates: currencyContext.exchangeRates
        )
        let capFormatted = SpendBudgetFormatter.cap(evaluation.capUSD, currencyContext: currencyContext)
        let spentText = "\(spentFormatted) / \(capFormatted)"

        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(spentText)
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(badgeText)
                    .font(ZType.microMedium.monospacedDigit())
                    .foregroundStyle(accentColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }

            GeometryReader { geo in
                let fillWidth = evaluation.clampedProgress > 0
                    ? max(4, geo.size.width * CGFloat(evaluation.clampedProgress))
                    : 0
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08))
                    if fillWidth > 0 {
                        Capsule()
                            .fill(accentColor)
                            .frame(width: fillWidth)
                    }
                }
            }
            .frame(height: 4)
        }
        .padding(.leading, 26)
        .padding(.top, 3)
        .accessibilityElement(children: .combine)
    }
}

/// Compact row for an agent that has a configured monthly spend cap without a fixed recurring subscription.
struct StandaloneCappedAgentRowView: View {
    @Environment(\.colorScheme) private var colorScheme
    let agentID: String
    let usage: SubscriptionSourceUsage
    let evaluation: SpendBudgetEvaluation
    var currencyContext: CurrencyDisplayContext = .usdFallback

    var body: some View {
        let spentFormatted = Fmt.currency(
            evaluation.spentUSD,
            currency: currencyContext.currency,
            exchangeRates: currencyContext.exchangeRates
        )
        let tokenLabel = usage.bucket.tokens > 0
            ? "\(Fmt.tokens(usage.bucket.tokens)) \(L("tok")) · \(L("Est. API")) \(spentFormatted)"
            : "\(L("Est. API")) \(spentFormatted)"

        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                AgentIconView(
                    clientID: agentID,
                    size: 18,
                    ringColor: Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.14)
                )
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(AgentStyle.displayName(for: agentID))
                        .font(ZType.rowTitleBold)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(tokenLabel)
                        .font(ZType.micro.monospacedDigit())
                        .foregroundStyle(.secondary.opacity(0.88))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(SpendBudgetFormatter.cap(evaluation.capUSD, currencyContext: currencyContext))
                    .font(ZType.rowMetric)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            AgentSpendBudgetSubbarView(evaluation: evaluation, currencyContext: currencyContext)
        }
        .hoverRowHighlight()
    }
}

private struct StandaloneCappedAgentItem: Identifiable {
    let id: String
    let usage: SubscriptionSourceUsage
    let evaluation: SpendBudgetEvaluation
}

extension SubscriptionSectionView {
    @ViewBuilder
    func periodBudgetSection(_ evaluation: SpendBudgetEvaluation?) -> some View {
        if let evaluation {
            CardSpendBudgetProgressView(
                evaluation: evaluation,
                currencyContext: store.currencyDisplayContext
            )
        }
    }

    @ViewBuilder
    func standaloneCappedAgentsList(excluding activeKeys: [String]) -> some View {
        let excluded = Set(activeKeys.map { SubscriptionAttribution.canonicalKey(for: $0) })
        let items: [StandaloneCappedAgentItem] = {
            guard period.period == .month else { return [] }
            return store.quotaSettings.agentMonthlySpendCapsUSD.keys
                .sorted()
                .compactMap { key in
                    guard !excluded.contains(key),
                          let eval = SpendBudgetEvaluator.evaluateAgent(
                              key,
                              in: period,
                              settings: store.quotaSettings
                          ) else { return nil }
                    return StandaloneCappedAgentItem(
                        id: key,
                        usage: period.subscription(for: key),
                        evaluation: eval
                    )
                }
        }()

        if !items.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 || !activeKeys.isEmpty {
                        CardHairline(leadingInset: 26)
                            .padding(.vertical, 6)
                    }
                    StandaloneCappedAgentRowView(
                        agentID: item.id,
                        usage: item.usage,
                        evaluation: item.evaluation,
                        currencyContext: store.currencyDisplayContext
                    )
                }
            }
        }
    }
}
