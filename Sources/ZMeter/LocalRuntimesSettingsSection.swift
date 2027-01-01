import SwiftUI
import ZMeterCore

/// `LOCAL RUNTIMES` section rendered inside Settings (`Providers` tab) allowing users
/// to toggle Ollama, LM Studio, and oMLX monitoring and override default loopback ports.
struct LocalRuntimesSettingsSection: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var liveActivityStore: LiveActivityStore
    @EnvironmentObject var quotaStore: QuotaStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var isHighlighted: Bool = false

    @State private var portInputs: [LocalRuntimeKind: String] = [:]
    @State private var portErrors: [LocalRuntimeKind: String] = [:]

    var body: some View {
        SettingsGroupCard(L("LOCAL RUNTIMES"), isHighlighted: isHighlighted) {
            Text("127.0.0.1")
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
        } content: {
            Text(L("Monitor local models on 127.0.0.1 without affecting cloud spend."))
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(LocalRuntimeKind.allCases) { kind in
                CardHairline()
                runtimeRow(for: kind)
            }
        }
        .onAppear {
            syncPortInputs()
        }
        .onChange(of: store.quotaSettings.localRuntimeSettings) { _ in
            syncPortInputs()
        }
    }

    private func syncPortInputs() {
        for kind in LocalRuntimeKind.allCases {
            let port = store.quotaSettings.localRuntimeSettings.port(for: kind)
            portInputs[kind] = String(port)
            portErrors.removeValue(forKey: kind)
        }
    }

    private func runtimeRow(for kind: LocalRuntimeKind) -> some View {
        let isInstalled = store.isLocalRuntimeInstalled(kind)
        let isEnabled = store.isLocalRuntimeMonitored(kind)
        let snapshot = store.localRuntimes.first { $0.kind == kind }
        let isRunning = snapshot?.isRunning == true
        let savedPort = store.quotaSettings.localRuntimeSettings.port(for: kind)
        let inputText = portInputs[kind] ?? String(savedPort)
        let isDirty = inputText.trimmingCharacters(in: .whitespacesAndNewlines) != String(savedPort)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                AgentIconView(clientID: kind.rawValue, size: 15)
                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 5) {
                        Text(kind.displayName)
                            .font(ZType.rowTitle)
                            .foregroundStyle(.primary)
                        statusBadge(isInstalled: isInstalled, isRunning: isRunning)
                    }
                    Text("http://127.0.0.1:\(savedPort)")
                        .font(.system(size: 10, weight: .regular, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                Toggle("", isOn: Binding(
                    get: { isEnabled },
                    set: { enabled in
                        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                            store.setLocalRuntimeEnabled(enabled, for: kind)
                        }
                    }
                ))
                .accessibleLabeledControl(kind.displayName)
                .toggleStyle(ZSwitchStyle())
                .fixedSize()
            }
            .hoverRowHighlight()

            if isEnabled {
                portEditorRow(for: kind, isDirty: isDirty)
                if let errorText = portErrors[kind] {
                    Text(errorText)
                        .font(ZType.micro)
                        .foregroundStyle(ZColor.warning(for: colorScheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func statusBadge(isInstalled: Bool, isRunning: Bool) -> some View {
        let label: String
        let tone: Color
        if isRunning {
            label = L("Running")
            tone = ZColor.positive(for: colorScheme)
        } else if isInstalled {
            label = L("Installed")
            tone = .secondary
        } else {
            label = L("Not installed")
            tone = .secondary.opacity(0.75)
        }
        return Text(label)
            .font(ZType.microMedium)
            .foregroundStyle(tone)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                tone.opacity(colorScheme == .dark ? 0.14 : 0.10),
                in: Capsule()
            )
    }

    private func portEditorRow(for kind: LocalRuntimeKind, isDirty: Bool) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text(L("Port"))
                .font(ZType.microMedium)
                .foregroundStyle(.secondary)
            Spacer(minLength: 6)
            SettingsMonospacedTextField(
                placeholder: String(kind.defaultPort),
                text: Binding(
                    get: {
                        portInputs[kind]
                            ?? String(store.quotaSettings.localRuntimeSettings.port(for: kind))
                    },
                    set: { portInputs[kind] = $0 }
                ),
                accessibilityLabel: AccessibilityDescriptors.portFieldLabel(for: kind.displayName)
            ) {
                if isDirty {
                    applyPort(for: kind)
                }
            }
            SettingsApplyButton(isDirty: isDirty) {
                applyPort(for: kind)
            }
        }
    }

    private func applyPort(for kind: LocalRuntimeKind) {
        let raw = (portInputs[kind] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            portErrors.removeValue(forKey: kind)
            _ = store.setLocalRuntimePort(nil, for: kind)
            portInputs[kind] = String(kind.defaultPort)
            return
        }
        let parsed = QuotaDisplaySettings.parseLocalAPIPort(raw)
        guard let validPort = parsed, store.setLocalRuntimePort(validPort, for: kind) else {
            portErrors[kind] = L("Port must be between 1024 and 65535.")
            return
        }
        portErrors.removeValue(forKey: kind)
        portInputs[kind] = String(validPort)
    }
}
