import SwiftUI
import ZMeterCore

/// Paired Day 1 to Day N bar chart comparing Range A (baseline) and Range B (target)
/// by estimated cost or total tokens.
struct SessionExplorerCompareChartView: View {
    let result: PeriodComparisonResult
    let metric: ComparisonMetric
    @Binding var selectedDayIndex: Int?
    let currencyContext: CurrencyDisplayContext
    let paneBackground: Color
    let paneBorder: Color

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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

    static func activePair(
        hoveredDayIndex: Int?,
        selectedDayIndex: Int?,
        in pairedDays: [ComparisonPairedDay]
    ) -> ComparisonPairedDay? {
        if let hovered = hoveredPair(forDayIndex: hoveredDayIndex, in: pairedDays) {
            return hovered
        }
        return hoveredPair(forDayIndex: selectedDayIndex, in: pairedDays)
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
            if let activeDay = Self.activePair(
                hoveredDayIndex: hoveredDayIndex,
                selectedDayIndex: selectedDayIndex,
                in: result.pairedDays
            ) {
                daySummary(for: activeDay)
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

    private func daySummary(for pair: ComparisonPairedDay) -> some View {
        let textA = pair.slotA.map { "\(Fmt.shortDay($0.dateKey)): \(formattedValue(value(for: $0)))" }
            ?? L("No day")
        let textB = pair.slotB.map { "\(Fmt.shortDay($0.dateKey)): \(formattedValue(value(for: $0)))" }
            ?? L("No day")
        let pillShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(spacing: 8) {
            Text(String(format: L("Day %d"), pair.dayIndex))
                .font(ZType.captionSemibold.monospacedDigit())
                .foregroundStyle(.primary)
            Rectangle()
                .fill(paneBorder)
                .frame(width: 1, height: 11)
            Text("A · \(textA)")
                .font(ZType.captionMedium.monospacedDigit())
                .foregroundStyle(ComparePalette.rangeA)
            Text("B · \(textB)")
                .font(ZType.captionMedium.monospacedDigit())
                .foregroundStyle(ComparePalette.rangeB)
        }
        .lineLimit(1)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.035),
            in: pillShape
        )
        .overlay {
            pillShape.strokeBorder(paneBorder, lineWidth: 0.6)
        }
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
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: true) {
                        scrollableBarsArea(plotHeight: plotHeight, maxChartValue: scale.maxValue)
                    }
                    .onChange(of: selectedDayIndex) { targetDay in
                        guard let targetDay else { return }
                        if ZMotion.shouldReduce(reduceMotion) {
                            proxy.scrollTo(targetDay, anchor: .center)
                        } else {
                            withAnimation(.easeInOut(duration: 0.14)) {
                                proxy.scrollTo(targetDay, anchor: .center)
                            }
                        }
                    }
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
        let minSlotWidth: CGFloat = 48
        return LazyHStack(alignment: .top, spacing: 8) {
            ForEach(result.pairedDays) { pair in
                dayColumnButton(
                    pair: pair,
                    plotHeight: plotHeight,
                    maxChartValue: maxChartValue,
                    barWidth: 12
                )
                .frame(minWidth: minSlotWidth)
                .id(pair.dayIndex)
            }
        }
        .padding(.horizontal, 8)
        .background(alignment: .top) {
            axisBackdrop(plotHeight: plotHeight)
        }
    }

    func barsArea(plotHeight: CGFloat, maxChartValue: Double) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(result.pairedDays) { pair in
                dayColumnButton(
                    pair: pair,
                    plotHeight: plotHeight,
                    maxChartValue: maxChartValue,
                    barWidth: 18
                )
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 8)
        .background(alignment: .top) {
            axisBackdrop(plotHeight: plotHeight)
        }
    }

    func axisBackdrop(plotHeight: CGFloat) -> some View {
        gridLines(height: plotHeight)
            .overlay(alignment: .leading) {
                Rectangle().fill(paneBorder).frame(width: 1)
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(paneBorder).frame(height: 1)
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

    func dayColumnButton(
        pair: ComparisonPairedDay,
        plotHeight: CGFloat,
        maxChartValue: Double,
        barWidth: CGFloat
    ) -> some View {
        let isHovered = hoveredDayIndex == pair.dayIndex
        let isSelected = selectedDayIndex == pair.dayIndex
        let isEmphasized = isHovered || isSelected
        let selectionShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let descriptor = AccessibilityDescriptors.comparePairedDay(
            AccessibilityDescriptors.ComparePairedDayInput(
                dayIndex: pair.dayIndex,
                rangeADateText: pair.slotA.map { Fmt.shortDay($0.dateKey) },
                rangeAValueText: pair.slotA.map { formattedValue(value(for: $0)) },
                rangeBDateText: pair.slotB.map { Fmt.shortDay($0.dateKey) },
                rangeBValueText: pair.slotB.map { formattedValue(value(for: $0)) },
                isSelected: isSelected
            )
        )
        return Button {
            selectedDayIndex = isSelected ? nil : pair.dayIndex
        } label: {
            VStack(spacing: 6) {
                pairedBarColumn(
                    pair: pair,
                    plotHeight: plotHeight,
                    maxChartValue: maxChartValue,
                    barWidth: barWidth,
                    isEmphasized: isEmphasized
                )
                Text(String(format: L("Day %d"), pair.dayIndex))
                    .font(isSelected ? ZType.microSemibold.monospacedDigit() : ZType.microMedium.monospacedDigit())
                    .foregroundStyle(
                        isSelected ? ComparePalette.rangeA : (isHovered ? Color.primary : Color.secondary)
                    )
                    .lineLimit(1)
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity)
            .background(
                columnBackground(isSelected: isSelected, isHovered: isHovered),
                in: selectionShape
            )
            .overlay {
                selectionShape.strokeBorder(
                    isSelected ? ComparePalette.rangeA : Color.clear,
                    lineWidth: 1.5
                )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hoveredDayIndex = inside ? pair.dayIndex : (hoveredDayIndex == pair.dayIndex ? nil : hoveredDayIndex)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityDescriptor(descriptor)
        .accessibilityAddTraits(.isButton)
        .accessibleSelectablePill(isSelected: isSelected)
    }

    func columnBackground(isSelected: Bool, isHovered: Bool) -> Color {
        if isSelected {
            return ComparePalette.rangeA.opacity(colorScheme == .dark ? 0.16 : 0.10)
        }
        if isHovered {
            return colorScheme == .dark ? Color.white.opacity(0.04) : Color.black.opacity(0.03)
        }
        return .clear
    }

    func pairedBarColumn(
        pair: ComparisonPairedDay,
        plotHeight: CGFloat,
        maxChartValue: Double,
        barWidth: CGFloat,
        isEmphasized: Bool
    ) -> some View {
        let layout = BarLayout(width: barWidth, plotHeight: plotHeight, maxChartValue: maxChartValue)
        return HStack(alignment: .bottom, spacing: 4) {
            barSlot(
                slot: pair.slotA,
                color: ComparePalette.rangeA,
                layout: layout,
                isEmphasized: isEmphasized
            )
            barSlot(
                slot: pair.slotB,
                color: ComparePalette.rangeB,
                layout: layout,
                isEmphasized: isEmphasized
            )
        }
        .frame(height: plotHeight, alignment: .bottom)
    }

    @ViewBuilder
    func barSlot(
        slot: ComparisonDaySlot?,
        color: Color,
        layout: BarLayout,
        isEmphasized: Bool
    ) -> some View {
        if let slot {
            let numeric = value(for: slot)
            let ratio = layout.maxChartValue > 0 ? min(1, max(0, numeric / layout.maxChartValue)) : 0
            let barHeight = numeric > 0 ? max(3, CGFloat(ratio) * (layout.plotHeight - 6)) : 2
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(numeric > 0 ? color.opacity(isEmphasized ? 1.0 : 0.88) : paneBorder.opacity(0.45))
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
}
