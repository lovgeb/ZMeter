import SwiftUI
import ZMeterCore

/// Parses and validates inline custom alert threshold percentages (1...99).
enum QuotaAlertThresholdInputParser {
    static func parse(_ raw: String) -> Int? {
        let stripped = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "%", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let range = QuotaDisplaySettings.minAlertThresholdPercent ... QuotaDisplaySettings.maxAlertThresholdPercent
        guard !stripped.isEmpty, stripped.allSatisfy(\.isASCII), let value = Int(stripped) else { return nil }
        return range.contains(value) ? value : nil
    }
}

/// Multi-select preset pills, removable custom threshold chips, and inline percentage input
/// for configuring up to 5 alert thresholds (1% to 99% remaining).
struct QuotaAlertThresholdsRow: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let settings: QuotaDisplaySettings
    let isActive: Bool

    @State private var customInput = ""

    private var activeThresholds: [Int] {
        QuotaDisplaySettings.sanitizeThresholds(settings.alertThresholds)
    }

    private var customThresholds: [Int] {
        let presets = Set(QuotaDisplaySettings.thresholdPresets)
        return activeThresholds.filter { !presets.contains($0) }
    }

    private var isAtLimit: Bool {
        activeThresholds.count >= QuotaDisplaySettings.maxAlertThresholds
    }

    private var parsedCustomValue: Int? {
        QuotaAlertThresholdInputParser.parse(customInput)
    }

    private var canAddCustomThreshold: Bool {
        guard let value = parsedCustomValue else { return false }
        return !isAtLimit && !activeThresholds.contains(value)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Alert thresholds"))
                    .font(ZType.rowTitle)
                    .foregroundStyle(isActive ? .primary : .secondary)
                Text(L("Triggers once per level as remaining quota drops (up to 5)"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(alignment: .center, spacing: 6) {
                AlertThresholdsFlowLayout(spacing: 5) {
                    ForEach(QuotaDisplaySettings.thresholdPresets, id: \.self) { percent in
                        presetPill(for: percent)
                    }
                    ForEach(customThresholds, id: \.self) { percent in
                        customChip(for: percent)
                    }
                }
                Spacer(minLength: 4)
                customInputControls
            }
            .disabled(!isActive)
            .opacity(isActive ? 1.0 : 0.45)
        }
    }

    private func presetPill(for percent: Int) -> some View {
        let selected = activeThresholds.contains(percent)
        let disabled = !selected && isAtLimit
        return Button {
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                _ = store.toggleQuotaAlertThreshold(percent)
            }
        } label: {
            Text("\(percent)%")
                .font((selected ? ZType.microSemibold : ZType.microMedium).monospacedDigit())
        }
        .buttonStyle(FilterPillButtonStyle(isSelected: selected))
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1.0)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func customChip(for percent: Int) -> some View {
        let accentColor = Color.accentColor
        let removeLabel = String(format: L("Remove %d%% threshold"), percent)
        return HStack(spacing: 3) {
            Text("\(percent)%")
                .font(ZType.microSemibold.monospacedDigit())
                .foregroundStyle(.white)
            Button {
                withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                    store.removeQuotaAlertThreshold(percent)
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 12, height: 12)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(removeLabel)
        }
        .padding(.leading, 8)
        .padding(.trailing, 5)
        .padding(.vertical, 3)
        .background(accentColor, in: Capsule())
    }

    private var customInputControls: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let borderOpacity = colorScheme == .dark ? 0.22 : 0.16
        return HStack(spacing: 5) {
            TextField("20%", text: $customInput)
                .textFieldStyle(.plain)
                .font(ZType.microMedium.monospacedDigit())
                .multilineTextAlignment(.center)
                .frame(width: 44)
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05), in: shape)
                .overlay {
                    shape.strokeBorder(Color.primary.opacity(borderOpacity), lineWidth: 0.75)
                }
                .accessibilityLabel(L("Custom threshold percentage"))
                .onSubmit {
                    submitCustomThreshold()
                }

            Button {
                submitCustomThreshold()
            } label: {
                Text(L("Add"))
                    .font(ZType.microMedium)
                    .foregroundStyle(.primary)
            }
            .buttonStyle(
                HoverPillButtonStyle(
                    horizontalPadding: 8,
                    verticalPadding: 3,
                    cornerRadius: 999,
                    baseOpacity: 0.10
                )
            )
            .disabled(!canAddCustomThreshold)
            .opacity(canAddCustomThreshold ? 1.0 : 0.45)
        }
        .fixedSize()
    }

    private func submitCustomThreshold() {
        guard let value = parsedCustomValue, !isAtLimit, !activeThresholds.contains(value) else {
            return
        }
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            if store.addQuotaAlertThreshold(value) {
                customInput = ""
            }
        }
    }
}

/// Toggle row for opt-in burn-rate pace warnings.
struct QuotaPaceAlertRow: View {
    @EnvironmentObject var store: Store

    let isActive: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Warn on fast burn rate"))
                    .font(ZType.rowTitle)
                    .foregroundStyle(isActive ? .primary : .secondary)
                Text(L("Alerts once when current pace will run out before reset"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Toggle("", isOn: Binding(
                get: { store.quotaSettings.paceAlertsEnabled },
                set: { store.setQuotaPaceAlertsEnabled($0) }
            ))
            .labelsHidden()
            .toggleStyle(ZSwitchStyle())
            .fixedSize()
            .disabled(!isActive)
            .opacity(isActive ? 1.0 : 0.45)
        }
        .hoverRowHighlight()
        .accessibilityElement(children: .combine)
    }
}

/// Compact wrapping horizontal layout for threshold pills and custom chips.
private struct AlertThresholdsFlowLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var lineWidth: CGFloat = 0
        var lineHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var widestLine: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if lineWidth > 0, lineWidth + spacing + size.width > maxWidth {
                widestLine = max(widestLine, lineWidth)
                totalHeight += lineHeight + spacing
                lineWidth = size.width
                lineHeight = size.height
            } else {
                lineWidth = lineWidth == 0 ? size.width : lineWidth + spacing + size.width
                lineHeight = max(lineHeight, size.height)
            }
        }

        widestLine = max(widestLine, lineWidth)
        totalHeight += lineHeight
        return CGSize(width: widestLine, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        var originX = bounds.minX
        var originY = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if originX > bounds.minX, originX + size.width > bounds.maxX {
                originX = bounds.minX
                originY += lineHeight + spacing
                lineHeight = 0
            }
            subview.place(
                at: CGPoint(x: originX, y: originY),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            originX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
