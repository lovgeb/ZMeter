import AppKit
import SwiftUI
import ZMeterCore

/// Expandable diagnostic finding row inside Session Explorer's Optimize findings pane.
struct SessionExplorerOptimizeFindingRow: View {
    let finding: TokenWasteFinding
    let isExpanded: Bool
    let currencyContext: CurrencyDisplayContext
    let paneBorder: Color
    let onToggle: () -> Void
    let onViewAffectedSessions: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var didCopyGuidance = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isExpanded {
                expandedContent
            } else {
                collapsedRow
            }
        }
        .background(
            isExpanded
                ? (colorScheme == .dark ? Color.white.opacity(0.03) : Color.black.opacity(0.025))
                : Color.clear
        )
    }

    private var collapsedRow: some View {
        Button(action: onToggle) {
            HStack(spacing: 8) {
                severityBadge
                Text(finding.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(collapsedImpactText)
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var expandedContent: some View {
        VStack(alignment: .leading, spacing: 11) {
            Button(action: onToggle) {
                HStack(spacing: 8) {
                    severityBadge
                    Text(finding.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    categoryBadge
                    Spacer(minLength: 8)
                    Text(expandedImpactText)
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(severityColor)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Text(finding.summary)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !finding.remediationSteps.isEmpty {
                remediationBox
            }

            actionButtons
        }
        .padding(16)
    }

    private var severityBadge: some View {
        let color = severityColor
        return Text(finding.severity.badgeLabel)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(
                color.opacity(colorScheme == .dark ? 0.16 : 0.12),
                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
            )
    }

    private var categoryBadge: some View {
        Text(finding.category.label)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(
                colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
            )
    }

    private var remediationBox: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(finding.remediationSteps.enumerated()), id: \.offset) { index, step in
                let prefix = index == 0 ? "\(L("Manual fix:")) " : "• "
                Text("\(prefix)\(step)")
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            colorScheme == .dark ? Color.black.opacity(0.32) : Color.black.opacity(0.035),
            in: shape
        )
        .overlay {
            shape.strokeBorder(paneBorder, lineWidth: 0.6)
        }
    }

    private var actionButtons: some View {
        let accent = ZColor.positive(for: colorScheme)
        let primaryShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let secondaryShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(spacing: 8) {
            if finding.category == .transcriptWaste, !finding.affectedSessionIDs.isEmpty {
                Button(action: onViewAffectedSessions) {
                    Text(L("View Affected Sessions"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5.5)
                        .background(
                            accent.opacity(colorScheme == .dark ? 0.16 : 0.12),
                            in: primaryShape
                        )
                        .overlay {
                            primaryShape.strokeBorder(accent.opacity(0.35), lineWidth: 0.6)
                        }
                }
                .buttonStyle(.plain)
            }

            Button(action: copyGuidanceToClipboard) {
                Text(didCopyGuidance ? L("Copied") : L("Copy Fix Guidance"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5.5)
                    .background(Color.clear, in: secondaryShape)
                    .overlay {
                        secondaryShape.strokeBorder(paneBorder, lineWidth: 0.7)
                    }
            }
            .buttonStyle(.plain)
        }
    }

    private var severityColor: Color {
        switch finding.severity {
        case .high: ZColor.critical(for: colorScheme)
        case .medium: ZColor.warning(for: colorScheme)
        case .low: ZColor.positive(for: colorScheme)
        }
    }

    private var formattedSavings: String {
        Fmt.currency(
            finding.estimatedSavingsUSD,
            currency: currencyContext.currency,
            exchangeRates: currencyContext.exchangeRates
        )
    }

    private var expandedImpactText: String {
        let estText = String(format: L("est. %@ wasted"), formattedSavings)
        return finding.impactSubtitle.isEmpty ? estText : "\(finding.impactSubtitle) · \(estText)"
    }

    private var collapsedImpactText: String {
        let estText = String(format: L("est. %@"), formattedSavings)
        return finding.impactSubtitle.isEmpty ? estText : "\(finding.impactSubtitle) · \(estText)"
    }

    private func copyGuidanceToClipboard() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(finding.copyableGuidanceText, forType: .string)
        didCopyGuidance = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            didCopyGuidance = false
        }
    }
}
