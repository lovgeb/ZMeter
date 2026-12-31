import SwiftUI
import ZMeterCore

/// Compact Custom Pricing card rendered in Settings -> Providers.
/// Displays `custom-pricing.json` load status, the auto-`$0` local-model toggle,
/// and side-by-side Open and Reload actions.
struct CustomPricingSectionView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var usageStore: UsageStore
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let resolver = store.localPricingResolver
        let status = resolver.overlayStatus
        let chinese = prefersChinese

        SettingsGroupCard(L("CUSTOM PRICING", chinese: chinese)) {
            statusRow(status: status, chinese: chinese)
            CardHairline()
            autoZeroToggleRow(chinese: chinese)
            CardHairline()
            actionButtonsRow(chinese: chinese)
        }
    }

    private func statusRow(status: LocalPricingOverlayStatus, chinese: Bool) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Override file", chinese: chinese))
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(Self.statusSubtitle(for: status, chinese: chinese))
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            statusBadge(for: status, chinese: chinese)
        }
    }

    private func statusBadge(for status: LocalPricingOverlayStatus, chinese: Bool) -> some View {
        let label = Self.statusBadgeTitle(for: status, chinese: chinese)
        let tint: Color = if status.isActive {
            ZColor.positive(for: colorScheme)
        } else if status.isInvalid {
            ZColor.warning(for: colorScheme)
        } else {
            .secondary
        }
        let fillOpacity: Double = status.isActive || status.isInvalid ? 0.16 : 0.08

        return Text(label)
            .font(ZType.microMedium)
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(tint.opacity(fillOpacity), in: Capsule())
            .fixedSize()
    }

    private func autoZeroToggleRow(chinese: Bool) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Auto-price local models at $0", chinese: chinese))
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(L("Applies to ollama, LM Studio, llama.cpp, and open-weight models", chinese: chinese))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Toggle("", isOn: Binding(
                get: { store.autoPriceLocalModels },
                set: { store.setAutoPriceLocalModels($0) }
            ))
            .labelsHidden()
            .toggleStyle(ZSwitchStyle())
            .accessibilityLabel(L("Auto-price local models at $0", chinese: chinese))
            .fixedSize()
        }
    }

    private func actionButtonsRow(chinese: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Button {
                store.openCustomPricingFile()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(L("Open custom-pricing.json", chinese: chinese))
                        .font(ZType.captionMedium)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(HoverPillButtonStyle(
                horizontalPadding: 10,
                verticalPadding: 6,
                cornerRadius: 999,
                baseOpacity: 0.08
            ))
            .help(L("Create or open custom-pricing.json in Application Support", chinese: chinese))

            Button {
                store.reloadCustomPricing()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(L("Reload", chinese: chinese))
                        .font(ZType.captionMedium)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
            }
            .buttonStyle(HoverPillButtonStyle(
                horizontalPadding: 12,
                verticalPadding: 6,
                cornerRadius: 999,
                baseOpacity: 0.08
            ))
            .help(L("Reload custom-pricing.json and recalculate costs", chinese: chinese))
        }
    }

    static func statusBadgeTitle(
        for status: LocalPricingOverlayStatus,
        chinese: Bool = prefersChinese
    ) -> String {
        if status.isActive {
            return L("Active", chinese: chinese)
        }
        if status.isInvalid {
            return L("Fallback", chinese: chinese)
        }
        return L("Default", chinese: chinese)
    }

    static func statusSubtitle(
        for status: LocalPricingOverlayStatus,
        chinese: Bool = prefersChinese
    ) -> String {
        switch status {
        case let .loaded(count, _) where count > 0:
            if chinese {
                return "已加载 \(count) 条自定义费率 · \(LocalPricingResolver.fileName)"
            }
            let rateWord = count == 1 ? "rate" : "rates"
            return "\(count) custom \(rateWord) loaded · \(LocalPricingResolver.fileName)"
        case .loaded:
            return chinese
                ? "无自定义费率 · \(LocalPricingResolver.fileName)"
                : "No custom rates · \(LocalPricingResolver.fileName)"
        case .missing:
            return chinese
                ? "使用内置与本地 $0 规则 · \(LocalPricingResolver.fileName)"
                : "Built-in & $0 local rules · \(LocalPricingResolver.fileName)"
        case .invalid:
            return chinese
                ? "JSON 无效（已回退内置费率）· \(LocalPricingResolver.fileName)"
                : "Invalid JSON (using fallback) · \(LocalPricingResolver.fileName)"
        }
    }
}
