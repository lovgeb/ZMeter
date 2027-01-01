import SwiftUI
import ZMeterCore

/// Inline declarative HTTPS JSON endpoint editor for a custom provider card.
/// Matches the compact macOS Settings visual language of `ProvidersAndKeysSectionView`.
struct CustomProviderEndpointEditorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var draft: CustomProviderEndpointDraft
    var isDisabled: Bool = false
    let onSubmit: () -> Void

    private var fieldBackground: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045)
    }

    private var fieldBorder: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.09)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(L("Quota Endpoint"))
                .font(ZType.captionSemibold)
                .foregroundStyle(.primary)

            presetPickerRow
            endpointURLField
            authAndCurrencyRow

            if draft.authHeaderPreset == .custom {
                customAuthHeaderRow
            }
            if draft.currencyOption == .jsonPath {
                currencyPathField
            }

            primaryPathsRow
            usedPathField
            loopbackToggleRow
        }
        .opacity(isDisabled ? 0.6 : 1)
        .disabled(isDisabled)
    }

    private var presetPickerRow: some View {
        labeledField(L("Preset")) {
            Picker("", selection: presetBinding) {
                ForEach(CustomProviderEndpointPreset.allCases) { preset in
                    Text(preset.displayTitle()).tag(preset)
                }
            }
            .accessibleLabeledControl(L("Preset"))
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(fieldBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(fieldBorder, lineWidth: 0.5)
            }
        }
    }

    private var endpointURLField: some View {
        labeledField(L("Endpoint URL")) {
            monospacedTextField(
                placeholder: "https://gateway.example.com/v1/credits",
                text: $draft.urlString
            )
        }
    }

    private var authAndCurrencyRow: some View {
        HStack(alignment: .top, spacing: 8) {
            labeledField(L("Auth Header")) {
                Picker("", selection: $draft.authHeaderPreset) {
                    ForEach(CustomEndpointAuthHeaderPreset.allCases) { option in
                        Text(option.displayTitle()).tag(option)
                    }
                }
                .accessibleLabeledControl(L("Auth Header"))
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(fieldBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(fieldBorder, lineWidth: 0.5)
                }
            }

            labeledField(L("Currency")) {
                Picker("", selection: $draft.currencyOption) {
                    ForEach(CustomEndpointCurrencyOption.allCases) { option in
                        Text(option.displayTitle()).tag(option)
                    }
                }
                .accessibleLabeledControl(L("Currency"))
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(fieldBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(fieldBorder, lineWidth: 0.5)
                }
            }
            .frame(width: 96)
        }
    }

    private var customAuthHeaderRow: some View {
        HStack(alignment: .top, spacing: 8) {
            labeledField(L("Header Name")) {
                monospacedTextField(placeholder: "Authorization", text: $draft.customAuthHeaderName)
            }
            labeledField(L("Header Prefix")) {
                monospacedTextField(placeholder: L("Bearer (optional)"), text: $draft.customAuthHeaderPrefix)
            }
        }
    }

    private var currencyPathField: some View {
        labeledField(L("Currency Path")) {
            monospacedTextField(placeholder: "data.currency", text: $draft.currencyPath)
        }
    }

    private var primaryPathsRow: some View {
        HStack(alignment: .top, spacing: 8) {
            labeledField(L("Remaining Path")) {
                monospacedTextField(placeholder: "data.remaining_usd", text: $draft.remainingPath)
            }
            labeledField(L("Limit Path")) {
                monospacedTextField(placeholder: "data.limit_usd", text: $draft.limitPath)
            }
        }
    }

    private var usedPathField: some View {
        labeledField(L("Used Path (optional)")) {
            monospacedTextField(placeholder: "data.used_usd", text: $draft.usedPath)
        }
    }

    private var loopbackToggleRow: some View {
        Toggle(isOn: $draft.allowLoopbackHTTP) {
            Text(L("Allow local HTTP (localhost / 127.0.0.1)"))
                .font(ZType.micro)
                .foregroundStyle(.secondary)
        }
        .toggleStyle(.switch)
        .controlSize(.mini)
        .padding(.top, 1)
    }

    private var presetBinding: Binding<CustomProviderEndpointPreset> {
        Binding(
            get: { draft.preset },
            set: { nextPreset in
                var updated = draft
                updated.applyPreset(nextPreset)
                draft = updated
            }
        )
    }

    private func labeledField(
        _ title: String,
        @ViewBuilder content: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(ZType.microMedium)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func monospacedTextField(placeholder: String, text: Binding<String>) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.primary)
            .onSubmit(onSubmit)
            .padding(.horizontal, 8)
            .padding(.vertical, 5.5)
            .background(fieldBackground, in: shape)
            .overlay {
                shape.strokeBorder(fieldBorder, lineWidth: 0.5)
            }
    }
}

struct CustomProviderVerifiedNoticeView: View {
    @Environment(\.colorScheme) private var colorScheme
    let notice: Store.QuotaStatusNotice

    var body: some View {
        if notice.kind == .success {
            let positive = ZColor.positive(for: colorScheme)
            let bannerShape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            HStack(alignment: .center, spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(positive)
                Text(notice.message)
                    .font(ZType.microMedium)
                    .foregroundStyle(positive)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(positive.opacity(colorScheme == .dark ? 0.14 : 0.10), in: bannerShape)
            .overlay {
                bannerShape.strokeBorder(positive.opacity(colorScheme == .dark ? 0.30 : 0.24), lineWidth: 0.5)
            }
        } else {
            CredentialStatusNoticeView(notice: notice)
        }
    }
}

extension ProvidersAndKeysSectionView {
    func customProviderAPIKeyEditorControls(
        for item: ProviderListItem,
        onRemove: (() -> Void)?
    ) -> some View {
        let key = item.key
        let binding = Binding(
            get: { store.providerKeyDraft(forProvider: key) },
            set: { store.setProviderKeyDraft($0, forProvider: key) }
        )
        let inputValue = binding.wrappedValue
        let trimmedDraft = inputValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasKeychain = store.hasKeychainKey(forProvider: key)
        let keychainDisabled = store.isKeychainAccessDisabled
        let hasEndpointDraft = store.hasUnsavedCustomEndpointDraft(forProvider: key)
        let hasEnvVarDraft = store.hasUnsavedProviderEnvVarDraft(forProvider: key)
        let envVarValid = isEnvVarDraftValid(for: key)
        let canSave = ((!trimmedDraft.isEmpty && !keychainDisabled) || hasEndpointDraft || hasEnvVarDraft)
            && envVarValid && !store.isTestingAPIKey
        let placeholder = hasKeychain ? L("Saved in Keychain — enter to replace") : item.inputPlaceholder

        return VStack(alignment: .leading, spacing: 7) {
            providerEnvVarField(for: key, isDisabled: store.isTestingAPIKey) {
                guard canSave else { return }
                submitCustomProviderConfiguration(for: item)
            }
            Text(L("API Key"))
                .font(ZType.microMedium)
                .foregroundStyle(.secondary)
            KeychainSecretFieldView(placeholder: placeholder, text: binding, isDisabled: keychainDisabled) {
                guard canSave else { return }
                submitCustomProviderConfiguration(for: item)
            }
            customProviderEndpointSection(for: item, canSave: canSave)
            customProviderActionRow(
                for: item,
                inputValue: inputValue,
                trimmedDraft: trimmedDraft,
                hasKeychain: hasKeychain,
                onRemove: onRemove
            )
            referenceOnlyGuidance(for: item, hasKeychain: hasKeychain)
            if keychainDisabled {
                keychainDisabledNotice()
            }
        }
    }

    func customEndpointBinding(for key: String) -> Binding<CustomProviderEndpointDraft> {
        Binding(
            get: { store.customEndpointDraft(forProvider: key) },
            set: { store.setCustomEndpointDraft($0, forProvider: key) }
        )
    }

    @ViewBuilder
    func customProviderEndpointSection(for item: ProviderListItem, canSave: Bool) -> some View {
        CardHairline()
            .padding(.vertical, 1)
        CustomProviderEndpointEditorView(
            draft: customEndpointBinding(for: item.key),
            isDisabled: store.isTestingAPIKey
        ) {
            guard canSave else { return }
            submitCustomProviderConfiguration(for: item)
        }
        if let notice = store.statusNotice(forProvider: item.key) {
            CustomProviderVerifiedNoticeView(notice: notice)
        }
    }

    func customProviderActionRow(
        for item: ProviderListItem,
        inputValue: String,
        trimmedDraft: String,
        hasKeychain: Bool,
        onRemove: (() -> Void)?
    ) -> some View {
        let key = item.key
        let hasKeyDraft = !inputValue.isEmpty
        let hasNonEmptyDraft = !trimmedDraft.isEmpty
        let endpointDraft = store.customEndpointDraft(forProvider: key)
        let hasEndpointDraft = store.hasUnsavedCustomEndpointDraft(forProvider: key)
        let hasEnvVarDraft = store.hasUnsavedProviderEnvVarDraft(forProvider: key)
        let envVarValid = isEnvVarDraftValid(for: key)
        let hasAnyDraft = hasKeyDraft || hasEndpointDraft || hasEnvVarDraft
        let supportsProbe = endpointDraft.isConfiguredForPolling
        let source = store.keySource(forProvider: key)
        let keychainDisabled = store.isKeychainAccessDisabled
        let hasAPIKeyCredential = hasKeychain || source == .environment || source == .localConfig
        let canTest = supportsProbe && (hasNonEmptyDraft || hasAPIKeyCredential) && !store.isTestingAPIKey
        let canSave = ((hasNonEmptyDraft && !keychainDisabled) || hasEndpointDraft || hasEnvVarDraft)
            && envVarValid && !store.isTestingAPIKey

        return KeychainActionRowView(
            saveTitle: supportsProbe ? L("Save & Test") : L("Save"),
            isTesting: store.isTestingKeyTarget("provider:\(key)"),
            canSave: canSave,
            hasDraft: hasAnyDraft,
            canDiscard: hasAnyDraft && !store.isTestingAPIKey,
            hasSavedKey: hasKeychain,
            canRemoveSavedKey: hasKeychain && !store.isTestingAPIKey && !keychainDisabled,
            onSave: { submitCustomProviderConfiguration(for: item) },
            onDiscard: {
                store.clearProviderKeyDraft(forProvider: key)
                store.clearCustomEndpointDraft(forProvider: key)
                store.clearProviderEnvVarDraft(forProvider: key)
            },
            onRemoveSavedKey: { store.clearSavedAPIKey(forProvider: key) },
            testTitle: (hasNonEmptyDraft || hasEndpointDraft) ? L("Test draft") : L("Test"),
            canTest: canTest,
            isTestingConnection: store.isTestingKeyTarget("provider-test:\(key)"),
            onTest: supportsProbe
                ? {
                    store.testCustomProviderEndpoint(
                        forProvider: key,
                        draft: endpointDraft,
                        overrideAPIKey: hasNonEmptyDraft ? trimmedDraft : nil
                    )
                }
                : nil,
            onRemove: onRemove
        )
    }

    func submitCustomProviderConfiguration(for item: ProviderListItem) {
        guard isEnvVarDraftValid(for: item.key) else { return }
        let value = store.providerKeyDraft(forProvider: item.key).trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = store.customEndpointDraft(forProvider: item.key)
        let envVar = store.providerEnvVarDraft(forProvider: item.key)
        Task { @MainActor in
            let saved = await store.saveCustomProviderConfiguration(
                forProvider: item.key,
                rawAPIKey: value,
                draft: draft,
                rawEnvVar: envVar
            )
            if saved, !value.isEmpty,
               store.providerKeyDraft(forProvider: item.key).trimmingCharacters(in: .whitespacesAndNewlines) == value
            {
                store.clearProviderKeyDraft(forProvider: item.key)
            }
        }
    }
}
