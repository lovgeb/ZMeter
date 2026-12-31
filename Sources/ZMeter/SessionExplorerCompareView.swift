import SwiftUI
import ZMeterCore

/// Full Compare workspace rendered inside the detached Session Explorer window.
struct SessionExplorerCompareView: View {
    @ObservedObject var state: SessionExplorerWindowState
    let snapshot: UsageSnapshot?
    let currencyContext: CurrencyDisplayContext
    let paneBackground: Color
    let paneBorder: Color

    @Environment(\.colorScheme) private var colorScheme

    private var comparison: PeriodComparisonResult {
        let calendar = snapshot?.calendar ?? .current
        return PeriodComparisonEngine.compare(
            dailyContributions: snapshot?.dailyContributions ?? [],
            projectUsage: snapshot?.projectUsage,
            rangeA: state.compareRangeA,
            rangeB: state.compareRangeB,
            calendar: calendar
        )
    }

    var body: some View {
        let result = comparison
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
                        metric: state.compareMetric,
                        currencyContext: currencyContext,
                        paneBackground: paneBackground,
                        paneBorder: paneBorder
                    )
                    SessionExplorerCompareMoversView(
                        modelMovers: result.topModelMovers,
                        projectMovers: result.topProjectMovers,
                        metric: state.compareMetric,
                        currencyContext: currencyContext,
                        paneBackground: paneBackground,
                        paneBorder: paneBorder,
                        onSelectModel: { model in
                            state.drillDownFromModelMover(model)
                        },
                        onSelectProject: { projectKey, projectName in
                            state.drillDownFromProjectMover(projectKey: projectKey, projectName: projectName)
                        }
                    )
                }
                .padding(14)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func summaryStrip(result: PeriodComparisonResult) -> some View {
        let perDayDelta = state.compareMetric == .cost ? result.costPerDayDelta : result.tokensPerDayDelta
        let per100Delta = state.compareMetric == .cost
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
        switch state.compareMetric {
        case .cost:
            return "\(ComparePalette.formatCost(value, context: currencyContext))\(suffix)"
        case .tokens:
            return "\(Fmt.tokens(SafeNumerics.safeSaturatingRoundedInt(value) ?? 0))\(suffix)"
        }
    }

    private func formattedRatePer100(_ value: Double?, hasMessages: Bool) -> String {
        guard hasMessages, let value else { return L("N/A") }
        switch state.compareMetric {
        case .cost:
            return ComparePalette.formatCost(value, context: currencyContext)
        case .tokens:
            return Fmt.tokens(SafeNumerics.safeSaturatingRoundedInt(value) ?? 0)
        }
    }
}
