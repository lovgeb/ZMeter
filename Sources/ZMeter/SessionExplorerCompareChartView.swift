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

    private var maxChartValue: Double {
        var peak: Double = 0
        for pair in result.pairedDays {
            peak = max(peak, value(for: pair.slotA), value(for: pair.slotB))
        }
        return niceUpperBound(for: peak)
    }

    private var yAxisTicks: [Double] {
        let top = maxChartValue
        return [top, top * 0.75, top * 0.5, top * 0.25, 0]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow
            chartPlot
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
            if let hoveredDay = hoveredDayIndex.flatMap({ idx in
                result.pairedDays.first { $0.dayIndex == idx }
            }) {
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

    private var chartPlot: some View {
        let plotHeight: CGFloat = 186
        let usesHorizontalScroll = result.pairedDays.count > 14

        return HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .trailing, spacing: 0) {
                ForEach(Array(yAxisTicks.enumerated()), id: \.offset) { idx, tick in
                    Text(formattedTick(tick))
                        .font(ZType.microMedium.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if idx < yAxisTicks.count - 1 {
                        Spacer(minLength: 0)
                    }
                }
            }
            .frame(width: 48, height: plotHeight, alignment: .trailing)

            if usesHorizontalScroll {
                ScrollView(.horizontal, showsIndicators: true) {
                    barsArea(plotHeight: plotHeight, minSlotWidth: 44)
                }
            } else {
                barsArea(plotHeight: plotHeight, minSlotWidth: nil)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func barsArea(plotHeight: CGFloat, minSlotWidth: CGFloat?) -> some View {
        VStack(spacing: 6) {
            ZStack(alignment: .bottom) {
                gridLines(height: plotHeight)
                HStack(alignment: .bottom, spacing: 8) {
                    ForEach(result.pairedDays) { pair in
                        pairedBarColumn(pair: pair, plotHeight: plotHeight)
                            .frame(minWidth: minSlotWidth, maxWidth: minSlotWidth == nil ? .infinity : nil)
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
                        .frame(minWidth: minSlotWidth, maxWidth: minSlotWidth == nil ? .infinity : nil)
                }
            }
            .padding(.horizontal, 8)
        }
    }

    private func gridLines(height: CGFloat) -> some View {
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

    private func pairedBarColumn(pair: ComparisonPairedDay, plotHeight: CGFloat) -> some View {
        let barWidth: CGFloat = result.pairedDays.count > 14 ? 12 : 18
        let isHovered = hoveredDayIndex == pair.dayIndex
        return HStack(alignment: .bottom, spacing: 4) {
            barSlot(
                slot: pair.slotA,
                color: ComparePalette.rangeA,
                barWidth: barWidth,
                plotHeight: plotHeight,
                isHovered: isHovered
            )
            barSlot(
                slot: pair.slotB,
                color: ComparePalette.rangeB,
                barWidth: barWidth,
                plotHeight: plotHeight,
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
    private func barSlot(
        slot: ComparisonDaySlot?,
        color: Color,
        barWidth: CGFloat,
        plotHeight: CGFloat,
        isHovered: Bool
    ) -> some View {
        if let slot {
            let numeric = value(for: slot)
            let ratio = maxChartValue > 0 ? min(1, max(0, numeric / maxChartValue)) : 0
            let barHeight = numeric > 0 ? max(3, CGFloat(ratio) * (plotHeight - 6)) : 2
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(numeric > 0 ? color.opacity(isHovered ? 1.0 : 0.88) : paneBorder.opacity(0.45))
                .frame(width: barWidth, height: barHeight)
        } else {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(
                    paneBorder.opacity(colorScheme == .dark ? 0.65 : 0.55),
                    style: StrokeStyle(lineWidth: 1, dash: [3, 2])
                )
                .frame(width: barWidth, height: 10)
                .help(L("No day in shorter range"))
        }
    }
}

private extension SessionExplorerCompareChartView {
    func value(for slot: ComparisonDaySlot?) -> Double {
        guard let slot else { return 0 }
        return switch metric {
        case .cost:
            slot.costUSD
        case .tokens:
            Double(slot.tokens)
        }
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

    func niceUpperBound(for rawMax: Double) -> Double {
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
