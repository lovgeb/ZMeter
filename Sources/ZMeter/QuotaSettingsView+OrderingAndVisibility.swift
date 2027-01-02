import SwiftUI
import ZMeterCore

enum ProviderDragSection: String, Equatable, Sendable {
    case menuBar
    case todayCard
}

extension QuotaSettingsView {
    static func dragPayload(section: ProviderDragSection, key: String) -> String {
        "\(section.rawValue):\(key)"
    }

    static func parseDragPayload(
        _ payload: String,
        expectedSection: ProviderDragSection
    ) -> String? {
        let prefix = "\(expectedSection.rawValue):"
        guard payload.hasPrefix(prefix) else { return nil }
        let key = String(payload.dropFirst(prefix.count))
        return key.isEmpty ? nil : key
    }

    func providerVisibleRowsButton(
        quota: ProviderQuota,
        displayName: String,
        settings: QuotaDisplaySettings
    ) -> some View {
        ProviderVisibleRowsMenuButton(
            quota: quota,
            displayName: displayName,
            settings: settings,
            onToggleMetric: { label, hidden in
                performSettingsMicroAction(reduceMotion: reduceMotion) {
                    store.setQuotaMetricHidden(hidden, label: label, forProvider: quota.accountKey)
                }
            },
            onRestoreDefaults: {
                performSettingsMicroAction(reduceMotion: reduceMotion) {
                    store.restoreVisibleQuotaMetrics(forProvider: quota.accountKey)
                }
            }
        )
    }

    func restoreDefaultOrderRow() -> some View {
        HStack(alignment: .center, spacing: 6) {
            Spacer(minLength: 0)
            Button {
                performSettingsMicroAction(reduceMotion: reduceMotion) {
                    store.restoreDefaultProviderOrder()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 9, weight: .semibold))
                    Text(L("Restore default order"))
                        .font(ZType.microMedium)
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(
                HoverPillButtonStyle(
                    horizontalPadding: 7,
                    verticalPadding: 3,
                    cornerRadius: 5,
                    baseOpacity: 0.05
                )
            )
        }
        .padding(.top, 2)
    }
}

struct ProviderDragHandle: View {
    var body: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(Color.secondary.opacity(0.6))
            .frame(width: 12, height: 18)
            .help(L("Drag to reorder"))
            .accessibilityHidden(true)
    }
}

struct ProviderOrderUndoBanner: View {
    static let autoDismissNanoseconds: UInt64 = 4_000_000_000

    private struct TimerKey: Equatable {
        let snapshotID: UUID
        let isPaused: Bool
    }

    let snapshot: ProviderOrderUndoSnapshot
    let onUndo: () -> Void
    let onDismiss: () -> Void
    let onTimeout: (UUID) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false
    @AccessibilityFocusState private var isAccessibilityFocused: Bool
    @FocusState private var isUndoButtonFocused: Bool

    private var isDismissPaused: Bool {
        isHovering || isAccessibilityFocused || isUndoButtonFocused
    }

    var body: some View {
        let accent = Color.accentColor
        HStack(alignment: .center, spacing: 7) {
            Image(systemName: "arrow.uturn.backward.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(accent)
            Text(snapshot.message)
                .font(ZType.captionMedium)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Button(action: onUndo) {
                Text(L("Undo"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(accent)
            }
            .buttonStyle(
                HoverPillButtonStyle(
                    horizontalPadding: 7,
                    verticalPadding: 2.5,
                    cornerRadius: 4,
                    baseOpacity: 0.10
                )
            )
            .focused($isUndoButtonFocused)
            BannerDismissButton(action: onDismiss)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            accent.opacity(colorScheme == .dark ? 0.13 : 0.09),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(accent.opacity(colorScheme == .dark ? 0.30 : 0.24), lineWidth: 0.5)
        }
        .accessibilityFocused($isAccessibilityFocused)
        .onHover { hovering in
            isHovering = hovering
        }
        .task(id: TimerKey(snapshotID: snapshot.id, isPaused: isDismissPaused)) {
            guard !isDismissPaused else { return }
            try? await Task.sleep(nanoseconds: Self.autoDismissNanoseconds)
            guard !Task.isCancelled, !isDismissPaused else { return }
            onTimeout(snapshot.id)
        }
    }
}

struct ProviderVisibleRowsMenuButton: View {
    let quota: ProviderQuota
    let displayName: String
    let settings: QuotaDisplaySettings
    let onToggleMetric: (String, Bool) -> Void
    let onRestoreDefaults: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var uniqueMetricLabels: [String] {
        var seen = Set<String>()
        var labels: [String] = []
        for metric in quota.metrics {
            let trimmed = QuotaDisplaySettings.normalizeMetricLabel(metric.label)
            guard !trimmed.isEmpty else { continue }
            if seen.insert(trimmed.lowercased()).inserted {
                labels.append(trimmed)
            }
        }
        return labels
    }

    private var visibleCount: Int {
        uniqueMetricLabels.filter { !settings.isMetricHidden($0, forProvider: quota.accountKey) }.count
    }

    private var hasHiddenRows: Bool {
        visibleCount < uniqueMetricLabels.count
    }

    private var tooltipText: String {
        String(format: L("Visible rows for %@"), displayName)
    }

    var body: some View {
        let total = uniqueMetricLabels.count
        let visible = visibleCount
        NativeMenuPill(
            items: { menuItems() },
            yOffset: 4,
            animateHover: true,
            capsuleHitShape: true,
            accessibilityLabel: tooltipText,
            accessibilityValue: "\(visible)/\(total)",
            label: { hovering in
                HStack(alignment: .center, spacing: 3.5) {
                    Image(systemName: hasHiddenRows ? "line.3.horizontal.decrease.circle.fill" : "list.bullet")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(hasHiddenRows ? Color.accentColor : Color.secondary)
                    if hasHiddenRows {
                        Text("\(visible)/\(total)")
                            .font(ZType.microMedium.monospacedDigit())
                            .foregroundStyle(hovering ? Color.primary : Color.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, hasHiddenRows ? 6 : 5)
                .frame(height: 20, alignment: .center)
                .background(pillFillColor(hovering: hovering), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(pillBorderColor(hovering: hovering), lineWidth: 0.5)
                }
            }
        )
        .fixedSize()
        .help(tooltipText)
    }

    private func pillFillColor(hovering: Bool) -> Color {
        if hasHiddenRows {
            let opacity: Double = colorScheme == .dark ? (hovering ? 0.22 : 0.14) : (hovering ? 0.16 : 0.10)
            return Color.accentColor.opacity(opacity)
        }
        let opacity: Double = colorScheme == .dark ? (hovering ? 0.13 : 0.08) : (hovering ? 0.09 : 0.055)
        return Color.primary.opacity(opacity)
    }

    private func pillBorderColor(hovering: Bool) -> Color {
        if hasHiddenRows {
            let opacity: Double = colorScheme == .dark ? (hovering ? 0.36 : 0.26) : (hovering ? 0.28 : 0.20)
            return Color.accentColor.opacity(opacity)
        }
        let opacity: Double = colorScheme == .dark ? (hovering ? 0.16 : 0.09) : (hovering ? 0.12 : 0.07)
        return Color.primary.opacity(opacity)
    }

    @MainActor
    private func menuItems() -> [NativeMenuItem] {
        var items: [NativeMenuItem] = uniqueMetricLabels.map { label in
            let isHidden = settings.isMetricHidden(label, forProvider: quota.accountKey)
            return NativeMenuItem(
                title: label,
                isSelected: !isHidden
            ) {
                onToggleMetric(label, !isHidden)
            }
        }
        if hasHiddenRows {
            items.append(.separator)
            items.append(
                NativeMenuItem(title: L("Restore defaults")) {
                    onRestoreDefaults()
                }
            )
        }
        return items
    }
}

struct TodayCardReorderButtons: View {
    let providerName: String
    let index: Int
    let count: Int
    let onMove: (Int) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 2) {
            reorderButton(
                systemImage: "chevron.up",
                disabled: index == 0,
                label: QuotaSettingsView.reorderActionLabel(providerName: providerName, direction: .moveUp),
                offset: -1
            )
            reorderButton(
                systemImage: "chevron.down",
                disabled: index == count - 1,
                label: QuotaSettingsView.reorderActionLabel(providerName: providerName, direction: .moveDown),
                offset: 1
            )
        }
    }

    private func reorderButton(
        systemImage: String,
        disabled: Bool,
        label: String,
        offset: Int
    ) -> some View {
        Button {
            onMove(offset)
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(
                    disabled
                        ? Color.secondary.opacity(colorScheme == .dark ? 0.38 : 0.32)
                        : Color.secondary
                )
        }
        .buttonStyle(
            HoverPillButtonStyle(
                horizontalPadding: 4,
                verticalPadding: 3,
                cornerRadius: 4,
                baseOpacity: disabled ? 0.02 : 0.06
            )
        )
        .disabled(disabled)
        .accessibleIconButton(label)
    }
}

private struct ProviderReorderableModifier: ViewModifier {
    let enabled: Bool
    let section: ProviderDragSection
    let key: String
    @Binding var dropTargetKey: String?
    let onDropKey: (String) -> Bool

    func body(content: Content) -> some View {
        if enabled {
            content
                .overlay {
                    if dropTargetKey == key {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.65), lineWidth: 1.25)
                    }
                }
                .draggable(QuotaSettingsView.dragPayload(section: section, key: key))
                .dropDestination(for: String.self) { items, _ in
                    if dropTargetKey == key { dropTargetKey = nil }
                    guard let payload = items.first,
                          let sourceKey = QuotaSettingsView.parseDragPayload(
                              payload,
                              expectedSection: section
                          ),
                          sourceKey != key else { return false }
                    return onDropKey(sourceKey)
                } isTargeted: { targeted in
                    if targeted {
                        dropTargetKey = key
                    } else if dropTargetKey == key {
                        dropTargetKey = nil
                    }
                }
        } else {
            content
        }
    }
}

extension View {
    func providerReorderable(
        enabled: Bool,
        section: ProviderDragSection,
        key: String,
        dropTargetKey: Binding<String?>,
        onDropKey: @escaping (String) -> Bool
    ) -> some View {
        modifier(
            ProviderReorderableModifier(
                enabled: enabled,
                section: section,
                key: key,
                dropTargetKey: dropTargetKey,
                onDropKey: onDropKey
            )
        )
    }
}
