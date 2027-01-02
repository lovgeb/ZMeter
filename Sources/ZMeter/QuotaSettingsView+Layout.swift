import SwiftUI
import ZMeterCore
import ZMeterShared

extension QuotaSettingsView {
    func menuBarLayoutSection(settings: QuotaDisplaySettings, shownCount: Int) -> some View {
        let resolution = settings.statusBarLayoutMode.resolve(
            shownCount: shownCount,
            sourceMode: settings.statusBarSourceMode,
            readoutLayout: settings.effectiveReadoutLayout
        )
        return VStack(alignment: .leading, spacing: 6) {
            Text(L("Layout"))
                .font(ZType.rowTitle)
                .foregroundStyle(.primary)
            CapsuleSegmentedPicker(
                options: StatusBarLayoutMode.allCases,
                title: { $0.shortTitle },
                selection: Binding(
                    get: { store.quotaSettings.statusBarLayoutMode },
                    set: { store.setStatusBarLayoutMode($0) }
                ),
                expandEqually: true
            )
            if let hint = layoutHint(for: settings, shownCount: shownCount) {
                Text(hint)
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let fallbackNotice = Self.layoutFallbackNotice(for: resolution) {
                layoutFallbackNoticeBadge(fallbackNotice)
            }
        }
    }

    private func layoutHint(for settings: QuotaDisplaySettings, shownCount _: Int) -> String? {
        switch settings.statusBarLayoutMode {
        case .mergedHorizontal:
            nil
        case .mergedStacked:
            L("Stacks two providers into two compact rows")
        case .separateItems:
            L("Creates one menu bar item per provider. Global readouts appear once on the first item.")
        }
    }

    static func layoutFallbackNotice(
        for resolution: StatusBarLayoutResolution,
        chinese: Bool = prefersChinese
    ) -> String? {
        guard let reason = resolution.fallbackReason else { return nil }
        switch reason {
        case .autoLimitingActive:
            return L("Showing Merged — Auto-Limiting is active", chinese: chinese)
        case .frontmostAppActive:
            return L("Showing Merged — Frontmost App is active", chinese: chinese)
        case .stackedRequiresTwoProviders:
            return L("Showing Merged — Stacked requires 2 providers", chinese: chinese)
        case let .stackedRequiresPerProviderReadout(readoutMode):
            if readoutMode == .iconOnly {
                return L("Showing Merged — Stacked is unavailable with Icon readout", chinese: chinese)
            }
            return L(
                "Showing Merged — Stacked requires a per-provider readout (%, Reset, or % · Reset)",
                chinese: chinese
            )
        }
    }

    private func layoutFallbackNoticeBadge(_ text: String) -> some View {
        let dotColor = SharedQuotaColors.warning(for: colorScheme)
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return HStack(alignment: .center, spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 5.5, height: 5.5)
            Text(text)
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04),
            in: shape
        )
        .overlay {
            shape.strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08),
                lineWidth: 0.5
            )
        }
        .accessibilityElement(children: .combine)
    }
}
