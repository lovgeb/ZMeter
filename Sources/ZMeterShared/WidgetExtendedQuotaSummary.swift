import Foundation
import ZMeterCore

/// Compact footer summary for medium and large desktop widgets showing the tightest
/// model-scoped limit and/or active credit or overage spend balance.
public struct WidgetExtendedQuotaSummary: Equatable, Sendable {
    public enum ValueTone: Equatable, Sendable {
        case neutral
        case warning
        case critical
    }

    public let leadingLabel: String?
    public let leadingValue: String?
    public let leadingTone: ValueTone
    public let trailingLabel: String?
    public let trailingValue: String?
    public let trailingIsMonospace: Bool

    public var hasLeading: Bool {
        leadingLabel != nil && leadingValue != nil
    }

    public var hasTrailing: Bool {
        trailingLabel != nil && trailingValue != nil
    }

    public var isEmpty: Bool {
        !hasLeading && !hasTrailing
    }

    public static func build(
        from quota: ProviderQuota,
        orientation: StatusBarQuotaOrientation,
        chinese: Bool = prefersChinese
    ) -> WidgetExtendedQuotaSummary? {
        let tightestModel = resolveTightestModelQuota(from: quota)
        let leadingLabel = tightestModel?.label
        let leadingValue = tightestModel.flatMap {
            QuotaOrientationFormatter.percentText(
                fromRemaining: $0.remainingPercent,
                orientation: orientation
            )
        }
        let leadingTone: ValueTone = if let remaining = tightestModel?.remainingPercent {
            if remaining < 15 {
                .critical
            } else if remaining < 45 {
                .warning
            } else {
                .neutral
            }
        } else {
            .neutral
        }

        let trailing = resolveTrailingBalance(from: quota, chinese: chinese)
        let summary = WidgetExtendedQuotaSummary(
            leadingLabel: leadingLabel,
            leadingValue: leadingValue,
            leadingTone: leadingTone,
            trailingLabel: trailing?.label,
            trailingValue: trailing?.value,
            trailingIsMonospace: trailing?.isMonospace ?? false
        )
        return summary.isEmpty ? nil : summary
    }

    private static func resolveTightestModelQuota(from quota: ProviderQuota) -> ProviderModelQuota? {
        if let models = quota.modelQuotas, !models.isEmpty {
            return models.min { lhs, rhs in
                lhs.remainingPercent < rhs.remainingPercent
            }
        }
        let fallbackCandidates: [ProviderModelQuota] = quota.metrics.compactMap { metric in
            if QuotaHistoryWindow.from(metricLabel: metric.label) != nil || metric.remainingLabel != nil {
                return nil
            }
            guard let pct = metric.remainingPercent.flatMap(SafeNumerics.clampedPercent) else {
                return nil
            }
            return ProviderModelQuota(
                label: metric.label,
                remainingPercent: pct,
                resetsAt: metric.resetsAt,
                windowDuration: metric.windowDuration
            )
        }
        return fallbackCandidates.min { lhs, rhs in
            lhs.remainingPercent < rhs.remainingPercent
        }
    }

    private struct TrailingBalance {
        let label: String
        let value: String
        let isMonospace: Bool
    }

    private static func resolveTrailingBalance(
        from quota: ProviderQuota,
        chinese: Bool
    ) -> TrailingBalance? {
        if let creditBalance = quota.creditBalance {
            let label = creditBalance.label.caseInsensitiveCompare("Credits") == .orderedSame
                ? L("Credits", chinese: chinese)
                : creditBalance.label
            let value = creditBalance.formattedBalance(includeRemainingSuffix: false, chinese: chinese)
            return TrailingBalance(label: label, value: value, isMonospace: !creditBalance.isUnlimited)
        }
        if let spendOverage = quota.spendOverage {
            let label = spendOverage.label.caseInsensitiveCompare("Extra Usage") == .orderedSame
                ? L("Extra", chinese: chinese)
                : spendOverage.label
            let value = spendOverage.formattedSummary(compact: true)
            return TrailingBalance(label: label, value: value, isMonospace: true)
        }
        if let fallback = quota.metrics.first(where: { metric in
            QuotaHistoryWindow.from(metricLabel: metric.label) == nil
                && (metric.remainingLabel?.isEmpty == false)
        }), let value = fallback.remainingLabel {
            return TrailingBalance(label: fallback.label, value: value, isMonospace: true)
        }
        return nil
    }
}
