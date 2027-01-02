import Foundation
import ZMeterCore

extension SessionExplorerCompareChartView {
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
