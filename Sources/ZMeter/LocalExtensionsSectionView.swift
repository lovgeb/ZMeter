import SwiftUI
import ZMeterCore

/// Discovered local extensions list and Keychain-backed secret editor for Settings.
struct LocalExtensionsSectionView: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme

    @State private var extensionInputs: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("LOCAL EXTENSIONS"))
                .font(ZType.microSemibold)
                .foregroundStyle(.secondary)
                .padding(.top, 2)

            if store.discoveredExtensions.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("No local extensions found"))
                        .font(ZType.captionMedium)
                        .foregroundStyle(.secondary)
                    Text(L("Drop manifest.json + script in ~/.config/zmeter/extensions/"))
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            } else {
                ForEach(store.discoveredExtensions) { ext in
                    extensionCard(for: ext)
                }
            }
        }
    }

    private func extensionCard(for ext: DiscoveredExtension) -> some View {
        let cardShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let health = store.extensionHealth(for: ext.id)

        return VStack(alignment: .leading, spacing: 6) {
            extensionHeaderRow(for: ext, health: health)

            if let validationError = ext.validationError {
                CredentialStatusNoticeView(notice: Store.QuotaStatusNotice(kind: .error, message: validationError))
            } else if let health, health.status == .failed, ext.isEnabled {
                let rawMessage = health.message ?? health.summaryText()
                CredentialStatusNoticeView(
                    notice: Store.QuotaStatusNotice(kind: .error, message: ZMeterLogger.redact(rawMessage))
                )
            }

            if let manifest = ext.manifest, !manifest.secrets.isEmpty, ext.isValid {
                ForEach(manifest.secrets) { secret in
                    extensionSecretEditor(extensionID: manifest.id, secret: secret)
                }
            }

            if let notice = store.extensionStatusNotices[ext.id] {
                CredentialStatusNoticeView(notice: notice)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.04 : 0.03), in: cardShape)
        .overlay {
            cardShape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.07), lineWidth: 0.5)
        }
    }

    private func extensionHeaderRow(for ext: DiscoveredExtension, health: SourceHealth?) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text(ext.displayName)
                .font(ZType.rowTitleBold)
                .foregroundStyle(ext.isEnabled ? .primary : .secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            extensionStatusBadge(for: ext, health: health)
            Toggle("", isOn: Binding(
                get: { ext.isEnabled },
                set: { store.setExtensionEnabled($0, extensionID: ext.id) }
            ))
            .labelsHidden()
            .toggleStyle(ZSwitchStyle())
            .disabled(!ext.isValid)
            .fixedSize()
        }
    }

    @ViewBuilder
    private func extensionStatusBadge(for ext: DiscoveredExtension, health: SourceHealth?) -> some View {
        if !ext.isValid {
            Text(L("Invalid manifest"))
                .font(ZType.microMedium)
                .foregroundStyle(ZColor.critical(for: colorScheme))
                .lineLimit(1)
        } else if !ext.isEnabled {
            Text(L("Disabled"))
                .font(ZType.microMedium)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else if health?.status == .healthy {
            HStack(spacing: 3) {
                Circle()
                    .fill(ZColor.positive(for: colorScheme))
                    .frame(width: 5.5, height: 5.5)
                Text(L("Ready"))
                    .font(ZType.microMedium)
                    .foregroundStyle(ZColor.positive(for: colorScheme))
                    .lineLimit(1)
            }
        }
    }

    private func extensionSecretEditor(extensionID: String, secret: ExtensionSecretDescriptor) -> some View {
        let slotKey = Store.extensionSecretKey(extensionID: extensionID, secretID: secret.id)
        let inputValue = extensionInputs[slotKey] ?? ""
        let trimmed = inputValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = store.extensionSecretSource(extensionID: extensionID, secretID: secret.id)
        let hasKeychain = store.hasKeychainExtensionSecret(extensionID: extensionID, secretID: secret.id)
        let isTesting = store.isTestingKeyTarget("ext:\(extensionID):\(secret.id)")
        let canSave = !trimmed.isEmpty && !store.isTestingAPIKey
        let canClear = (hasKeychain || !inputValue.isEmpty) && !store.isTestingAPIKey
        let placeholder = hasKeychain
            ? L("Saved in Keychain — enter to replace")
            : String(format: L("Enter %@"), secret.label)

        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 4) {
                Text(secret.label)
                    .font(ZType.captionMedium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if secret.required {
                    Text(L("Required"))
                        .font(ZType.micro)
                        .foregroundStyle(ZColor.warning(for: colorScheme))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                KeySourceBadgeView(source: source)
            }
            KeychainSecretFieldView(
                placeholder: placeholder,
                text: Binding(
                    get: { extensionInputs[slotKey] ?? "" },
                    set: { extensionInputs[slotKey] = $0 }
                ),
                onSubmit: {
                    guard canSave else { return }
                    submitExtensionSecret(extensionID: extensionID, secretID: secret.id, slotKey: slotKey)
                }
            )
            KeychainActionRowView(
                isTesting: isTesting,
                canSave: canSave,
                canClear: canClear,
                onSave: { submitExtensionSecret(extensionID: extensionID, secretID: secret.id, slotKey: slotKey) },
                onClear: {
                    extensionInputs[slotKey] = ""
                    if hasKeychain {
                        store.clearSavedExtensionSecret(extensionID: extensionID, secretID: secret.id)
                    }
                }
            )
        }
    }

    private func submitExtensionSecret(extensionID: String, secretID: String, slotKey: String) {
        let value = (extensionInputs[slotKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        Task { @MainActor in
            let saved = await store.saveAndTestExtensionSecret(value, extensionID: extensionID, secretID: secretID)
            if saved, (extensionInputs[slotKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == value {
                extensionInputs[slotKey] = ""
            }
        }
    }
}
