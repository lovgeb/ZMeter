import SwiftUI
import ZMeterCore

/// Paired Day 1 to Day N bar chart comparing Range A (baseline) and Range B (target)
/// by estimated cost or total tokens.
struct SessionExplorerCompareChartView: View {
    let result: PeriodComparisonResult
    let metric: ComparisonMetric
    let currencyContext: CurrencyDisplayContext
    let paneBackground: Color
    let paneBorder: Color

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredDayIndex: Int?

    struct ChartScale: Equatable {
        let maxValue: Double
        let yAxisTicks: [Double]
    }

    static func computeScale(
        pairedDays: [ComparisonPairedDay],
        metric: ComparisonMetric
    ) -> ChartScale {
        var peak: Double = 0
        for pair in pairedDays {
            peak = max(
                peak,
                slotValue(pair.slotA, metric: metric),
                slotValue(pair.slotB, metric: metric)
            )
        }
        let top = niceUpperBound(for: peak, metric: metric)
        return ChartScale(
            maxValue: top,
            yAxisTicks: [top, top * 0.75, top * 0.5, top * 0.25, 0]
        )
    }

    static func hoveredPair(
        forDayIndex dayIndex: Int?,
        in pairedDays: [ComparisonPairedDay]
    ) -> ComparisonPairedDay? {
        guard let dayIndex, dayIndex >= 1 else { return nil }
        let arrayIndex = dayIndex - 1
        guard arrayIndex < pairedDays.count else { return nil }
        let candidate = pairedDays[arrayIndex]
        return candidate.dayIndex == dayIndex ? candidate : nil
    }

    var body: some View {
        let scale = Self.computeScale(pairedDays: result.pairedDays, metric: metric)
        VStack(alignment: .leading, spacing: 12) {
            headerRow
            chartPlot(scale: scale)
        }
        .padding(14)
        .background(paneBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(paneBorder, lineWidth: 0.75)
        }
    }

    private var headerRow: some View {
        let dayCount = result.pairedDays.count
        let titleKey = metric == .cost
            ? L("Paired Daily Cost (Day 1 to Day %d)")
            : L("Paired Daily Tokens (Day 1 to Day %d)")
        return HStack(alignment: .center, spacing: 10) {
            Text(String(format: titleKey, dayCount))
                .font(ZType.subStat)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let hoveredDay = Self.hoveredPair(forDayIndex: hoveredDayIndex, in: result.pairedDays) {
                hoverSummary(for: hoveredDay)
            } else {
                legendView
            }
        }
    }

    private var legendView: some View {
        HStack(spacing: 14) {
            legendItem(
                color: ComparePalette.rangeA,
                label: "\(L("Range A")) (\(ComparePalette.formatRange(result.rangeA)))"
            )
            legendItem(
                color: ComparePalette.rangeB,
                label: "\(L("Range B")) (\(ComparePalette.formatRange(result.rangeB)))"
            )
        }
        .font(ZType.captionMedium.monospacedDigit())
        .foregroundStyle(.secondary)
    }

    private func legendItem(color: Color, label: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(color)
                .frame(width: 9, height: 9)
            Text(label)
                .lineLimit(1)
        }
    }

    private func hoverSummary(for pair: ComparisonPairedDay) -> some View {
        let textA = pair.slotA.map { "\(Fmt.shortDay($0.dateKey)): \(formattedValue(value(for: $0)))" }
            ?? L("No day")
        let textB = pair.slotB.map { "\(Fmt.shortDay($0.dateKey)): \(formattedValue(value(for: $0)))" }
            ?? L("No day")
        return HStack(spacing: 8) {
            Text(String(format: L("Day %d"), pair.dayIndex))
                .font(ZType.captionSemibold.monospacedDigit())
                .foregroundStyle(.primary)
            Text("A · \(textA)")
                .font(ZType.captionMedium.monospacedDigit())
                .foregroundStyle(ComparePalette.rangeA)
            Text("B · \(textB)")
                .font(ZType.captionMedium.monospacedDigit())
                .foregroundStyle(ComparePalette.rangeB)
        }
        .lineLimit(1)
    }

    private func chartPlot(scale: ChartScale) -> some View {
        let plotHeight: CGFloat = 186
        let usesHorizontalScroll = result.pairedDays.count > 14

        return HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .trailing, spacing: 0) {
                ForEach(Array(scale.yAxisTicks.enumerated()), id: \.offset) { idx, tick in
                    Text(formattedTick(tick))
                        .font(ZType.microMedium.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if idx < scale.yAxisTicks.count - 1 {
                        Spacer(minLength: 0)
                    }
                }
            }
            .frame(width: 48, height: plotHeight, alignment: .trailing)

            if usesHorizontalScroll {
                ScrollView(.horizontal, showsIndicators: true) {
                    scrollableBarsArea(plotHeight: plotHeight, maxChartValue: scale.maxValue)
                }
            } else {
                barsArea(plotHeight: plotHeight, maxChartValue: scale.maxValue)
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

private extension SessionExplorerCompareChartView {
    func scrollableBarsArea(plotHeight: CGFloat, maxChartValue: Double) -> some View {
        let minSlotWidth: CGFloat = 44
        return LazyHStack(alignment: .top, spacing: 8) {
            ForEach(result.pairedDays) { pair in
                VStack(spacing: 6) {
                    pairedBarColumn(
                        pair: pair,
                        plotHeight: plotHeight,
                        maxChartValue: maxChartValue,
                        barWidth: 12
                    )
                    Text(String(format: L("Day %d"), pair.dayIndex))
                        .font(ZType.microMedium.monospacedDigit())
                        .foregroundStyle(hoveredDayIndex == pair.dayIndex ? .primary : .secondary)
                        .lineLimit(1)
                }
                .frame(minWidth: minSlotWidth)
            }
        }
        .padding(.horizontal, 8)
        .background(alignment: .top) {
            gridLines(height: plotHeight)
                .overlay(alignment: .leading) {
                    Rectangle().fill(paneBorder).frame(width: 1)
                }
                .overlay(alignment: .bottom) {
                    Rectangle().fill(paneBorder).frame(height: 1)
                }
        }
    }

    func barsArea(plotHeight: CGFloat, maxChartValue: Double) -> some View {
        VStack(spacing: 6) {
            ZStack(alignment: .bottom) {
                gridLines(height: plotHeight)
                HStack(alignment: .bottom, spacing: 8) {
                    ForEach(result.pairedDays) { pair in
                        pairedBarColumn(
                            pair: pair,
                            plotHeight: plotHeight,
                            maxChartValue: maxChartValue,
                            barWidth: 18
                        )
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: plotHeight, alignment: .bottom)
            }
            .overlay(alignment: .leading) {
                Rectangle().fill(paneBorder).frame(width: 1)
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(paneBorder).frame(height: 1)
            }

            HStack(spacing: 8) {
                ForEach(result.pairedDays) { pair in
                    Text(String(format: L("Day %d"), pair.dayIndex))
                        .font(ZType.microMedium.monospacedDigit())
                        .foregroundStyle(hoveredDayIndex == pair.dayIndex ? .primary : .secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 8)
        }
    }

    func gridLines(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(0 ..< 4, id: \.self) { _ in
                Rectangle()
                    .fill(paneBorder.opacity(0.55))
                    .frame(height: 0.5)
                Spacer(minLength: 0)
            }
            Color.clear.frame(height: 1)
        }
        .frame(height: height)
        .allowsHitTesting(false)
    }

    struct BarLayout {
        let width: CGFloat
        let plotHeight: CGFloat
        let maxChartValue: Double
    }

    func pairedBarColumn(
        pair: ComparisonPairedDay,
        plotHeight: CGFloat,
        maxChartValue: Double,
        barWidth: CGFloat
    ) -> some View {
        let isHovered = hoveredDayIndex == pair.dayIndex
        let layout = BarLayout(width: barWidth, plotHeight: plotHeight, maxChartValue: maxChartValue)
        return HStack(alignment: .bottom, spacing: 4) {
            barSlot(
                slot: pair.slotA,
                color: ComparePalette.rangeA,
                layout: layout,
                isHovered: isHovered
            )
            barSlot(
                slot: pair.slotB,
                color: ComparePalette.rangeB,
                layout: layout,
                isHovered: isHovered
            )
        }
        .frame(height: plotHeight, alignment: .bottom)
        .contentShape(Rectangle())
        .onHover { inside in
            hoveredDayIndex = inside ? pair.dayIndex : (hoveredDayIndex == pair.dayIndex ? nil : hoveredDayIndex)
        }
    }

    @ViewBuilder
    func barSlot(
        slot: ComparisonDaySlot?,
        color: Color,
        layout: BarLayout,
        isHovered: Bool
    ) -> some View {
        if let slot {
            let numeric = value(for: slot)
            let ratio = layout.maxChartValue > 0 ? min(1, max(0, numeric / layout.maxChartValue)) : 0
            let barHeight = numeric > 0 ? max(3, CGFloat(ratio) * (layout.plotHeight - 6)) : 2
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(numeric > 0 ? color.opacity(isHovered ? 1.0 : 0.88) : paneBorder.opacity(0.45))
                .frame(width: layout.width, height: barHeight)
        } else {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(
                    paneBorder.opacity(colorScheme == .dark ? 0.65 : 0.55),
                    style: StrokeStyle(lineWidth: 1, dash: [3, 2])
                )
                .frame(width: layout.width, height: 10)
                .help(L("No day in shorter range"))
        }
    }

    static func slotValue(_ slot: ComparisonDaySlot?, metric: ComparisonMetric) -> Double {
        guard let slot else { return 0 }
        return switch metric {
        case .cost:
            slot.costUSD
        case .tokens:
            Double(slot.tokens)
        }
    }

    func value(for slot: ComparisonDaySlot?) -> Double {
        Self.slotValue(slot, metric: metric)
    }

    func formattedValue(_ numeric: Double) -> String {
        switch metric {
        case .cost:
            ComparePalette.formatCost(numeric, context: currencyContext)
        case .tokens:
            Fmt.tokens(SafeNumerics.safeSaturatingRoundedInt(numeric) ?? 0)
        }
    }

    func formattedTick(_ numeric: Double) -> String {
        switch metric {
        case .cost:
            Fmt.currencyCompact(
                numeric,
                currency: currencyContext.currency,
                exchangeRates: currencyContext.exchangeRates
            )
        case .tokens:
            Fmt.tokens(SafeNumerics.safeSaturatingRoundedInt(numeric) ?? 0)
        }
    }

    static func niceUpperBound(for rawMax: Double, metric: ComparisonMetric) -> Double {
        guard rawMax.isFinite, rawMax > 0 else {
            return metric == .cost ? 4.0 : 4000.0
        }
        let exponent = floor(log10(rawMax))
        let base = pow(10.0, exponent)
        let fraction = rawMax / base
        let niceFraction = if fraction <= 1.0 {
            1.0
        } else if fraction <= 2.0 {
            2.0
        } else if fraction <= 4.0 {
            4.0
        } else if fraction <= 5.0 {
            5.0
        } else {
            10.0
        }
        return niceFraction * base
    }
}
