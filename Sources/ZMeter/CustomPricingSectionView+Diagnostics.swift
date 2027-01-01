import SwiftUI
import ZMeterCore

extension CustomPricingSectionView {
    func diagnosticNoticeBox(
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

            revealInFinderButton(warningColor: warningColor, chinese: chinese)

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

    private func revealInFinderButton(warningColor: Color, chinese: Bool) -> some View {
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

    static func collapsedSummaryTitle(
        for status: LocalPricingOverlayStatus,
        chinese: Bool = prefersChinese
    ) -> String {
        switch status {
        case let .loaded(count, _) where count > 0:
            if chinese {
                return "\(count) 条自定义"
            }
            return count == 1 ? "1 override" : "\(count) overrides"
        case .invalid:
            return L("Fallback", chinese: chinese)
        case .loaded, .missing:
            return L("Default pricing", chinese: chinese)
        }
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
