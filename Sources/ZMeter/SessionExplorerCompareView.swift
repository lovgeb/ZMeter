import SwiftUI
import ZMeterCore

/// Full Compare workspace rendered inside the detached Session Explorer window.
struct SessionExplorerCompareView: View {
    let result: PeriodComparisonResult
    let metric: ComparisonMetric
    @Binding var selectedDayIndex: Int?
    let currencyContext: CurrencyDisplayContext
    var hidePersonalInfo: Bool = false
    let paneBackground: Color
    let paneBorder: Color
    let onSelectModel: (String) -> Void
    let onSelectProject: (String, String) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            summaryStrip(result: result)
            CardHairline()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if result.hasDurationMismatch || result.hasDateOverlap {
                        noticeBanner(result: result)
                    }
                    SessionExplorerCompareChartView(
                        result: result,
                        metric: metric,
                        selectedDayIndex: $selectedDayIndex,
                        currencyContext: currencyContext,
                        paneBackground: paneBackground,
                        paneBorder: paneBorder
                    )
                    SessionExplorerCompareMoversView(
                        modelMovers: result.topModelMovers,
                        projectMovers: result.topProjectMovers,
                        metric: metric,
                        currencyContext: currencyContext,
                        hidePersonalInfo: hidePersonalInfo,
                        paneBackground: paneBackground,
                        paneBorder: paneBorder,
                        onSelectModel: onSelectModel,
                        onSelectProject: onSelectProject
                    )
                }
                .padding(14)
            }
            CardHairline()
            keyboardHintFooter
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func summaryStrip(result: PeriodComparisonResult) -> some View {
        let perDayDelta = metric == .cost ? result.costPerDayDelta : result.tokensPerDayDelta
        let per100Delta = metric == .cost
            ? result.costPer100MessagesDelta
            : result.tokensPer100MessagesDelta

        return HStack(spacing: 0) {
            summaryCell(
                title: L("Total Cost"),
                primaryValue: ComparePalette.formatCost(result.totalCostDelta.valueB, context: currencyContext),
                baselineValue: ComparePalette.formatCost(result.totalCostDelta.valueA, context: currencyContext),
                delta: result.totalCostDelta.delta,
                percent: result.totalCostDelta.deltaPercent
            )
            verticalHairline
            summaryCell(
                title: L("Total Tokens"),
                primaryValue: Fmt.tokens(result.metricsB.totalTokens),
                baselineValue: Fmt.tokens(result.metricsA.totalTokens),
                delta: result.totalTokensDelta.delta,
                percent: result.totalTokensDelta.deltaPercent
            )
            verticalHairline
            summaryCell(
                title: L("Per Calendar Day"),
                primaryValue: formattedRatePerDay(perDayDelta.valueB),
                baselineValue: formattedRatePerDay(perDayDelta.valueA),
                delta: perDayDelta.delta,
                percent: perDayDelta.deltaPercent
            )
            verticalHairline
            summaryCell(
                title: L("Per 100 Messages"),
                primaryValue: formattedRatePer100(per100Delta?.valueB, hasMessages: result.metricsB.messageCount > 0),
                baselineValue: formattedRatePer100(per100Delta?.valueA, hasMessages: result.metricsA.messageCount > 0),
                delta: per100Delta?.delta ?? 0,
                percent: per100Delta?.deltaPercent ?? .notApplicable
            )
        }
        .background(
            colorScheme == .dark
                ? Color(red: 0.055, green: 0.058, blue: 0.068)
                : Color(nsColor: .controlBackgroundColor).opacity(0.75)
        )
    }

    private func summaryCell(
        title: String,
        primaryValue: String,
        baselineValue: String,
        delta: Double,
        percent: ComparisonDeltaPercent
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(ZType.captionMedium)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(primaryValue)
                        .font(ZType.subStat)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(L("vs")) \(baselineValue)")
                        .font(ZType.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Text(percent.formatted())
                .font(ZType.microSemibold.monospacedDigit())
                .foregroundStyle(
                    ComparePalette.badgeForeground(delta: delta, percent: percent, colorScheme: colorScheme)
                )
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    ComparePalette.badgeBackground(delta: delta, percent: percent, colorScheme: colorScheme),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityDescriptor(
            AccessibilityDescriptors.compareSummaryCell(
                title: title,
                primaryValue: primaryValue,
                baselineValue: baselineValue,
                deltaPercentText: percent.formatted()
            )
        )
    }

    private var keyboardHintFooter: some View {
        HStack(spacing: 14) {
            keyboardHintItem(keycap: "←→", label: L("Inspect day"))
            keyboardHintItem(keycap: "Tab", label: L("Move focus"))
            keyboardHintItem(keycap: "Esc", label: L("Clear selection or return to Sessions"))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(
            colorScheme == .dark ? Color.black.opacity(0.18) : Color.black.opacity(0.025)
        )
    }

    private func keyboardHintItem(keycap: String, label: String) -> some View {
        HStack(spacing: 5) {
            Text(keycap)
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(
                    colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(paneBorder, lineWidth: 0.5)
                }
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var verticalHairline: some View {
        Rectangle()
            .fill(paneBorder)
            .frame(width: 0.75)
    }

    private func noticeBanner(result: PeriodComparisonResult) -> some View {
        let warningColor = ZColor.warning(for: colorScheme)
        return HStack(alignment: .center, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(warningColor)
            Text(noticeMessage(for: result))
                .font(ZType.captionMedium)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            warningColor.opacity(colorScheme == .dark ? 0.14 : 0.10),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(warningColor.opacity(0.32), lineWidth: 0.6)
        }
    }

    private func noticeMessage(for result: PeriodComparisonResult) -> String {
        var parts: [String] = []
        if result.hasDurationMismatch {
            let daysA = result.metricsA.calendarDays
            let daysB = result.metricsB.calendarDays
            let format = L(
                "Range A (%d days) and Range B (%d days) differ in length — per-day rates are normalized."
            )
            parts.append(String(format: format, daysA, daysB))
        }
        if result.hasDateOverlap {
            parts.append(
                String(
                    format: L("Ranges overlap on %d shared day(s)."),
                    result.overlapDayCount
                )
            )
        }
        return parts.joined(separator: " ")
    }

    private func formattedRatePerDay(_ value: Double) -> String {
        let suffix = L("/day")
        switch metric {
        case .cost:
            return "\(ComparePalette.formatCost(value, context: currencyContext))\(suffix)"
        case .tokens:
            return "\(Fmt.tokens(SafeNumerics.safeSaturatingRoundedInt(value) ?? 0))\(suffix)"
        }
    }

    private func formattedRatePer100(_ value: Double?, hasMessages: Bool) -> String {
        guard hasMessages, let value else { return L("N/A") }
        switch metric {
        case .cost:
            return ComparePalette.formatCost(value, context: currencyContext)
        case .tokens:
            return Fmt.tokens(SafeNumerics.safeSaturatingRoundedInt(value) ?? 0)
        }
    }
}
