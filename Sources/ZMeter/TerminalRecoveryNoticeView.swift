import SwiftUI
import ZMeterCore

/// Non-blocking inline recovery notice surfaced when launching a command in macOS Terminal
/// fails (e.g., Automation permission denied). Offers a direct link to System Settings.
struct TerminalRecoveryNoticeView: View {
    let notice: Store.TerminalLaunchNotice
    let onOpenSettings: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        SettingsInlineNoticeStrip(
            tone: .warning,
            iconName: "exclamationmark.triangle",
            title: notice.message
        ) { warningColor in
            SettingsNoticeCapsuleButton(
                title: L("Open Automation Settings"),
                tint: warningColor,
                action: onOpenSettings
            )

            BannerDismissButton(action: onDismiss)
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
            .statusColorPreferences(store.quotaSettings.statusColors)
        }
    }
}
