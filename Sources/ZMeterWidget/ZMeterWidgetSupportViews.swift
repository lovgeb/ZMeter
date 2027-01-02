import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

func widgetL(_ english: String, zh chinese: String) -> String {
    prefersChinese ? chinese : english
}

struct ZMeterWidgetStaleBadge: View {
    let snapshot: WidgetSnapshot
    let now: Date
    let isFullColor: Bool
    let colorScheme: ColorScheme

    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.statusColorPreferences) private var statusColorPreferences

    var body: some View {
        let highContrast = statusColorPreferences.effectiveHighContrast(for: colorSchemeContrast)
        let warning = SharedQuotaColors.warning(
            for: colorScheme,
            highContrast: highContrast,
            overrides: statusColorPreferences.overrides
        )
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
        let placeholderStyle: StatusBarProviderStyle = renderingMode.isFullColor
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

            Text(isCompact ? L("Open ZMeter") : L("Open ZMeter to sync quotas"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)

            Text(L("Click to launch and refresh usage."))
                .font(.system(size: 10.5, weight: .regular))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct ZMeterEmptyQuotaStateView: View {
    let placeholderStyle: StatusBarProviderStyle
    let isStale: Bool
    let orientation: StatusBarQuotaOrientation
    let now: Date
    let gaugeScale: CGFloat
    let gaugeFrameSize: CGFloat
    let fontSize: CGFloat

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let isFullColor = renderingMode.isFullColor
        let resolvedStyle = isFullColor ? placeholderStyle : placeholderStyle.desktopMonochromeVariant
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                StatusBarQuotaGauge(
                    mode: StatusBarQuotaMode(
                        items: [],
                        placeholderStyle: resolvedStyle,
                        quotaOrientation: orientation
                    ),
                    isStale: isFullColor ? isStale : false,
                    showsStaleBadge: false,
                    quotaOrientation: orientation,
                    now: now
                )
                .zmeterWidgetAccentable()
                .scaleEffect(gaugeScale)
                .frame(width: gaugeFrameSize, height: gaugeFrameSize)
                Text(L("No active quota providers"))
                    .font(.system(size: fontSize, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }
}

struct ZMeterProviderIdentityView: View {
    let title: String
    let plan: String
    let spacing: CGFloat
    let providerFontSize: CGFloat
    let planFontSize: CGFloat
    let minWidth: CGFloat

    var body: some View {
        let displayPlan = SharedPlanFormatter.compactLabel(plan)
        VStack(alignment: .leading, spacing: spacing) {
            Text(title)
                .font(.system(size: providerFontSize, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            if !displayPlan.isEmpty {
                Text(displayPlan)
                    .font(.system(size: planFontSize, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(minWidth: minWidth, alignment: .leading)
    }
}

struct ZMeterWidgetSingleProviderGauge: View {
    let item: StatusBarQuotaItem
    let isStale: Bool
    let orientation: StatusBarQuotaOrientation
    var paceSchedule: QuotaPaceSchedule = .default
    let now: Date
    var scale: CGFloat = 1
    let frameSize: CGFloat

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let isFullColor = renderingMode.isFullColor
        let singleMode = StatusBarQuotaMode(
            items: [item],
            placeholderStyle: item.style,
            quotaOrientation: orientation,
            paceSchedule: paceSchedule
        ).adaptedForWidgetRendering(isFullColor: isFullColor)

        StatusBarQuotaGauge(
            mode: singleMode,
            isStale: isFullColor ? isStale : false,
            showsStaleBadge: false,
            quotaOrientation: orientation,
            paceSchedule: paceSchedule,
            now: now
        )
        .zmeterWidgetAccentable()
        .scaleEffect(scale)
        .frame(width: frameSize, height: frameSize)
    }
}

struct ZMeterWidgetStateContainer<Content: View>: View {
    let snapshot: WidgetSnapshot
    let now: Date
    let resolution: WidgetProviderResolution
    let hasItems: Bool
    let headerSpacing: CGFloat
    let emptyGaugeScale: CGFloat
    let emptyGaugeFrameSize: CGFloat
    let emptyFontSize: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: headerSpacing) {
            ZMeterWidgetHeaderView(
                snapshot: snapshot,
                now: now
            )

            if let name = resolution.unavailableProviderName, let reason = resolution.unavailableReason {
                ZMeterPinnedUnavailableView(
                    providerName: name,
                    reason: reason,
                    isCompact: false
                )
            } else if !hasItems {
                ZMeterEmptyQuotaStateView(
                    placeholderStyle: snapshot.displaySettings.defaultProviderStyle,
                    isStale: snapshot.isStale(now: now),
                    orientation: snapshot.displaySettings.quotaOrientation,
                    now: now,
                    gaugeScale: emptyGaugeScale,
                    gaugeFrameSize: emptyGaugeFrameSize,
                    fontSize: emptyFontSize
                )
            } else {
                content()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct ZMeterWidgetQuotaSectionHeader: View {
    let orientation: StatusBarQuotaOrientation
    var showsResetColumn: Bool = false
    var horizontalPadding: CGFloat = 2
    var trailingSpacing: CGFloat = 7

    var body: some View {
        let suffix = QuotaOrientationFormatter.suffixLabel(orientation: orientation)
        HStack(spacing: 6) {
            Text(widgetL("Provider", zh: "服务商"))
                .lineLimit(1)
            Spacer(minLength: 6)
            HStack(spacing: trailingSpacing) {
                Text(suffix)
                    .lineLimit(1)
                if showsResetColumn {
                    Text(widgetL("Reset", zh: "重置"))
                        .frame(minWidth: 46, alignment: .trailing)
                        .lineLimit(1)
                }
            }
        }
        .font(.system(size: 9.5, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, horizontalPadding)
    }
}

struct ZMeterWidgetResetStampView: View {
    let resetDate: Date
    let now: Date
    var style: ResetTimeDisplayStyle = .clockTime

    var body: some View {
        Text(WidgetResetFormatter.shortStamp(for: resetDate, now: now, style: style))
            .font(.system(size: 10, weight: .regular).monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(minWidth: 46, alignment: .trailing)
            .lineLimit(1)
            .truncationMode(.tail)
            .fixedSize(horizontal: true, vertical: false)
    }
}

struct ZMeterWidgetCardChromeModifier: ViewModifier {
    let cornerRadius: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    func body(content: Content) -> some View {
        let isFullColor = renderingMode.isFullColor
        let fillOpacity: Double = isFullColor ? (colorScheme == .dark ? 0.06 : 0.038) : 0.10
        let strokeOpacity: Double = isFullColor ? (colorScheme == .dark ? 0.07 : 0.05) : 0.22
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(fillOpacity))
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.primary.opacity(strokeOpacity), lineWidth: 0.65)
            }
    }
}

extension WidgetRenderingMode {
    var isFullColor: Bool {
        self == .fullColor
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
            items: items.map {
                StatusBarQuotaItem(
                    quota: $0.quota,
                    style: $0.style.desktopMonochromeVariant,
                    limitingWindow: $0.limitingWindow
                )
            },
            placeholderStyle: placeholderStyle.desktopMonochromeVariant,
            quotaOrientation: quotaOrientation,
            paceSchedule: paceSchedule,
            limitingSelection: limitingSelection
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

    func zmeterWidgetCardChrome(cornerRadius: CGFloat) -> some View {
        modifier(ZMeterWidgetCardChromeModifier(cornerRadius: cornerRadius))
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
