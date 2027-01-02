import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

struct ZMeterPinnedUnavailableView: View {
    let providerName: String
    let reason: WidgetPinnedUnavailableReason
    let isCompact: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.statusColorPreferences) private var statusColorPreferences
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
            widgetL("Click to open ZMeter", zh: "点击打开 ZMeter")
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
        let highContrast = statusColorPreferences.effectiveHighContrast(for: colorSchemeContrast)
        let accent = SharedQuotaColors.warning(
            for: colorScheme,
            highContrast: highContrast,
            overrides: statusColorPreferences.overrides
        )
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
