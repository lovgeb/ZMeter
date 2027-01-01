import SwiftUI
import ZMeterCore

/// Compact General settings row for configuring a machine-local HTTP, HTTPS, or SOCKS5 network proxy.
struct NetworkProxySettingsRow: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme

    @State private var proxyInput = ""
    @State private var validationError: String?

    private var savedProxyURL: String {
        store.quotaSettings.networkProxyURL ?? ""
    }

    private var trimmedInput: String {
        proxyInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasPendingChanges: Bool {
        trimmedInput != savedProxyURL
    }

    private var canClear: Bool {
        !savedProxyURL.isEmpty || !trimmedInput.isEmpty || validationError != nil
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

            HStack(alignment: .center, spacing: 6) {
                proxyTextField()
                applyButton()
                clearButton()
            }

            if let validationError {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(ZColor.warning(for: colorScheme))
                        .padding(.top, 1)
                    Text(validationError)
                        .font(ZType.micro)
                        .foregroundStyle(ZColor.warning(for: colorScheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(L("Optional HTTP, HTTPS, or SOCKS5 proxy; local addresses bypass automatically"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear {
            proxyInput = savedProxyURL
        }
        .onChange(of: store.quotaSettings.networkProxyURL) { newValue in
            let next = newValue ?? ""
            if proxyInput != next {
                proxyInput = next
            }
            validationError = nil
        }
    }

    private func proxyTextField() -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return TextField("http://127.0.0.1:7890", text: $proxyInput)
            .textFieldStyle(.plain)
            .font(.system(size: 11, weight: .regular, design: .monospaced))
            .frame(maxWidth: .infinity)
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
                    validationError != nil
                        ? ZColor.warning(for: colorScheme).opacity(0.65)
                        : Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10),
                    lineWidth: validationError != nil ? 0.75 : 0.5
                )
            }
            .onChange(of: proxyInput) { _ in
                if validationError != nil {
                    validationError = nil
                }
            }
            .onSubmit {
                applyProxyInput()
            }
            .accessibilityLabel(L("Network proxy"))
    }

    private func applyButton() -> some View {
        let isDirty = hasPendingChanges
        let fill: Color = isDirty
            ? Color.accentColor
            : Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06)
        return Button {
            applyProxyInput()
        } label: {
            Text(L("Apply"))
                .font(ZType.microSemibold)
                .foregroundStyle(isDirty ? Color.white : Color.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(fill, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!isDirty)
        .opacity(isDirty ? 1.0 : 0.6)
    }

    private func clearButton() -> some View {
        Button {
            clearProxyInput()
        } label: {
            Text(L("Clear"))
                .font(ZType.microSemibold)
                .foregroundStyle(canClear ? Color.primary.opacity(0.85) : Color.secondary)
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

    private func applyProxyInput() {
        switch store.setNetworkProxyURL(proxyInput) {
        case let .success(normalized):
            proxyInput = normalized ?? ""
            validationError = nil
        case let .failure(error):
            validationError = error.localizedDescription()
        }
    }

    private func clearProxyInput() {
        proxyInput = ""
        validationError = nil
        _ = store.setNetworkProxyURL(nil)
    }
}
