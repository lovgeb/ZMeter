import AppKit
import SwiftUI
import ZMeterCore

/// `LOCAL API & MCP` section rendered inside Settings (`CLI` tab) allowing users to opt in
/// to the read-only `127.0.0.1` HTTP API and stateless Streamable HTTP MCP server.
struct LocalAPISettingsSection: View {
    enum SnippetMode: String, CaseIterable, Identifiable {
        case http
        case mcp

        var id: String { rawValue }
    }

    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var portInput = ""
    @State private var portValidationError: String?
    @State private var snippetMode: SnippetMode = .mcp
    @State private var copiedSnippet = false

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
        VStack(alignment: .leading, spacing: 9) {
            headerRow()
            enableToggleRow()
            portConfigRow()

            if let warningText = inlineWarningText() {
                warningBanner(warningText)
            }

            clientSetupArea()
        }
        .onAppear {
            if portInput.isEmpty {
                portInput = String(store.quotaSettings.localAPIPort)
            }
        }
        .onChange(of: store.quotaSettings.localAPIPort) { newPort in
            portInput = String(newPort)
            portValidationError = nil
        }
    }
}

private extension LocalAPISettingsSection {
    func headerRow() -> some View {
        let presentation = statusPresentation()
        return HStack(alignment: .center, spacing: 6) {
            Text(L("LOCAL API & MCP"))
                .font(ZType.microSemibold)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            HStack(spacing: 5) {
                Circle()
                    .fill(presentation.dotColor)
                    .frame(width: 6, height: 6)
                Text(presentation.label)
                    .font(ZType.microMedium.monospacedDigit())
                    .foregroundStyle(presentation.textColor)
                    .lineLimit(1)
            }
        }
    }

    private func enableToggleRow() -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Local HTTP & MCP Server"))
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                Text(L("Read-only loopback API for scripts and coding agents"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Toggle("", isOn: Binding(
                get: { store.quotaSettings.localAPIEnabled },
                set: { enabled in
                    withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                        portValidationError = nil
                        store.setLocalAPIEnabled(enabled)
                    }
                }
            ))
            .labelsHidden()
            .toggleStyle(ZSwitchStyle())
            .fixedSize()
        }
        .hoverRowHighlight()
        .accessibilityElement(children: .combine)
    }

    private func portConfigRow() -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Loopback Port"))
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                Text(L("Bound strictly to 127.0.0.1"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            HStack(spacing: 6) {
                TextField(String(QuotaDisplaySettings.defaultLocalAPIPort), text: $portInput)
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
                        applyPortInput()
                    }

                Button {
                    applyPortInput()
                } label: {
                    Text(L("Apply"))
                        .font(ZType.microSemibold)
                        .foregroundStyle(.primary)
                }
                .buttonStyle(HoverPillButtonStyle(
                    horizontalPadding: 9,
                    verticalPadding: 4,
                    cornerRadius: 999,
                    baseOpacity: 0.10
                ))
            }
        }
        .hoverRowHighlight()
    }

    private func clientSetupArea() -> some View {
        VStack(alignment: .leading, spacing: 6) {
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
                            .foregroundStyle(Color.primary.opacity(0.90))
                            .textSelection(.enabled)
                            .padding(.trailing, 54)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Button {
                        store.copyToPasteboard(currentSnippet)
                        copiedSnippet = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copiedSnippet = false
                        }
                    } label: {
                        Text(copiedSnippet ? L("Copied") : L("Copy"))
                            .font(ZType.microSemibold)
                            .foregroundStyle(
                                copiedSnippet ? ZColor.positive(for: colorScheme) : Color.primary
                            )
                    }
                    .buttonStyle(HoverPillButtonStyle(
                        horizontalPadding: 8,
                        verticalPadding: 3,
                        cornerRadius: 999,
                        baseOpacity: 0.12
                    ))
                    .fixedSize()
                }
            }
        }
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

    private struct StatusPresentation {
        let label: String
        let dotColor: Color
        let textColor: Color
    }

    private func statusPresentation() -> StatusPresentation {
        switch store.localAPIServerStatus {
        case let .listening(port):
            let positive = ZColor.positive(for: colorScheme)
            return StatusPresentation(
                label: "\(L("Listening")) · 127.0.0.1:\(port)",
                dotColor: positive,
                textColor: positive
            )
        case let .starting(port):
            return StatusPresentation(
                label: "\(L("Starting")) · 127.0.0.1:\(port)",
                dotColor: Color.secondary.opacity(0.6),
                textColor: .secondary
            )
        case let .portConflict(port):
            let warning = ZColor.warning(for: colorScheme)
            return StatusPresentation(
                label: String(format: L("Port %d in use"), port),
                dotColor: warning,
                textColor: warning
            )
        case let .failed(port, _):
            let critical = ZColor.critical(for: colorScheme)
            return StatusPresentation(
                label: "\(L("Error")) · :\(port)",
                dotColor: critical,
                textColor: critical
            )
        case .stopped:
            return StatusPresentation(
                label: L("Stopped"),
                dotColor: Color.secondary.opacity(0.45),
                textColor: .secondary
            )
        }
    }
}
