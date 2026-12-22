import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

struct ZMeterWidgetStaleBadge: View {
    let snapshot: WidgetSnapshot
    let now: Date
    let isFullColor: Bool
    let colorScheme: ColorScheme

    var body: some View {
        let warning = SharedQuotaColors.warning(for: colorScheme)
        let textColor: Color = isFullColor ? warning : .primary
        let fillColor: Color = isFullColor
            ? warning.opacity(colorScheme == .dark ? 0.16 : 0.14)
            : Color.primary.opacity(0.15)
        let borderColor: Color = isFullColor
            ? warning.opacity(0.32)
            : Color.primary.opacity(0.40)

        Text(WidgetFreshnessFormatter.staleBadgeText(for: snapshot, now: now))
            .font(.system(size: 9.5, weight: .medium, design: .rounded).monospacedDigit())
            .foregroundStyle(textColor)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background { Capsule().fill(fillColor) }
            .overlay { Capsule().stroke(borderColor, lineWidth: 0.75) }
            .zmeterWidgetAccentable()
            .accessibilityLabel(WidgetFreshnessFormatter.staleAccessibilityLabel(for: snapshot, now: now))
    }
}

struct ZMeterEmptyWidgetView: View {
    let isCompact: Bool

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let placeholderStyle: StatusBarProviderStyle = renderingMode == .fullColor
            ? .rainbowRings
            : .monochromeRings
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                StatusBarQuotaGauge(
                    mode: StatusBarQuotaMode(items: [], placeholderStyle: placeholderStyle),
                    isStale: false,
                    showsStaleBadge: false
                )
                .zmeterWidgetAccentable()
                .frame(width: 20, height: 20)
                Text("ZMeter")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
            }

            Spacer(minLength: 0)

            Text(isCompact ? "Open ZMeter" : "Open ZMeter to sync quotas")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)

            Text("Tap to launch and refresh usage.")
                .font(.system(size: 10.5, weight: .regular))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

extension StatusBarProviderStyle {
    var desktopMonochromeVariant: StatusBarProviderStyle {
        quotaStyle == .rings ? .monochromeRings : .monochromeBars
    }
}

extension StatusBarQuotaMode {
    func adaptedForWidgetRendering(isFullColor: Bool) -> StatusBarQuotaMode {
        guard !isFullColor else { return self }
        return StatusBarQuotaMode(
            items: items.map { StatusBarQuotaItem(quota: $0.quota, style: $0.style.desktopMonochromeVariant) },
            placeholderStyle: placeholderStyle.desktopMonochromeVariant,
            quotaOrientation: quotaOrientation
        )
    }
}

extension View {
    @ViewBuilder
    func zmeterWidgetBackground() -> some View {
        if #available(macOS 14.0, *) {
            containerBackground(.fill.tertiary, for: .widget)
        } else {
            padding(12)
                .background(.regularMaterial)
        }
    }

    @ViewBuilder
    func zmeterWidgetAccentable(_ isAccented: Bool = true) -> some View {
        if #available(macOS 14.0, *) {
            widgetAccentable(isAccented)
        } else {
            self
        }
    }
}

#if DEBUG
    struct ZMeterWidgetViews_Previews: PreviewProvider {
        private static let previewNow = Date(timeIntervalSince1970: 1_760_000_000)
        private static let staleSnapshot = WidgetSnapshot.placeholder(
            now: previewNow.addingTimeInterval(-45 * 60)
        )

        static var previews: some View {
            Group {
                ZMeterSmallWidgetView(snapshot: staleSnapshot, now: previewNow)
                    .frame(width: 170, height: 170)
                    .padding(12)
                    .environment(\.widgetRenderingMode, .fullColor)
                    .previewDisplayName("Small — Full Color (Stale)")

                ZMeterMediumWidgetView(snapshot: staleSnapshot, now: previewNow)
                    .frame(width: 360, height: 170)
                    .padding(12)
                    .environment(\.widgetRenderingMode, .fullColor)
                    .previewDisplayName("Medium — Full Color (Stale)")

                ZMeterSmallWidgetView(snapshot: staleSnapshot, now: previewNow)
                    .frame(width: 170, height: 170)
                    .padding(12)
                    .environment(\.widgetRenderingMode, .accented)
                    .previewDisplayName("Small — Accented")

                ZMeterMediumWidgetView(snapshot: staleSnapshot, now: previewNow)
                    .frame(width: 360, height: 170)
                    .padding(12)
                    .environment(\.widgetRenderingMode, .accented)
                    .previewDisplayName("Medium — Accented")

                ZMeterMediumWidgetView(snapshot: staleSnapshot, now: previewNow)
                    .frame(width: 360, height: 170)
                    .padding(12)
                    .environment(\.widgetRenderingMode, .vibrant)
                    .previewDisplayName("Medium — Vibrant")
            }
        }
    }
#endif
