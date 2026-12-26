import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

func widgetL(_ english: String, zh chinese: String) -> String {
    prefersChinese ? chinese : english
}

struct ZMeterPinnedUnavailableView: View {
    let providerName: String
    let reason: WidgetPinnedUnavailableReason
    let isCompact: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var symbolName: String {
        switch reason {
        case .hidden:
            "eye.slash"
        case .absent:
            "exclamationmark.circle"
        }
    }

    private var reasonTitle: String {
        switch reason {
        case .hidden:
            widgetL("Hidden in settings", zh: "已在设置中隐藏")
        case .absent:
            widgetL("Not in latest sync", zh: "暂未同步到数据")
        }
    }

    private var compactHint: String {
        switch reason {
        case .hidden:
            widgetL("Tap to open ZMeter", zh: "点击打开 ZMeter")
        case .absent:
            widgetL("Refresh or open ZMeter", zh: "刷新或打开 ZMeter")
        }
    }

    private var expandedHint: String {
        switch reason {
        case .hidden:
            widgetL("Open ZMeter to restore or edit widget.", zh: "打开 ZMeter 恢复显示或编辑小组件。")
        case .absent:
            widgetL("Refresh or open ZMeter to sync.", zh: "点击刷新或打开 ZMeter 同步数据。")
        }
    }

    var body: some View {
        if isCompact {
            compactBody
        } else {
            expandedBody
        }
    }

    private var compactBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Text(providerName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                ZMeterWidgetRefreshButton()
            }

            Spacer(minLength: 0)

            HStack(alignment: .center, spacing: 8) {
                statusIcon(diameter: 24, symbolSize: 11)
                Text(reasonTitle)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
            }

            Spacer(minLength: 0)

            Text(compactHint)
                .font(.system(size: 10, weight: .regular))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var expandedBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            HStack(alignment: .center, spacing: 12) {
                statusIcon(diameter: 32, symbolSize: 14)
                VStack(alignment: .leading, spacing: 3) {
                    Text(providerName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(reasonTitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(expandedHint)
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .zmeterWidgetCardChrome(cornerRadius: 12)
            Spacer(minLength: 0)
        }
    }

    private func statusIcon(diameter: CGFloat, symbolSize: CGFloat) -> some View {
        let isFullColor = renderingMode.isFullColor
        let accent = SharedQuotaColors.warning(for: colorScheme)
        let iconColor: Color = isFullColor ? accent : .primary
        let bgColor: Color = isFullColor
            ? accent.opacity(colorScheme == .dark ? 0.16 : 0.12)
            : Color.primary.opacity(0.14)
        let borderColor: Color = isFullColor
            ? accent.opacity(0.30)
            : Color.primary.opacity(0.32)
        return Image(systemName: symbolName)
            .font(.system(size: symbolSize, weight: .semibold))
            .foregroundStyle(iconColor)
            .frame(width: diameter, height: diameter)
            .background { Circle().fill(bgColor) }
            .overlay { Circle().stroke(borderColor, lineWidth: 0.75) }
            .zmeterWidgetAccentable()
    }
}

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
        VStack(alignment: .leading, spacing: spacing) {
            Text(title)
                .font(.system(size: providerFontSize, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            if !plan.isEmpty {
                Text(plan)
                    .font(.system(size: planFontSize, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(minWidth: minWidth, alignment: .leading)
    }
}

struct ZMeterWidgetCardChromeModifier: ViewModifier {
    let cornerRadius: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    func body(content: Content) -> some View {
        let isFullColor = renderingMode.isFullColor
        let fillOpacity: Double = isFullColor ? (colorScheme == .dark ? 0.06 : 0.04) : 0.10
        let strokeOpacity: Double = isFullColor ? (colorScheme == .dark ? 0.08 : 0.06) : 0.24
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(fillOpacity))
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.primary.opacity(strokeOpacity), lineWidth: 0.75)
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
