import SwiftUI
import ZMeterCore

/// Compact capability pill shown on provider rows in Providers & Keys.
struct ProviderCapabilityBadgeView: View {
    @Environment(\.colorScheme) private var colorScheme
    let capability: ProviderRuntimeCapability
    let source: APIKeySource

    var body: some View {
        let label = capability.badgeLabel(source: source)
        let isActive = capability.isActiveBadge(for: source)
        let isReferenceOnly = capability == .referenceOnly
        let positive = ZColor.positive(for: colorScheme)
        let pillShape = Capsule()

        HStack(spacing: 4) {
            if capability.showsActiveDot(for: source) {
                Circle()
                    .fill(positive)
                    .frame(width: 5, height: 5)
            }
            Text(label)
                .font(badgeFont)
                .foregroundStyle(isActive ? positive : Color.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 6.5)
        .padding(.vertical, 2)
        .background(badgeFill(isActive: isActive, isReferenceOnly: isReferenceOnly, positive: positive), in: pillShape)
        .overlay {
            if isReferenceOnly || !isActive {
                pillShape.strokeBorder(
                    Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.11),
                    lineWidth: 0.5
                )
            }
        }
        .help(capability.tooltip(source: source))
        .accessibilityLabel(label)
    }

    private var badgeFont: Font {
        capability.usesMonospacedBadge
            ? .system(size: 9.5, weight: .medium, design: .monospaced)
            : ZType.microMedium
    }

    private func badgeFill(isActive: Bool, isReferenceOnly: Bool, positive: Color) -> Color {
        if isActive {
            return positive.opacity(colorScheme == .dark ? 0.16 : 0.12)
        }
        if isReferenceOnly {
            return colorScheme == .dark ? Color.white.opacity(0.05) : Color.white.opacity(0.75)
        }
        return Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04)
    }
}

/// Inline monospaced `Runtime Env Var` field with live syntax/reserved/conflict validation.
struct ProviderEnvVarFieldView: View {
    @Environment(\.colorScheme) private var colorScheme
    let providerKey: String
    @Binding var text: String
    let validationResult: Result<String?, ProviderEnvVarValidationError>
    let customProviders: [CustomProviderEntry]
    var isDisabled: Bool = false
    let onSubmit: () -> Void

    var body: some View {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let errorMessage = validationErrorMessage

        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 6) {
                Text(trimmed.isEmpty ? L("Runtime Env Var (optional)") : L("Runtime Env Var"))
                    .font(ZType.microMedium)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !trimmed.isEmpty {
                    validationStatusBadge(isValid: errorMessage == nil)
                }
            }

            TextField(ProviderEnvironmentVariableValidator.suggestedPlaceholder(for: providerKey), text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.primary)
                .disabled(isDisabled)
                .onSubmit(onSubmit)
                .padding(.horizontal, 8)
                .padding(.vertical, 5.5)
                .background(
                    Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045),
                    in: shape
                )
                .overlay {
                    shape.strokeBorder(
                        borderColor(hasError: errorMessage != nil),
                        lineWidth: errorMessage != nil ? 0.8 : 0.5
                    )
                }

            if let errorMessage {
                HStack(alignment: .top, spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9.5))
                        .foregroundStyle(ZColor.critical(for: colorScheme))
                        .padding(.top, 1)
                    Text(errorMessage)
                        .font(ZType.micro)
                        .foregroundStyle(ZColor.critical(for: colorScheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .opacity(isDisabled ? 0.6 : 1)
    }

    private var validationErrorMessage: String? {
        if case let .failure(error) = validationResult {
            return error.localizedMessage(customProviders: customProviders)
        }
        return nil
    }

    @ViewBuilder
    private func validationStatusBadge(isValid: Bool) -> some View {
        let tint = isValid ? ZColor.positive(for: colorScheme) : ZColor.critical(for: colorScheme)
        HStack(spacing: 3) {
            Image(systemName: isValid ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 9.5))
            Text(isValid ? L("Valid") : L("Invalid"))
                .font(ZType.microSemibold)
        }
        .foregroundStyle(tint)
    }

    private func borderColor(hasError: Bool) -> Color {
        if hasError {
            return ZColor.critical(for: colorScheme).opacity(0.7)
        }
        return Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.09)
    }
}

/// Neutral amber informational callout for reference-only providers without a runtime consumer.
struct ProviderInfoCalloutView: View {
    @Environment(\.colorScheme) private var colorScheme
    let message: String

    var body: some View {
        let tint = ZColor.warning(for: colorScheme)
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        HStack(alignment: .top, spacing: 5) {
            Image(systemName: "info.circle")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(message)
                .font(ZType.micro)
                .foregroundStyle(tint)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(tint.opacity(colorScheme == .dark ? 0.14 : 0.11), in: shape)
        .overlay {
            shape.strokeBorder(tint.opacity(colorScheme == .dark ? 0.30 : 0.26), lineWidth: 0.5)
        }
    }
}

extension ProvidersAndKeysSectionView {
    func envVarBinding(for key: String) -> Binding<String> {
        Binding(
            get: { store.providerEnvVarDraft(forProvider: key) },
            set: { store.setProviderEnvVarDraft($0, forProvider: key) }
        )
    }

    func envVarValidationResult(for key: String) -> Result<String?, ProviderEnvVarValidationError> {
        store.validateProviderEnvVarDraft(store.providerEnvVarDraft(forProvider: key), forProvider: key)
    }

    func isEnvVarDraftValid(for key: String) -> Bool {
        if case .failure = envVarValidationResult(for: key) {
            return false
        }
        return true
    }

    func providerEnvVarField(for key: String, isDisabled: Bool, onSubmit: @escaping () -> Void) -> some View {
        ProviderEnvVarFieldView(
            providerKey: key,
            text: envVarBinding(for: key),
            validationResult: envVarValidationResult(for: key),
            customProviders: store.quotaSettings.customProviders,
            isDisabled: isDisabled,
            onSubmit: onSubmit
        )
    }

    @ViewBuilder
    func referenceOnlyGuidance(for item: ProviderListItem, hasKeychain: Bool) -> some View {
        let capability = store.runtimeCapability(forProvider: item.key)
        if capability == .referenceOnly, store.statusNotice(forProvider: item.key) == nil {
            if hasKeychain {
                ProviderInfoCalloutView(
                    message: L("Saved in Keychain (not wired to runtime. Add an env var to inject into tokscale).")
                )
            } else {
                Text(L("Not wired to runtime. Add an env var above to inject a Keychain key into tokscale."))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    func submitUnmappedProviderKeyOrEnvVar(for item: ProviderListItem) {
        let key = item.key
        guard isEnvVarDraftValid(for: key) else { return }
        let rawAPIKey = store.providerKeyDraft(forProvider: key).trimmingCharacters(in: .whitespacesAndNewlines)
        let rawEnvVar = store.providerEnvVarDraft(forProvider: key)
        guard !rawAPIKey.isEmpty || store.hasUnsavedProviderEnvVarDraft(forProvider: key) else { return }
        Task { @MainActor in
            let saved = await store.saveUnmappedProviderConfiguration(
                forProvider: key,
                rawAPIKey: rawAPIKey,
                rawEnvVar: rawEnvVar
            )
            if saved, !rawAPIKey.isEmpty,
               store.providerKeyDraft(forProvider: key).trimmingCharacters(in: .whitespacesAndNewlines) == rawAPIKey
            {
                store.clearProviderKeyDraft(forProvider: key)
            }
        }
    }

    func providerActionRow(
        for item: ProviderListItem,
        inputValue: String,
        trimmedDraft: String,
        hasKeychain: Bool,
        onRemove: (() -> Void)?
    ) -> some View {
        let key = item.key
        let supportsCustomEnv = store.runtimeCapability(forProvider: key).supportsCustomEnvVarConfiguration
        let hasEnvVarDraft = supportsCustomEnv && store.hasUnsavedProviderEnvVarDraft(forProvider: key)
        let envVarValid = !supportsCustomEnv || isEnvVarDraftValid(for: key)
        let hasDraft = !inputValue.isEmpty || hasEnvVarDraft
        let hasNonEmptyDraft = !trimmedDraft.isEmpty
        let supportsProbe = ProviderConnectionProbe.supportsConnectionProbe(for: key)
        let source = store.keySource(forProvider: key)
        let keychainDisabled = store.isKeychainAccessDisabled
        let hasAPIKeyCredential = hasKeychain || source == .environment || source == .localConfig
        let canTest = supportsProbe && (hasNonEmptyDraft || hasAPIKeyCredential) && !store.isTestingAPIKey
        let canSave = ((hasNonEmptyDraft && !keychainDisabled) || hasEnvVarDraft)
            && envVarValid && !store.isTestingAPIKey

        let isZed = key == "zed"
        let canImportZed = isZed && !keychainDisabled && !store.isTestingAPIKey

        return KeychainActionRowView(
            saveTitle: supportsProbe ? L("Save & Test") : L("Save"),
            isTesting: store.isTestingKeyTarget("provider:\(key)"),
            canSave: canSave,
            hasDraft: hasDraft,
            canDiscard: hasDraft && !store.isTestingAPIKey,
            hasSavedKey: hasKeychain,
            canRemoveSavedKey: hasKeychain && !store.isTestingAPIKey && !keychainDisabled,
            onSave: { handleProviderSave(for: item, supportsCustomEnv: supportsCustomEnv) },
            onDiscard: {
                store.clearProviderKeyDraft(forProvider: key)
                if supportsCustomEnv {
                    store.clearProviderEnvVarDraft(forProvider: key)
                }
            },
            onRemoveSavedKey: { store.clearSavedAPIKey(forProvider: key) },
            secondaryActionTitle: isZed ? L("Import from Zed") : nil,
            canRunSecondaryAction: canImportZed,
            isRunningSecondaryAction: store.isTestingKeyTarget("provider-import:zed"),
            onSecondaryAction: isZed ? { store.importZedCredentialFromKeychain() } : nil,
            testTitle: hasNonEmptyDraft ? L("Test draft") : L("Test"),
            canTest: canTest,
            isTestingConnection: store.isTestingKeyTarget("provider-test:\(key)"),
            onTest: providerTestAction(
                for: key,
                supportsProbe: supportsProbe,
                overrideAPIKey: hasNonEmptyDraft ? trimmedDraft : nil
            ),
            onRemove: onRemove
        )
    }

    private func handleProviderSave(for item: ProviderListItem, supportsCustomEnv: Bool) {
        if supportsCustomEnv {
            submitUnmappedProviderKeyOrEnvVar(for: item)
        } else {
            submitProviderKeyFromCapabilityControls(for: item)
        }
    }

    private func providerTestAction(
        for key: String,
        supportsProbe: Bool,
        overrideAPIKey: String?
    ) -> (() -> Void)? {
        guard supportsProbe else { return nil }
        return {
            store.testProviderConnection(
                forProvider: key,
                authMode: .apiKey,
                overrideAPIKey: overrideAPIKey
            )
        }
    }
}
