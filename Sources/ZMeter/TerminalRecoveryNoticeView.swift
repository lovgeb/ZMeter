import SwiftUI
import ZMeterCore

/// Non-blocking inline recovery notice surfaced when launching a command in macOS Terminal
/// fails (e.g., Automation permission denied). Offers a direct link to System Settings.
struct TerminalRecoveryNoticeView: View {
    let notice: Store.TerminalLaunchNotice
    let onOpenSettings: () -> Void
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let warningColor = ZColor.warning(for: colorScheme)
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)

        HStack(alignment: .center, spacing: 7) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(warningColor)

            Text(notice.message)
                .font(ZType.micro)
                .foregroundStyle(warningColor)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onOpenSettings) {
                Text(L("Open Automation Settings"))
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

            BannerDismissButton(action: onDismiss)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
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
}

/// Observes `SettingsStore.terminalLaunchNotice` and renders `TerminalRecoveryNoticeView`
/// inline whenever the active failure matches one of `commands`.
struct TerminalRecoveryNoticeSlot: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var settingsStore: SettingsStore

    let commands: [String]

    var body: some View {
        if let notice = settingsStore.terminalLaunchNotice,
           commands.contains(notice.command)
        {
            TerminalRecoveryNoticeView(
                notice: notice,
                onOpenSettings: { _ = store.openAutomationSettings() },
                onDismiss: { store.dismissTerminalLaunchNotice() }
            )
        }
    }
}
