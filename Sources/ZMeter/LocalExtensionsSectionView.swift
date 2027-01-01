import SwiftUI
import ZMeterCore

/// Discovered local extensions list and Keychain-backed secret editor for Settings (`Advanced` tab).
struct LocalExtensionsSectionView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var settingsStore: SettingsStore
    @EnvironmentObject var quotaStore: QuotaStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var isHighlighted: Bool = false

    @State private var userExpandedOverride: Bool?

    nonisolated static func collapsedSummaryTitle(count: Int, chinese: Bool = prefersChinese) -> String {
        if chinese {
            return "\(count) 个扩展"
        }
        return count == 1 ? "1 extension" : "\(count) extensions"
    }

    private var hasActiveError: Bool {
        store.discoveredExtensions.contains { ext in
            if ext.validationError != nil {
                return true
            }
            if ext.isEnabled, store.extensionHealth(for: ext.id)?.status == .failed {
                return true
            }
            if store.extensionStatusNotices[ext.id]?.kind == .error {
                return true
            }
            return false
        }
    }

    private var hasUnsavedDraft: Bool {
        store.hasUnsavedExtensionSecretDrafts
    }

    private var defaultExpanded: Bool {
        store.discoveredExtensions.contains(where: \.isEnabled)
            || hasActiveError
            || hasUnsavedDraft
            || isHighlighted
    }

    private var isExpanded: Bool {
        userExpandedOverride ?? defaultExpanded
    }

    private var shouldAutoExpand: Bool {
        hasActiveError || hasUnsavedDraft || isHighlighted
    }

    var body: some View {
        let expandedBinding = Binding<Bool>(
            get: { isExpanded },
            set: { userExpandedOverride = $0 }
        )
        SettingsGroupCard(
            L("LOCAL EXTENSIONS"),
            isHighlighted: isHighlighted,
            isExpanded: expandedBinding
        ) {
            HStack(spacing: 5) {
                if hasUnsavedDraft {
                    unsavedDraftDot
                }
                Text(Self.collapsedSummaryTitle(count: store.discoveredExtensions.count))
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(hasActiveError ? ZColor.warning(for: colorScheme) : .secondary)
                    .lineLimit(1)
            }
        } content: {
            extensionsActionRow
            if store.discoveredExtensions.isEmpty {
                CardHairline()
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
                CardHairline()
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(store.discoveredExtensions.enumerated()), id: \.element.id) { index, ext in
                        if index > 0 { CardHairline() }
                        extensionCard(for: ext)
                    }
                }
            }
        }
        .onChange(of: shouldAutoExpand) { autoExpand in
            if autoExpand {
                userExpandedOverride = true
            }
        }
    }
}

private extension LocalExtensionsSectionView {
    var extensionsActionRow: some View {
        HStack(alignment: .center, spacing: 6) {
            Text(L("Manage local manifest plugins"))
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                store.reloadExtensions()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(
                HoverPillButtonStyle(
                    horizontalPadding: 5,
                    verticalPadding: 2.5,
                    cornerRadius: 999,
                    baseOpacity: 0.07
                )
            )
            .accessibleIconButton(L("Reload local extensions"))

            Button {
                store.openExtensionsFolder()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "folder")
                        .font(.system(size: 9.5, weight: .medium))
                    Text(L("Extensions"))
                        .font(ZType.microMedium)
                        .lineLimit(1)
                }
                .foregroundStyle(.primary)
            }
            .buttonStyle(
                HoverPillButtonStyle(
                    horizontalPadding: 7,
                    verticalPadding: 2.5,
                    cornerRadius: 999,
                    baseOpacity: 0.08
                )
            )
            .help(L("Open Extensions Folder"))
        }
    }

    private func extensionCard(for ext: DiscoveredExtension) -> some View {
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
        .padding(.vertical, 2)
    }

    private func extensionHeaderRow(for ext: DiscoveredExtension, health: SourceHealth?) -> some View {
        let hasUnsavedDraft = hasUnsavedDraft(for: ext)
        return HStack(alignment: .center, spacing: 6) {
            Text(ext.displayName)
                .font(ZType.rowTitleBold)
                .foregroundStyle(ext.isEnabled ? .primary : .secondary)
                .lineLimit(1)
            if hasUnsavedDraft {
                unsavedDraftDot
            }
            Spacer(minLength: 4)
            extensionStatusBadge(for: ext, health: health)
            Toggle("", isOn: Binding(
                get: { ext.isEnabled },
                set: { store.setExtensionEnabled($0, extensionID: ext.id) }
            ))
            .accessibleLabeledControl(ext.displayName)
            .toggleStyle(ZSwitchStyle())
            .disabled(!ext.isValid)
            .fixedSize()
        }
        .animation(ZMotion.micro(reduceMotion: reduceMotion), value: hasUnsavedDraft)
    }

    private func hasUnsavedDraft(for ext: DiscoveredExtension) -> Bool {
        guard let manifest = ext.manifest, ext.isValid else { return false }
        return manifest.secrets.contains { secret in
            store.hasUnsavedExtensionSecretDraft(extensionID: manifest.id, secretID: secret.id)
        }
    }

    private var unsavedDraftDot: some View {
        Circle()
            .fill(ZColor.warning(for: colorScheme))
            .frame(width: 5.5, height: 5.5)
            .help(L("Unsaved draft"))
            .accessibilityLabel(L("Unsaved draft"))
            .transition(ZMotion.shouldReduce(reduceMotion) ? .identity : .opacity)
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
        let inputValue = store.extensionSecretDraft(forSlotKey: slotKey)
        let trimmed = inputValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasDraft = !inputValue.isEmpty
        let hasKeychain = store.hasKeychainExtensionSecret(extensionID: extensionID, secretID: secret.id)
        let keychainDisabled = store.isKeychainAccessDisabled
        let canSave = !trimmed.isEmpty && !store.isTestingAPIKey && !keychainDisabled
        let placeholder = hasKeychain
            ? L("Saved in Keychain — enter to replace")
            : String(format: L("Enter %@"), secret.label)

        return VStack(alignment: .leading, spacing: 5) {
            extensionSecretHeader(extensionID: extensionID, secret: secret)
            KeychainSecretFieldView(
                placeholder: placeholder,
                text: Binding(
                    get: { store.extensionSecretDraft(forSlotKey: slotKey) },
                    set: { store.setExtensionSecretDraft($0, forSlotKey: slotKey) }
                ),
                isDisabled: keychainDisabled,
                onSubmit: {
                    guard canSave else { return }
                    submitExtensionSecret(extensionID: extensionID, secretID: secret.id, slotKey: slotKey)
                }
            )
            KeychainActionRowView(
                isTesting: store.isTestingKeyTarget("ext:\(extensionID):\(secret.id)"),
                canSave: canSave,
                hasDraft: hasDraft,
                canDiscard: hasDraft && !store.isTestingAPIKey,
                hasSavedKey: hasKeychain,
                canRemoveSavedKey: hasKeychain && !store.isTestingAPIKey && !keychainDisabled,
                onSave: { submitExtensionSecret(extensionID: extensionID, secretID: secret.id, slotKey: slotKey) },
                onDiscard: { store.clearExtensionSecretDraft(forSlotKey: slotKey) },
                onRemoveSavedKey: {
                    store.clearSavedExtensionSecret(extensionID: extensionID, secretID: secret.id)
                }
            )
            if keychainDisabled {
                Text(L("Enable Keychain access above to save keys in macOS Keychain"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func extensionSecretHeader(extensionID: String, secret: ExtensionSecretDescriptor) -> some View {
        let hasUnsavedDraft = store.hasUnsavedExtensionSecretDraft(extensionID: extensionID, secretID: secret.id)
        let source = store.extensionSecretSource(extensionID: extensionID, secretID: secret.id)

        return HStack(alignment: .center, spacing: 4) {
            Text(secret.label)
                .font(ZType.captionMedium)
                .foregroundStyle(.primary)
                .lineLimit(1)
            if hasUnsavedDraft {
                unsavedDraftDot
            }
            if secret.required {
                Text(L("Required"))
                    .font(ZType.micro)
                    .foregroundStyle(ZColor.warning(for: colorScheme))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            KeySourceBadgeView(source: source)
        }
        .animation(ZMotion.micro(reduceMotion: reduceMotion), value: hasUnsavedDraft)
    }

    private func submitExtensionSecret(extensionID: String, secretID: String, slotKey: String) {
        let value = store.extensionSecretDraft(forSlotKey: slotKey).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        Task { @MainActor in
            let saved = await store.saveAndTestExtensionSecret(value, extensionID: extensionID, secretID: secretID)
            if saved,
               store.extensionSecretDraft(forSlotKey: slotKey).trimmingCharacters(in: .whitespacesAndNewlines) == value
            {
                store.clearExtensionSecretDraft(forSlotKey: slotKey)
            }
        }
    }
}
