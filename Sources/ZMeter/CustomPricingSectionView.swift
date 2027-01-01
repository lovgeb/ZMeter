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
        let diagnosticMessage = Self.inlineDiagnosticMessage(
            for: status,
            fileNotice: store.customPricingFileNotice,
            chinese: chinese
        )
        let isFileNotice = store.customPricingFileNotice != nil

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Override file", chinese: chinese))
                        .font(ZType.rowTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(Self.statusSubtitle(for: status, chinese: chinese))
                        .font(ZType.micro.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 4)
                statusBadge(for: status, chinese: chinese)
            }

            if let diagnosticMessage {
                diagnosticNoticeBox(
                    message: diagnosticMessage,
                    showDismiss: isFileNotice,
                    chinese: chinese
                )
            }
        }
    }

    private func diagnosticNoticeBox(
        message: String,
        showDismiss: Bool,
        chinese: Bool
    ) -> some View {
        let warningColor = ZColor.warning(for: colorScheme)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        return HStack(alignment: .center, spacing: 8) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(warningColor)

            Text(message)
                .font(ZType.micro)
                .foregroundStyle(warningColor)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                store.revealCustomPricingFileInFinder()
            } label: {
                Text(L("Reveal in Finder", chinese: chinese))
                    .font(ZType.microSemibold)
                    .foregroundStyle(warningColor)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        warningColor.opacity(colorScheme == .dark ? 0.20 : 0.14),
                        in: Capsule()
                    )
                    .overlay {
                        Capsule().strokeBorder(
                            warningColor.opacity(colorScheme == .dark ? 0.36 : 0.28),
                            lineWidth: 0.5
                        )
                    }
            }
            .buttonStyle(.plain)
            .fixedSize()

            if showDismiss {
                BannerDismissButton {
                    store.dismissCustomPricingFileNotice()
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            warningColor.opacity(colorScheme == .dark ? 0.12 : 0.08),
            in: shape
        )
        .overlay {
            shape.strokeBorder(
                warningColor.opacity(colorScheme == .dark ? 0.30 : 0.24),
                lineWidth: 0.5
            )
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
        case let .loaded(count, skippedCount) where count > 0:
            if skippedCount > 0 {
                if chinese {
                    return "已加载 \(count) 条自定义费率（已跳过 \(skippedCount) 条）· \(LocalPricingResolver.fileName)"
                }
                let rateWord = count == 1 ? "rate" : "rates"
                return "\(count) custom \(rateWord) loaded (\(skippedCount) skipped) · \(LocalPricingResolver.fileName)"
            }
            if chinese {
                return "已加载 \(count) 条自定义费率 · \(LocalPricingResolver.fileName)"
            }
            let rateWord = count == 1 ? "rate" : "rates"
            return "\(count) custom \(rateWord) loaded · \(LocalPricingResolver.fileName)"
        case let .loaded(_, skippedCount) where skippedCount > 0:
            return chinese
                ? "无有效自定义费率（已跳过 \(skippedCount) 条）· \(LocalPricingResolver.fileName)"
                : "No valid custom rates (\(skippedCount) skipped) · \(LocalPricingResolver.fileName)"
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

    static func inlineDiagnosticMessage(
        for status: LocalPricingOverlayStatus,
        fileNotice: Store.CustomPricingFileNotice?,
        chinese: Bool = prefersChinese
    ) -> String? {
        if let fileNotice {
            let trimmed = ZMeterLogger.redact(fileNotice.message)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        switch status {
        case let .invalid(reason):
            let redacted = ZMeterLogger.redact(reason)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if redacted.isEmpty {
                return L("Invalid JSON syntax — fell back to built-in rates.", chinese: chinese)
            }
            return String(
                format: L("Could not parse custom-pricing.json: %@", chinese: chinese),
                redacted
            )
        case let .loaded(_, skippedCount) where skippedCount > 0:
            if chinese {
                return "已跳过 \(skippedCount) 条无效自定义定价条目。请检查 \(LocalPricingResolver.fileName)。"
            }
            let entryWord = skippedCount == 1 ? "entry" : "entries"
            return "Skipped \(skippedCount) invalid \(entryWord) in \(LocalPricingResolver.fileName)."
        case .loaded, .missing:
            return nil
        }
    }
}
