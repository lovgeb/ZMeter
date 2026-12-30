import Foundation
import ZMeterCore

#if canImport(SwiftUI)
    import SwiftUI

    public extension StatusBarQuotaGauge {
        /// Compact single-provider gauge sized to fit one row of a two-line stacked menu bar item.
        static let stackedRowHeight: CGFloat = 9.5

        @ViewBuilder
        func stackedRowGauge(for item: StatusBarQuotaItem) -> some View {
            if item.style.ringStyle != nil {
                singleGauge(quota: item.quota, style: item.style, compact: true, showMonogram: true)
                    .scaleEffect(Self.stackedRowHeight / 16.0)
                    .frame(width: Self.stackedRowHeight, height: Self.stackedRowHeight)
            } else {
                let scale = Self.stackedRowHeight / QuotaBars.barHeight
                let rawWidth = QuotaBarPair.monogramWidth + QuotaBarPair.monogramSpacing
                    + (QuotaBars.barWidth * 2) + 1.5
                singleGauge(quota: item.quota, style: item.style, compact: true, showMonogram: true)
                    .scaleEffect(scale)
                    .frame(width: ceil(rawWidth * scale), height: Self.stackedRowHeight)
            }
        }

        func stackedGaugeContent(items: [StatusBarQuotaItem]) -> some View {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(items) { item in
                    stackedRowGauge(for: item)
                }
            }
        }

        func horizontalGaugeContent(items: [StatusBarQuotaItem]) -> some View {
            HStack(alignment: .center, spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        Spacer()
                            .frame(width: Self.interItemSpacing(from: items[index - 1].style, to: item.style))
                    }
                    singleGauge(quota: item.quota, style: item.style, compact: true, showMonogram: true)
                }
            }
        }
    }
#endif
