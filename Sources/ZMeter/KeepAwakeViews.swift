import SwiftUI
import ZMeterCore

/// Unified semantic visual state shared between the dock button, quick menu, and Settings badge.
enum KeepAwakeVisualState: Equatable, Sendable {
    case off
    case standbyAutomatic
    case activeAutomatic
    case cooldownAutomatic
    case activeManual
    case assertionFailed
}

/// Formatting and visual token helpers for Keep Awake badges, dock icon, quick menu, and tooltips.
enum KeepAwakePresentation {
    static func visualState(
        mode: KeepAwakeMode,
        status: KeepAwakeStatus
    ) -> KeepAwakeVisualState {
        switch status {
        case .activeAutomatic:
            .activeAutomatic
        case .activeManual:
            .activeManual
        case .cooldownAutomatic:
            .cooldownAutomatic
        case .assertionFailed:
            .assertionFailed
        case .inactive:
            mode == .automatic ? .standbyAutomatic : .off
        }
    }

    static func accentColor(
        mode: KeepAwakeMode,
        status: KeepAwakeStatus,
        colorScheme: ColorScheme
    ) -> Color {
        switch visualState(mode: mode, status: status) {
        case .activeAutomatic, .standbyAutomatic:
            ZColor.positive(for: colorScheme)
        case .activeManual, .cooldownAutomatic:
            ZColor.warning(for: colorScheme)
        case .assertionFailed:
            ZColor.critical(for: colorScheme)
        case .off:
            .secondary
        }
    }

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
        case .assertionFailed:
            return L("Assertion Failed", chinese: chinese)
        case .inactive:
            return mode == .automatic ? L("Standby · Auto", chinese: chinese) : nil
        }
    }

    static func statusSummaryTitle(
        mode: KeepAwakeMode,
        status: KeepAwakeStatus,
        chinese: Bool = prefersChinese
    ) -> String {
        statusBadgeTitle(mode: mode, status: status, chinese: chinese)
            ?? L("Inactive · Off", chinese: chinese)
    }

    static func statusSubtitle(
        mode: KeepAwakeMode,
        status: KeepAwakeStatus,
        chinese: Bool = prefersChinese
    ) -> String {
        if let kind = status.assertionKind {
            return kind == .displaySleep
                ? L("Preventing display sleep", chinese: chinese)
                : L("Preventing system sleep", chinese: chinese)
        }
        if status.isAssertionFailed {
            return L("macOS declined sleep prevention", chinese: chinese)
        }
        return mode == .automatic
            ? L("Waiting for active agents", chinese: chinese)
            : L("System sleep allowed", chinese: chinese)
    }

    static func statusMenuSummary(
        mode: KeepAwakeMode,
        status: KeepAwakeStatus,
        chinese: Bool = prefersChinese
    ) -> String {
        let title = statusSummaryTitle(mode: mode, status: status, chinese: chinese)
        if status.isAssertionFailed {
            return L("Assertion Failed — macOS declined sleep prevention", chinese: chinese)
        }
        if let kind = status.assertionKind {
            let scope = kind == .displaySleep
                ? L("Preventing display sleep", chinese: chinese)
                : L("Preventing system sleep", chinese: chinese)
            return "\(title) · \(scope)"
        }
        return title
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
        case .assertionFailed:
            return L("Keep Awake: Assertion Failed", chinese: chinese)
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
        if status.isAssertionFailed {
            lines.append(L("macOS declined sleep prevention. Open menu to retry.", chinese: chinese))
        }
        lines.append(L("Click to choose Keep Awake mode", chinese: chinese))
        return lines.joined(separator: "\n")
    }

    static func cooldownLabel(minutes: Int, chinese: Bool = prefersChinese) -> String {
        L("\(minutes) min", chinese: chinese)
    }
}

/// Settings section matching the approved Keep Awake layout:
/// section header + unified status badge, 3-way mode selector, cooldown preset picker,
/// prevent-display-sleep toggle, and assertion-failure alert strip with Retry.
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

            if status.isAssertionFailed {
                KeepAwakeAssertionFailureStrip {
                    store.retryKeepAwake()
                }
            }
        }
    }

    private func headerRow(mode: KeepAwakeMode, status: KeepAwakeStatus) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text(L("KEEP AWAKE"))
                .font(ZType.microSemibold)
                .foregroundStyle(.secondary)
            Spacer()
            if let badgeTitle = KeepAwakePresentation.statusBadgeTitle(mode: mode, status: status) {
                statusBadge(mode: mode, title: badgeTitle, status: status)
            }
        }
        .frame(height: 18)
    }

    private func statusBadge(mode: KeepAwakeMode, title: String, status: KeepAwakeStatus) -> some View {
        let visual = KeepAwakePresentation.visualState(mode: mode, status: status)
        let accent = KeepAwakePresentation.accentColor(mode: mode, status: status, colorScheme: colorScheme)
        let isProminent = visual != .standbyAutomatic && visual != .off
        let fillOpacity: Double = isProminent
            ? (colorScheme == .dark ? 0.16 : 0.12)
            : (colorScheme == .dark ? 0.09 : 0.065)
        let strokeOpacity: Double = isProminent ? 0.30 : 0.22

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
