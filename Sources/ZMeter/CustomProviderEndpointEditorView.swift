import SwiftUI
import ZMeterCore

/// Inline declarative HTTPS JSON endpoint editor for a custom provider card.
/// Matches the compact macOS Settings visual language of `ProvidersAndKeysSectionView`.
struct CustomProviderEndpointEditorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var draft: CustomProviderEndpointDraft
    var hasAPIKey: Bool = false
    var isDisabled: Bool = false
    let onSubmit: () -> Void

    private var readiness: CustomProviderEndpointReadiness {
        draft.readiness(hasAPIKey: hasAPIKey)
    }

    private var fieldBackground: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045)
    }

    private var fieldBorder: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.09)
    }

    private var warningBorder: Color {
        ZColor.warning(for: colorScheme).opacity(colorScheme == .dark ? 0.55 : 0.65)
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

            if let readinessMessage = readiness.inlineMessage() {
                readinessBanner(message: readinessMessage)
            }
        }
        .opacity(isDisabled ? 0.6 : 1)
        .disabled(isDisabled)
    }

    private var presetPickerRow: some View {
        labeledField(L("Preset")) {
            SettingsBorderedMenuPicker(accessibilityLabel: L("Preset"), selection: presetBinding) {
                ForEach(CustomProviderEndpointPreset.allCases) { preset in
                    Text(preset.displayTitle()).tag(preset)
                }
            }
        }
    }

    private var endpointURLField: some View {
        labeledField(L("Endpoint URL")) {
            monospacedTextField(
                placeholder: "https://gateway.example.com/v1/credits",
                text: $draft.urlString,
                isHighlighted: readiness.hasAnyEndpointInput && readiness.hasURLIssue
            )
        }
    }

    private var authAndCurrencyRow: some View {
        HStack(alignment: .top, spacing: 8) {
            labeledField(L("Auth Header")) {
                SettingsBorderedMenuPicker(
                    accessibilityLabel: L("Auth Header"),
                    selection: $draft.authHeaderPreset
                ) {
                    ForEach(CustomEndpointAuthHeaderPreset.allCases) { option in
                        Text(option.displayTitle()).tag(option)
                    }
                }
            }

            labeledField(L("Currency")) {
                SettingsBorderedMenuPicker(
                    accessibilityLabel: L("Currency"),
                    selection: $draft.currencyOption
                ) {
                    ForEach(CustomEndpointCurrencyOption.allCases) { option in
                        Text(option.displayTitle()).tag(option)
                    }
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
        let highlightMissingPaths = readiness.hasAnyEndpointInput && readiness.isMissingValuePath
        return HStack(alignment: .top, spacing: 8) {
            labeledField(L("Remaining Path")) {
                monospacedTextField(
                    placeholder: "data.remaining_usd",
                    text: $draft.remainingPath,
                    isHighlighted: highlightMissingPaths
                )
            }
            labeledField(L("Limit Path")) {
                monospacedTextField(
                    placeholder: "data.limit_usd",
                    text: $draft.limitPath,
                    isHighlighted: highlightMissingPaths
                )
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
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(ZSwitchStyle())
        .padding(.top, 1)
    }

    private func readinessBanner(message: String) -> some View {
        let warningColor = ZColor.warning(for: colorScheme)
        let bannerShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(warningColor)
                .padding(.top, 1)
            Text(message)
                .font(ZType.micro)
                .foregroundStyle(warningColor)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(warningColor.opacity(colorScheme == .dark ? 0.12 : 0.10), in: bannerShape)
        .overlay {
            bannerShape.strokeBorder(warningColor.opacity(colorScheme == .dark ? 0.36 : 0.30), lineWidth: 0.5)
        }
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

    private func monospacedTextField(
        placeholder: String,
        text: Binding<String>,
        isHighlighted: Bool = false
    ) -> some View {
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
                shape.strokeBorder(
                    isHighlighted ? warningBorder : fieldBorder,
                    lineWidth: isHighlighted ? 0.75 : 0.5
                )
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
        let source = store.keySource(forProvider: key)
        let hasAPIKey = !trimmedDraft.isEmpty || hasKeychain || source == .environment || source == .localConfig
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
            customProviderEndpointSection(for: item, hasAPIKey: hasAPIKey, canSave: canSave)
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
    func customProviderEndpointSection(for item: ProviderListItem, hasAPIKey: Bool, canSave: Bool) -> some View {
        CardHairline()
            .padding(.vertical, 1)
        CustomProviderEndpointEditorView(
            draft: customEndpointBinding(for: item.key),
            hasAPIKey: hasAPIKey,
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
        let source = store.keySource(forProvider: key)
        let keychainDisabled = store.isKeychainAccessDisabled
        let hasAPIKeyCredential = hasKeychain || source == .environment || source == .localConfig
        let readiness = endpointDraft.readiness(hasAPIKey: hasNonEmptyDraft || hasAPIKeyCredential)
        let supportsProbe = readiness.isReadyForPolling
        let canTest = readiness.isReadyForLiveProbe && !store.isTestingAPIKey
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
            testHelpText: readiness.inlineMessage(),
            onTest: {
                guard readiness.isReadyForLiveProbe else { return }
                store.testCustomProviderEndpoint(
                    forProvider: key,
                    draft: endpointDraft,
                    overrideAPIKey: hasNonEmptyDraft ? trimmedDraft : nil
                )
            },
            removeConfirmationPrompt: hasKeychain ? L("Remove provider and saved key?") : L("Remove provider?"),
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
