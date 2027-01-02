import SwiftUI
import ZMeterCore

/// Compact General settings row for configuring a machine-local HTTP, HTTPS, or SOCKS5 network proxy.
struct NetworkProxySettingsRow: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var settingsStore: SettingsStore
    @EnvironmentObject var quotaStore: QuotaStore
    @Environment(\.colorScheme) private var colorScheme

    private var savedProxyURL: String {
        quotaStore.quotaSettings.networkProxyURL ?? ""
    }

    private var proxyInput: String {
        settingsStore.settingsNetworkProxyDraft ?? savedProxyURL
    }

    private var trimmedInput: String {
        proxyInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasPendingChanges: Bool {
        trimmedInput != savedProxyURL
    }

    private var canTest: Bool {
        !trimmedInput.isEmpty && !settingsStore.networkProxyProbeState.isProbing
    }

    private var canClear: Bool {
        !savedProxyURL.isEmpty || !trimmedInput.isEmpty || settingsStore.networkProxyProbeState != .idle
    }

    private var inputBinding: Binding<String> {
        Binding(
            get: { proxyInput },
            set: { store.setNetworkProxyDraft($0) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Text(L("Network proxy"))
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if hasPendingChanges {
                    Text(L("Unsaved"))
                        .font(ZType.microSemibold)
                        .foregroundStyle(ZColor.warning(for: colorScheme))
                        .fixedSize()
                } else if !savedProxyURL.isEmpty {
                    Text(L("Active"))
                        .font(ZType.microSemibold)
                        .foregroundStyle(Color.accentColor)
                        .fixedSize()
                }
            }

            HStack(alignment: .center, spacing: 5) {
                proxyTextField()
                testButton()
                SettingsApplyButton(isDirty: hasPendingChanges, action: applyProxyInput)
                    .fixedSize()
                clearButton()
            }

            probeStatusRow()

            Text(L("Applies to app requests only; local addresses and CLI subprocesses bypass the proxy."))
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func proxyTextField() -> some View {
        TextField("http://127.0.0.1:7890", text: inputBinding)
            .textFieldStyle(.plain)
            .font(.system(size: 11, weight: .regular, design: .monospaced))
            .frame(maxWidth: .infinity)
            .settingsMonospacedFieldChrome(isWarning: settingsStore.networkProxyProbeState.isError)
            .onSubmit {
                applyProxyInput()
            }
            .accessibilityLabel(L("Network proxy"))
    }

    private func testButton() -> some View {
        let isProbing = settingsStore.networkProxyProbeState.isProbing
        return Button {
            store.testNetworkProxyDraft()
        } label: {
            Group {
                if isProbing {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.62)
                        .frame(width: 24, height: 12)
                } else {
                    Text(L("Test"))
                        .font(ZType.microSemibold)
                        .foregroundStyle(canTest ? Color.primary.opacity(0.9) : Color.secondary)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.08),
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
        .disabled(!canTest)
        .opacity(canTest || isProbing ? 1.0 : 0.5)
        .accessibilityLabel(isProbing ? L("Testing…") : L("Test proxy"))
    }

    private func clearButton() -> some View {
        Button {
            store.clearNetworkProxyInput()
        } label: {
            Text(L("Clear"))
                .font(ZType.microSemibold)
                .foregroundStyle(canClear ? Color.primary.opacity(0.85) : Color.secondary)
                .fixedSize()
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .disabled(!canClear)
        .opacity(canClear ? 1.0 : 0.5)
    }

    @ViewBuilder
    private func probeStatusRow() -> some View {
        switch settingsStore.networkProxyProbeState {
        case .idle, .probing:
            EmptyView()
        case .reachable:
            if let label = settingsStore.networkProxyProbeState.reachableLabel() {
                HStack(alignment: .center, spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(ZColor.positive(for: colorScheme))
                    Text(label)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(ZColor.positive(for: colorScheme))
                        .lineLimit(1)
                }
            }
        case let .failed(message):
            HStack(alignment: .top, spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(ZColor.warning(for: colorScheme))
                    .padding(.top, 1)
                Text(message)
                    .font(ZType.micro)
                    .foregroundStyle(ZColor.warning(for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func applyProxyInput() {
        _ = store.setNetworkProxyURL(proxyInput)
    }
}
