import SwiftUI
import ZMeterCore

/// Formatting helpers for Keep Awake status badges, dock tooltips, and accessibility labels.
enum KeepAwakePresentation {
    static func statusBadgeTitle(
        mode: KeepAwakeMode,
        status: KeepAwakeStatus,
        chinese: Bool = prefersChinese
    ) -> String? {
        switch status {
        case .activeAutomatic:
            return L("Active · Auto", chinese: chinese)
        case .activeManual:
            return L("Active · Manual", chinese: chinese)
        case let .cooldownAutomatic(_, remainingSeconds):
            let minutes = max(1, Int(ceil(remainingSeconds / 60)))
            return chinese ? "冷却 · \(minutes)分钟" : "Cooldown · \(minutes)m"
        case .inactive:
            return mode == .automatic ? L("Standby · Auto", chinese: chinese) : nil
        }
    }

    static func dockAccessibilityLabel(
        mode: KeepAwakeMode,
        status: KeepAwakeStatus,
        chinese: Bool = prefersChinese
    ) -> String {
        switch status {
        case .activeAutomatic:
            return L("Keep Awake: Active (Auto)", chinese: chinese)
        case .activeManual:
            return L("Keep Awake: Active (Manual)", chinese: chinese)
        case .cooldownAutomatic:
            return L("Keep Awake: Cooldown", chinese: chinese)
        case .inactive:
            if mode == .automatic {
                return L("Keep Awake: Standby (Auto)", chinese: chinese)
            }
            return L("Keep Awake: Off", chinese: chinese)
        }
    }

    static func dockTooltip(
        mode: KeepAwakeMode,
        status: KeepAwakeStatus,
        chinese: Bool = prefersChinese
    ) -> String {
        var lines = [dockAccessibilityLabel(mode: mode, status: status, chinese: chinese)]
        if let kind = status.assertionKind {
            let scope = kind == .displaySleep
                ? L("Preventing display sleep", chinese: chinese)
                : L("Preventing system sleep", chinese: chinese)
            lines.append(scope)
        }
        if case let .cooldownAutomatic(_, remainingSeconds) = status {
            let minutes = max(1, Int(ceil(remainingSeconds / 60)))
            let detail = chinese ? "冷却剩余约 \(minutes) 分钟" : "Cooldown: ~\(minutes) min left"
            lines.append(detail)
        }
        let actionHint = status.isHoldingAssertion
            ? L("Click to disable Keep Awake", chinese: chinese)
            : L("Click to enable manual Keep Awake", chinese: chinese)
        lines.append(actionHint)
        return lines.joined(separator: "\n")
    }

    static func cooldownLabel(minutes: Int, chinese: Bool = prefersChinese) -> String {
        L("\(minutes) min", chinese: chinese)
    }
}

/// Settings section matching the approved Keep Awake popover layout:
/// section header + status badge, 3-way mode selector, cooldown preset picker,
/// and prevent-display-sleep toggle.
struct KeepAwakeSettingsSection: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let settings = store.quotaSettings
        let status = store.keepAwakeStatus
        let isAutomatic = settings.keepAwakeMode == .automatic
        let isOff = settings.keepAwakeMode == .off

        VStack(alignment: .leading, spacing: 7) {
            headerRow(mode: settings.keepAwakeMode, status: status)

            CapsuleSegmentedPicker(
                options: KeepAwakeMode.allCases,
                title: { $0.displayTitle() },
                selection: Binding(
                    get: { store.quotaSettings.keepAwakeMode },
                    set: { store.setKeepAwakeMode($0) }
                ),
                expandEqually: true
            )

            cooldownRow(isAutomatic: isAutomatic)
            preventDisplaySleepRow(isOff: isOff)

            Text(L("Keeps your Mac awake while coding agents work and during cooldown."))
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func headerRow(mode: KeepAwakeMode, status: KeepAwakeStatus) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text(L("KEEP AWAKE"))
                .font(ZType.microSemibold)
                .foregroundStyle(.secondary)
            Spacer()
            if let badgeTitle = KeepAwakePresentation.statusBadgeTitle(mode: mode, status: status) {
                statusBadge(title: badgeTitle, status: status)
            }
        }
        .frame(height: 18)
    }

    private func statusBadge(title: String, status: KeepAwakeStatus) -> some View {
        let accent = badgeColor(for: status)
        let fillOpacity: Double = status.isHoldingAssertion
            ? (colorScheme == .dark ? 0.16 : 0.12)
            : (colorScheme == .dark ? 0.08 : 0.055)
        let strokeOpacity: Double = status.isHoldingAssertion ? 0.28 : 0.10

        return HStack(alignment: .center, spacing: 4) {
            Circle()
                .fill(accent)
                .frame(width: 5.5, height: 5.5)
            Text(title)
                .font(ZType.microSemibold.monospacedDigit())
                .foregroundStyle(accent)
        }
        .padding(.horizontal, 6.5)
        .padding(.vertical, 2)
        .background(accent.opacity(fillOpacity), in: Capsule())
        .overlay {
            Capsule().strokeBorder(accent.opacity(strokeOpacity), lineWidth: 0.5)
        }
    }

    private func badgeColor(for status: KeepAwakeStatus) -> Color {
        switch status {
        case .activeAutomatic:
            ZColor.positive(for: colorScheme)
        case .activeManual, .cooldownAutomatic:
            ZColor.warning(for: colorScheme)
        case .inactive:
            .secondary
        }
    }

    private func cooldownRow(isAutomatic: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(L("Cooldown"))
                .font(ZType.rowTitle)
                .foregroundStyle(isAutomatic ? .primary : .secondary)
            Spacer(minLength: 6)
            Picker(
                L("Cooldown"),
                selection: Binding(
                    get: { store.quotaSettings.keepAwakeCooldownMinutes },
                    set: { store.setKeepAwakeCooldownMinutes($0) }
                )
            ) {
                ForEach(QuotaDisplaySettings.keepAwakeCooldownPresets, id: \.self) { minutes in
                    Text(KeepAwakePresentation.cooldownLabel(minutes: minutes)).tag(minutes)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .disabled(!isAutomatic)
            .opacity(isAutomatic ? 1.0 : 0.45)
        }
        .hoverRowHighlight()
        .accessibilityElement(children: .combine)
    }

    private func preventDisplaySleepRow(isOff: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(L("Prevent display sleep"))
                .font(ZType.rowTitle)
                .foregroundStyle(isOff ? .secondary : .primary)
            Spacer(minLength: 6)
            Toggle("", isOn: Binding(
                get: { store.quotaSettings.keepAwakePreventDisplaySleep },
                set: { store.setKeepAwakePreventDisplaySleep($0) }
            ))
            .labelsHidden()
            .toggleStyle(ZSwitchStyle())
            .fixedSize()
            .disabled(isOff)
            .opacity(isOff ? 0.45 : 1.0)
        }
        .hoverRowHighlight()
        .accessibilityElement(children: .combine)
    }
}

/// Compact cup toggle button embedded in `BottomDockBarView`.
struct KeepAwakeDockButton: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        let mode = store.quotaSettings.keepAwakeMode
        let status = store.keepAwakeStatus
        let isActive = status.isHoldingAssertion
        let label = KeepAwakePresentation.dockAccessibilityLabel(mode: mode, status: status)
        let tooltip = KeepAwakePresentation.dockTooltip(mode: mode, status: status)
        let activeColor = ZColor.warning(for: colorScheme)

        Button {
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                store.toggleKeepAwakeQuickAction()
            }
        } label: {
            Image(systemName: isActive ? "cup.and.saucer.fill" : "cup.and.saucer")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(
                    isActive
                        ? activeColor
                        : (hovering ? Color.primary : Color.secondary)
                )
                .frame(width: ZMetrics.iconButtonSize, height: ZMetrics.iconButtonSize)
                .background {
                    if isActive {
                        Circle()
                            .fill(activeColor.opacity(hovering ? 0.24 : 0.16))
                            .overlay {
                                Circle().strokeBorder(activeColor.opacity(0.35), lineWidth: 0.5)
                            }
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                hovering = inside
            }
        }
        .help(tooltip)
        .accessibilityLabel(label)
    }
}
