import SwiftUI
import ZMeterCore
import ZMeterShared

/// Pure localized formatters for the prompt-cache efficiency strip, hover tooltip,
/// and subscription API value savings sub-line.
enum CacheEfficiencyFormatter {
    static func normalizedScopeLabel(_ scopeLabel: String?) -> String? {
        guard let trimmed = scopeLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    static func hitRateLabel(
        _ summary: PromptCacheSummary,
        scopeLabel: String? = nil,
        chinese: Bool = prefersChinese
    ) -> String? {
        guard summary.shouldDisplay, let hitRate = summary.hitRate else { return nil }
        let percent = SharedPercentFormatter.roundedPercent(hitRate * 100.0)
        let base = "\(percent) \(L("cache hit", chinese: chinese))"
        if let scope = normalizedScopeLabel(scopeLabel) {
            return "\(scope) · \(base)"
        }
        return base
    }

    static func savingsLabel(
        _ summary: PromptCacheSummary,
        currencyContext: CurrencyDisplayContext = .usdFallback,
        chinese: Bool = prefersChinese
    ) -> String? {
        guard summary.hasEstimatedSavings else { return nil }
        let formatted = Fmt.currency(
            summary.estimatedSavingsUSD,
            currency: currencyContext.currency,
            exchangeRates: currencyContext.exchangeRates
        )
        let savedPrefix = L("Saved (cost)", chinese: chinese)
        if let pct = summary.savingsPercent {
            let pctText = SharedPercentFormatter.roundedPercent(pct)
            return "\(savedPrefix) \(formatted) (\(pctText))"
        }
        return "\(savedPrefix) \(formatted)"
    }

    static func tokenDetailLabel(
        _ summary: PromptCacheSummary,
        chinese: Bool = prefersChinese
    ) -> String {
        let readPart = "\(Fmt.tokens(summary.cacheRead)) \(L("read", chinese: chinese))"
        guard summary.cacheWrite > 0 else { return readPart }
        let writePart = "\(Fmt.tokens(summary.cacheWrite)) \(L("written", chinese: chinese))"
        return "\(readPart) · \(writePart)"
    }

    static func subscriptionSavingsLine(
        for period: PeriodSnapshot,
        compact: Bool = false,
        currencyContext: CurrencyDisplayContext = .usdFallback,
        chinese: Bool = prefersChinese
    ) -> String? {
        guard period.hasEstimatedCacheSavings,
              let base = savingsLabel(
                  period.cacheSummary,
                  currencyContext: currencyContext,
                  chinese: chinese
              ) else { return nil }
        if compact {
            return base
        }
        if chinese {
            return "\(base)（\(L("from prompt cache", chinese: true))）"
        }
        return "\(base) \(L("from prompt cache", chinese: false))"
    }

    static func partialCoverageNote(
        _ summary: PromptCacheSummary,
        chinese: Bool = prefersChinese
    ) -> String? {
        guard summary.hasPartialCoverage,
              summary.hasEstimatedSavings || summary.unpricedAgentCount > 0 else { return nil }
        let unpriced = summary.unpricedAgentCount
        if unpriced > 0 {
            return chinese
                ? "部分节省估算（\(unpriced) 个本地 Agent 无定价）"
                : "Partial savings estimate (\(unpriced) local \(unpriced == 1 ? "agent" : "agents") unpriced)"
        }
        return L("Partial savings estimate", chinese: chinese)
    }

    static func tooltip(
        _ summary: PromptCacheSummary,
        scopeLabel: String? = nil,
        currencyContext: CurrencyDisplayContext = .usdFallback,
        chinese: Bool = prefersChinese
    ) -> String {
        var lines: [String] = []
        if let hitLabel = hitRateLabel(summary, scopeLabel: scopeLabel, chinese: chinese) {
            if let savings = savingsLabel(
                summary,
                currencyContext: currencyContext,
                chinese: chinese
            ) {
                lines.append("\(hitLabel) · \(savings)")
            } else {
                lines.append(hitLabel)
            }
        }
        let breakdownParts = [
            "\(L("Read", chinese: chinese)) \(Fmt.tokens(summary.cacheRead))",
            "\(L("Written", chinese: chinese)) \(Fmt.tokens(summary.cacheWrite))",
            "\(L("Fresh", chinese: chinese)) \(Fmt.tokens(summary.freshInput))"
        ]
        lines.append(breakdownParts.joined(separator: " · "))
        if let partial = partialCoverageNote(summary, chinese: chinese) {
            lines.append(partial)
        }
        return lines.joined(separator: "\n")
    }
}

/// Compact recessed strip inside `UsageFlowCardView` showing input cache hit rate,
/// estimated prompt-cache USD savings, optional agent scope, and inline partial-coverage note.
struct CacheEfficiencyStripView: View {
    let summary: PromptCacheSummary
    var scopeLabel: String?
    var currencyContext: CurrencyDisplayContext = .usdFallback
    var chinese: Bool = prefersChinese

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let hitLabel = CacheEfficiencyFormatter.hitRateLabel(summary, chinese: chinese) {
            let normalizedScope = CacheEfficiencyFormatter.normalizedScopeLabel(scopeLabel)
            let savingsText = CacheEfficiencyFormatter.savingsLabel(
                summary,
                currencyContext: currencyContext,
                chinese: chinese
            )
            let trailingFallback = CacheEfficiencyFormatter.tokenDetailLabel(summary, chinese: chinese)
            let partialNote = CacheEfficiencyFormatter.partialCoverageNote(summary, chinese: chinese)
            let tooltipText = CacheEfficiencyFormatter.tooltip(
                summary,
                scopeLabel: normalizedScope,
                currencyContext: currencyContext,
                chinese: chinese
            )

            MetricWell(horizontalPadding: 9, verticalPadding: 5, cornerRadius: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .center, spacing: 6) {
                        Circle()
                            .fill(ModelColor.cacheRead)
                            .frame(width: 6, height: 6)
                        if let normalizedScope {
                            HStack(alignment: .center, spacing: 4) {
                                Text(normalizedScope)
                                    .font(ZType.captionSemibold)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Text("·")
                                    .font(ZType.captionSemibold)
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                                Text(hitLabel)
                                    .font(ZType.captionSemibold.monospacedDigit())
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        } else {
                            Text(hitLabel)
                                .font(ZType.captionSemibold.monospacedDigit())
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        Spacer(minLength: 6)
                        if let savingsText {
                            Text(savingsText)
                                .font(ZType.captionSemibold.monospacedDigit())
                                .foregroundStyle(ZColor.positive(for: colorScheme))
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                        } else {
                            Text(trailingFallback)
                                .font(ZType.micro.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if let partialNote {
                        Text(partialNote)
                            .font(ZType.micro)
                            .foregroundStyle(Color.secondary.opacity(0.85))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .help(tooltipText)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(tooltipText.replacingOccurrences(of: "\n", with: ", "))
        }
    }
}

/// Emerald prompt-cache savings sub-line rendered inside `SUBSCRIPTIONS` API value wells
/// when estimated cache savings are positive.
struct CacheSavingsSublineView: View {
    let text: String?
    var minimumScaleFactor: CGFloat = 0.85

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let text {
            Text(text)
                .font(ZType.microMedium.monospacedDigit())
                .foregroundStyle(ZColor.positive(for: colorScheme))
                .lineLimit(1)
                .minimumScaleFactor(minimumScaleFactor)
        }
    }
}
