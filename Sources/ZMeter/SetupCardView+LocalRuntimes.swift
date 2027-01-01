import SwiftUI
import ZMeterCore

/// Dedicated `LOCAL RUNTIMES` subsection inside `SetupCardView` showing detected or
/// monitored local LLM runtimes with live status pills and a Settings deep link.
struct OnboardingLocalRuntimesSectionView: View {
    @EnvironmentObject var store: Store

    let items: [OnboardingLocalRuntimeItem]
    let warningColor: Color
    let positiveColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            SetupSectionHeaderView(
                title: L("LOCAL RUNTIMES"),
                count: items.count
            )
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items) { item in
                    runtimeRow(item: item)
                }
            }
        }
    }

    private func runtimeRow(item: OnboardingLocalRuntimeItem) -> some View {
        let statusPill = statusPresentation(for: item.status)
        return SetupChecklistRowView(iconClientID: item.iconClientID, title: item.displayName) {
            SetupStatusPillView(
                text: statusPill.label,
                color: statusPill.color,
                showDot: false
            )
            SetupRowActionButton(title: L("Manage")) {
                store.openLocalRuntimesSettings()
            }
        }
    }

    private func statusPresentation(for status: OnboardingLocalRuntimeStatus) -> (label: String, color: Color) {
        switch status {
        case .running:
            (L("Running"), positiveColor)
        case .monitored:
            (L("Monitored"), .secondary)
        case .paused:
            (L("Paused"), warningColor)
        }
    }
}

/// Monospaced `$ tokscale login` strip with one-click Terminal launch and Copy actions.
struct OnboardingCLILoginStripView: View {
    @EnvironmentObject var store: Store

    let positiveColor: Color

    var body: some View {
        let loginCommand = Store.tokscaleLoginCommand
        SetupCommandStripView(
            displayText: "$ \(loginCommand)",
            copyText: loginCommand,
            textOpacity: 0.84,
            showCopyIcon: true,
            copyButtonCornerRadius: 999,
            onCopy: { store.copyTokscaleLoginCommand() },
            accessory: {
                if Store.canRunInTerminal(loginCommand) {
                    RunInTerminalPillButton {
                        store.runAllowedCommandInTerminal(loginCommand)
                    }
                }
            }
        )
    }
}
