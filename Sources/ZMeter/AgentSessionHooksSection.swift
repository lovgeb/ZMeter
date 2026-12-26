import SwiftUI
import ZMeterCore

/// Agent Session Hooks configuration section embedded inside `QuotaSettingsView`
/// on the Alerts tab.
struct AgentSessionHooksSection: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme

    let settings: QuotaDisplaySettings

    @State private var portInput: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerRow
            installActionRow
            togglesCard
            portRow
            footerCaption
            if let notice = store.claudeHooksNotice {
                CredentialStatusNoticeView(notice: notice)
            }
        }
        .onAppear {
            portInput = String(settings.claudeHooksPort)
        }
        .onChange(of: settings.claudeHooksPort) { nextPort in
            let nextText = String(nextPort)
            if portInput != nextText {
                portInput = nextText
            }
        }
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 6) {
            Text(L("AGENT SESSION HOOKS"))
                .font(ZType.microSemibold)
                .foregroundStyle(.secondary)
            Spacer(minLength: 6)
            statusBadge
        }
    }

    private var statusBadge: some View {
        let positiveColor = ZColor.positive(for: colorScheme)
        let criticalColor = ZColor.critical(for: colorScheme)
        let dotColor: Color
        let label: String

        switch store.claudeHookServerState {
        case let .listening(host, port):
            dotColor = positiveColor
            label = "\(L("Listening")) · \(host):\(port)"
        case .stopped:
            dotColor = Color.secondary.opacity(0.65)
            label = L("Stopped")
        case .failed:
            dotColor = criticalColor
            label = L("Failed")
        }

        return HStack(alignment: .center, spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
            Text(label)
                .font(ZType.microMedium.monospacedDigit())
                .foregroundStyle(store.claudeHookServerState.isListening ? positiveColor : .secondary)
                .lineLimit(1)
        }
    }

    private var installActionRow: some View {
        let isInstalled = store.claudeHooksStatus.isInstalled
        return HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Claude Code hooks"))
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                Text(L("Preserves existing ~/.claude/settings.json hooks"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Button {
                if isInstalled {
                    store.removeClaudeCodeHooks()
                } else {
                    store.installClaudeCodeHooks()
                }
            } label: {
                Text(isInstalled ? L("Remove Hooks") : L("Install Hooks"))
                    .font(ZType.microMedium)
                    .foregroundStyle(.primary)
            }
            .buttonStyle(
                HoverPillButtonStyle(horizontalPadding: 9, verticalPadding: 4, cornerRadius: 7, baseOpacity: 0.12)
            )
        }
    }

    private var togglesCard: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return VStack(spacing: 0) {
            toggleRow(
                title: L("Needs input"),
                isOn: Binding(
                    get: { store.quotaSettings.notifyOnSessionNeedsInput },
                    set: { store.setNotifyOnSessionNeedsInput($0) }
                )
            )
            CardHairline()
            toggleRow(
                title: L("Finished"),
                isOn: Binding(
                    get: { store.quotaSettings.notifyOnSessionFinished },
                    set: { store.setNotifyOnSessionFinished($0) }
                )
            )
            CardHairline()
            toggleRow(
                title: L("Failed"),
                isOn: Binding(
                    get: { store.quotaSettings.notifyOnSessionFailed },
                    set: { store.setNotifyOnSessionFailed($0) }
                )
            )
        }
        .background(Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.03), in: shape)
        .overlay {
            shape.strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08),
                lineWidth: 0.5
            )
        }
    }

    private func toggleRow(title: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(title)
                .font(ZType.rowTitle)
                .foregroundStyle(.primary)
            Spacer(minLength: 6)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(ZSwitchStyle())
                .fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .hoverRowHighlight()
        .accessibilityElement(children: .combine)
    }

    private var portRow: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(L("Port"))
                .font(ZType.microMedium)
                .foregroundStyle(.secondary)
            Spacer(minLength: 6)
            TextField(
                String(QuotaDisplaySettings.defaultClaudeHooksPort),
                text: $portInput
            )
            .textFieldStyle(.roundedBorder)
            .font(ZType.microMedium.monospacedDigit())
            .frame(width: 72)
            .multilineTextAlignment(.trailing)
            .onSubmit {
                commitPortInput()
            }
        }
    }

    private var footerCaption: some View {
        Text(L("Clicking a session alert focuses the active terminal tab or tmux pane."))
            .font(ZType.micro)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func commitPortInput() {
        let trimmed = portInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let validRange = QuotaDisplaySettings.minClaudeHooksPort ... QuotaDisplaySettings.maxClaudeHooksPort
        if let parsed = Int(trimmed), validRange.contains(parsed) {
            store.setClaudeHooksPort(parsed)
        } else {
            portInput = String(settings.claudeHooksPort)
        }
    }
}
