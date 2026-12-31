import SwiftUI
import ZMeterCore

/// Dedicated `LOCAL RUNTIMES` subsection inside `SetupCardView` showing detected or
/// monitored local LLM runtimes with live status pills and a Settings deep link.
struct OnboardingLocalRuntimesSectionView: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme

    let items: [OnboardingLocalRuntimeItem]
    let warningColor: Color
    let positiveColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionHeader
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items) { item in
                    runtimeRow(item: item)
                }
            }
        }
    }

    private var sectionHeader: some View {
        HStack(alignment: .center, spacing: 5) {
            Text(L("LOCAL RUNTIMES"))
                .font(ZType.section)
                .tracking(ZType.sectionTracking)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text("\(items.count)")
                .font(ZType.microMedium.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(
                    Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06),
                    in: Capsule()
                )
        }
    }

    private func runtimeRow(item: OnboardingLocalRuntimeItem) -> some View {
        let statusPill = statusPresentation(for: item.status)
        return HStack(alignment: .center, spacing: 8) {
            AgentIconView(
                clientID: item.iconClientID,
                size: 16,
                ringColor: Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
            )
            Text(item.displayName)
                .font(ZType.rowTitle)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            SetupStatusPillView(
                text: statusPill.label,
                color: statusPill.color,
                showDot: false
            )
            Button {
                store.openLocalRuntimesSettings()
            } label: {
                Text(L("Manage"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .buttonStyle(HoverPillButtonStyle(
                horizontalPadding: 8,
                verticalPadding: 2.5,
                cornerRadius: 999,
                baseOpacity: 0.12
            ))
            .fixedSize()
        }
        .padding(.vertical, 3)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let positiveColor: Color

    @State private var copiedLoginCommand = false
    @State private var loginCopyResetWorkItem: DispatchWorkItem?

    var body: some View {
        let loginCommand = Store.tokscaleLoginCommand
        MetricWell(horizontalPadding: 8, verticalPadding: 5, cornerRadius: 7) {
            HStack(alignment: .center, spacing: 6) {
                Text("$ \(loginCommand)")
                    .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(Color.primary.opacity(0.84))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                if Store.canRunInTerminal(loginCommand) {
                    RunInTerminalPillButton {
                        store.runAllowedCommandInTerminal(loginCommand)
                    }
                }
                Button {
                    copyLoginCommand()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: copiedLoginCommand ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9, weight: .semibold))
                        Text(copiedLoginCommand ? L("Copied") : L("Copy"))
                            .font(ZType.microSemibold)
                            .lineLimit(1)
                    }
                    .foregroundStyle(copiedLoginCommand ? positiveColor : Color.primary)
                }
                .buttonStyle(HoverPillButtonStyle(
                    horizontalPadding: 7,
                    verticalPadding: 2.5,
                    cornerRadius: 999,
                    baseOpacity: 0.11
                ))
                .fixedSize()
            }
        }
        .onDisappear {
            loginCopyResetWorkItem?.cancel()
            loginCopyResetWorkItem = nil
        }
    }

    private func copyLoginCommand() {
        store.copyTokscaleLoginCommand()
        loginCopyResetWorkItem?.cancel()
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            copiedLoginCommand = true
        }
        let item = DispatchWorkItem {
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                copiedLoginCommand = false
            }
        }
        loginCopyResetWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
    }
}
