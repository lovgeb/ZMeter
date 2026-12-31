import AppKit
import SwiftUI
import ZMeterCore

/// `LOCAL API & MCP` section rendered inside Settings (`General` tab) allowing users to opt in
/// to the read-only `127.0.0.1` HTTP API and stateless Streamable HTTP MCP server.
struct LocalAPISettingsSection: View {
    enum SnippetMode: String, CaseIterable, Identifiable {
        case http
        case mcp

        var id: String { rawValue }
    }

    @EnvironmentObject var store: Store
    @EnvironmentObject var settingsStore: SettingsStore
    @EnvironmentObject var quotaStore: QuotaStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var portInput = ""
    @State private var portValidationError: String?
    @State private var snippetMode: SnippetMode = .mcp
    @State private var copiedSnippet = false

    private var hasUnsavedPortChanges: Bool {
        Self.hasPendingPortChange(portInput: portInput, savedPort: store.quotaSettings.localAPIPort)
    }

    private var canCopySnippet: Bool {
        Self.isSnippetCopyAvailable(for: store.localAPIServerStatus)
    }

    private var activeOrConfiguredPort: Int {
        store.localAPIServerStatus.activePort ?? store.quotaSettings.localAPIPort
    }

    private var currentSnippet: String {
        switch snippetMode {
        case .http:
            LocalAPISnippets.httpCurlSnippet(port: activeOrConfiguredPort)
        case .mcp:
            LocalAPISnippets.mcpConfigJSON(port: activeOrConfiguredPort)
        }
    }

    var body: some View {
        let isEnabled = store.quotaSettings.localAPIEnabled
        let presentation = Self.statusPresentation(
            for: store.localAPIServerStatus,
            colorScheme: colorScheme
        )
        SettingsGroupCard(L("LOCAL API & MCP")) {
            HStack(spacing: 5) {
                Circle()
                    .fill(presentation.dotColor)
                    .frame(width: 6, height: 6)
                Text(presentation.label)
                    .font(ZType.microMedium.monospacedDigit())
                    .foregroundStyle(presentation.textColor)
                    .lineLimit(1)
            }
        } content: {
            enableToggleRow()
            if isEnabled {
                CardHairline()
                portConfigRow()

                if let warningText = inlineWarningText() {
                    warningBanner(warningText)
                }

                CardHairline()
                clientSetupArea()
            } else if let portValidationError {
                CardHairline()
                portConfigRow()
                warningBanner(portValidationError)
            }
        }
        .animation(ZMotion.micro(reduceMotion: reduceMotion), value: isEnabled)
        .onAppear {
            if portInput.isEmpty {
                portInput = String(store.quotaSettings.localAPIPort)
            }
        }
        .onChange(of: store.quotaSettings.localAPIPort) { newPort in
            portInput = String(newPort)
            portValidationError = nil
        }
        .onChange(of: store.localAPIServerStatus) { newStatus in
            if !Self.isSnippetCopyAvailable(for: newStatus) {
                copiedSnippet = false
            }
        }
    }
}

private extension LocalAPISettingsSection {
    private func enableToggleRow() -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Local HTTP & MCP Server"))
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                Text(L("Read-only access on this Mac for scripts and coding tools"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Toggle("", isOn: Binding(
                get: { store.quotaSettings.localAPIEnabled },
                set: { enabled in
                    handleEnableToggle(enabled)
                }
            ))
            .labelsHidden()
            .toggleStyle(ZSwitchStyle())
            .fixedSize()
        }
        .hoverRowHighlight()
        .accessibilityElement(children: .combine)
    }

    private func handleEnableToggle(_ enabled: Bool) {
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            guard enabled else {
                portValidationError = nil
                store.setLocalAPIEnabled(false)
                return
            }

            switch Self.resolvePortForEnable(
                portInput: portInput,
                savedPort: store.quotaSettings.localAPIPort
            ) {
            case .useExistingPort:
                portValidationError = nil
                store.setLocalAPIEnabled(true)
            case let .applyAndStart(port):
                portValidationError = nil
                portInput = String(port)
                _ = store.setLocalAPIPort(port)
                store.setLocalAPIEnabled(true)
            case .invalidPort:
                portValidationError = L("Port must be between 1024 and 65535.")
            }
        }
    }

    private func portConfigRow() -> some View {
        let isDirty = hasUnsavedPortChanges
        return HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Port"))
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                Text(L("Only accessible on this Mac"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            HStack(spacing: 6) {
                if isDirty {
                    Text(L("Unsaved"))
                        .font(ZType.microSemibold)
                        .foregroundStyle(ZColor.warning(for: colorScheme))
                        .fixedSize()
                }
                portInputField()
                applyPortButton(isDirty: isDirty)
            }
        }
        .hoverRowHighlight()
    }

    private func portInputField() -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return TextField(String(QuotaDisplaySettings.defaultLocalAPIPort), text: $portInput)
            .textFieldStyle(.plain)
            .font(.system(size: 11.5, weight: .regular, design: .monospaced).monospacedDigit())
            .multilineTextAlignment(.trailing)
            .frame(width: 72)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                colorScheme == .dark
                    ? Color.black.opacity(0.32)
                    : Color.primary.opacity(0.05),
                in: shape
            )
            .overlay {
                shape.strokeBorder(
                    Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10),
                    lineWidth: 0.5
                )
            }
            .onSubmit {
                if hasUnsavedPortChanges {
                    applyPortInput()
                }
            }
    }

    private func applyPortButton(isDirty: Bool) -> some View {
        let applyFill: Color = isDirty
            ? Color.accentColor
            : Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06)
        return Button {
            applyPortInput()
        } label: {
            Text(L("Apply"))
                .font(ZType.microSemibold)
                .foregroundStyle(isDirty ? Color.white : Color.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(applyFill, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!isDirty)
        .opacity(isDirty ? 1.0 : 0.6)
    }

    private func clientSetupArea() -> some View {
        let copyEnabled = canCopySnippet
        let unavailableHint = L("Copy is available once the server is running.")
        return VStack(alignment: .leading, spacing: 6) {
            CapsuleSegmentedToggle(
                leftTitle: "HTTP",
                rightTitle: "MCP",
                isRightSelected: Binding(
                    get: { snippetMode == .mcp },
                    set: { isMCP in
                        snippetMode = isMCP ? .mcp : .http
                        copiedSnippet = false
                    }
                )
            )

            MetricWell(horizontalPadding: 10, verticalPadding: 8, cornerRadius: 8) {
                ZStack(alignment: .topTrailing) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(currentSnippet)
                            .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(Color.primary.opacity(copyEnabled ? 0.90 : 0.40))
                            .textSelection(.enabled)
                            .allowsHitTesting(copyEnabled)
                            .padding(.trailing, 54)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    snippetCopyButton(copyEnabled: copyEnabled, unavailableHint: unavailableHint)
                }
            }

            if !copyEnabled {
                Text(unavailableHint)
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func snippetCopyButton(copyEnabled: Bool, unavailableHint: String) -> some View {
        Button {
            guard canCopySnippet else { return }
            store.copyToPasteboard(currentSnippet)
            copiedSnippet = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                copiedSnippet = false
            }
        } label: {
            Text(copiedSnippet ? L("Copied") : L("Copy"))
                .font(ZType.microSemibold)
                .foregroundStyle(
                    copiedSnippet
                        ? ZColor.positive(for: colorScheme)
                        : (copyEnabled ? Color.primary : Color.secondary)
                )
        }
        .buttonStyle(HoverPillButtonStyle(
            horizontalPadding: 8,
            verticalPadding: 3,
            cornerRadius: 999,
            baseOpacity: 0.12
        ))
        .disabled(!copyEnabled)
        .opacity(copyEnabled ? 1.0 : 0.45)
        .help(copyEnabled ? "" : unavailableHint)
        .fixedSize()
    }

    private func warningBanner(_ message: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let tone = ZColor.warning(for: colorScheme)
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(tone)
                .padding(.top, 1)
            Text(message)
                .font(ZType.micro)
                .foregroundStyle(tone)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tone.opacity(colorScheme == .dark ? 0.14 : 0.10), in: shape)
        .overlay {
            shape.strokeBorder(tone.opacity(0.32), lineWidth: 0.5)
        }
    }

    private func applyPortInput() {
        guard let parsed = QuotaDisplaySettings.parseLocalAPIPort(portInput) else {
            portValidationError = L("Port must be between 1024 and 65535.")
            return
        }
        portValidationError = nil
        portInput = String(parsed)
        _ = store.setLocalAPIPort(parsed)
    }

    private func inlineWarningText() -> String? {
        if let portValidationError {
            return portValidationError
        }
        switch store.localAPIServerStatus {
        case let .portConflict(port):
            return String(
                format: L("Port %d is already in use on 127.0.0.1. Enter another port and click Apply."),
                port
            )
        case let .failed(port, message):
            return String(
                format: L("Could not start local API on port %d (%@)."),
                port,
                message
            )
        case .stopped, .starting, .listening:
            return nil
        }
    }
}
