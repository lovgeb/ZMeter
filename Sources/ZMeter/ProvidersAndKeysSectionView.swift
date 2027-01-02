import SwiftUI
import ZMeterCore

/// Provider/agent Keychain credential editor prioritizing locally detected agents,
/// with a searchable dropdown to add other known providers/agents or create custom entries.
struct ProvidersAndKeysSectionView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var settingsStore: SettingsStore
    @EnvironmentObject var quotaStore: QuotaStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isAddDropdownOpen = false
    @State private var searchQuery = ""
    @State private var showCustomInput = false
    @State private var customNameInput = ""
    @FocusState private var isSearchFocused: Bool
    @FocusState private var isCustomNameFocused: Bool

    var body: some View {
        let detectedKeys = store.detectedCatalogProviderKeys()
        let partition = buildItems(detectedKeys: detectedKeys)

        return SettingsGroupCard(L("PROVIDERS & KEYS")) {
            HStack(spacing: 6) {
                if store.quotaSettings.providerStatusChecksEnabled {
                    ProviderStatusCheckNowButton(
                        isDisabled: store.polledProviderStatusKeys.isEmpty,
                        isChecking: store.providerStatusInflight
                    ) { store.maybeFetchProviderStatuses(force: true) }
                }
                addProviderButton
            }
        } headerDetail: {
            if store.quotaSettings.providerStatusChecksEnabled {
                ProviderStatusHeaderFeedbackView(
                    lastChecked: store.lastProviderStatusFetch,
                    failedCount: store.providerStatusLastFailedKeys.count,
                    now: store.now()
                )
            }
        } content: {
            if isAddDropdownOpen {
                ProviderAddDropdownView(
                    detectedKeys: detectedKeys,
                    existingKeys: Set((partition.detected + partition.added).map(\.key)),
                    customProviders: store.quotaSettings.customProviders,
                    searchQuery: $searchQuery,
                    showCustomInput: $showCustomInput,
                    customNameInput: $customNameInput,
                    isSearchFocused: $isSearchFocused,
                    isCustomNameFocused: $isCustomNameFocused,
                    onSelectCatalogEntry: selectCatalogEntry,
                    onFocusExisting: focusExistingProvider,
                    onCreateCustom: createCustomProvider
                )
            }
            groupSection(
                title: L("DETECTED LOCALLY"),
                items: partition.detected,
                emptyMessage: L("No local agents detected yet. Use Add Provider to search or create one.")
            )
            if !partition.added.isEmpty {
                CardHairline()
                groupSection(title: L("ADDED & CUSTOM"), items: partition.added, emptyMessage: nil)
            }
        }
        .onAppear { store.refreshAllProviderKeyStates() }
        .onChange(of: store.installedAgentInventory) { _ in store.refreshAllProviderKeyStates() }
    }

    private var addProviderButton: some View {
        Button(action: toggleAddDropdown) {
            HStack(spacing: 3) {
                Image(systemName: isAddDropdownOpen ? "xmark" : "plus")
                    .font(.system(size: 8.5, weight: .semibold))
                Text(isAddDropdownOpen ? L("Close") : L("Add Provider"))
                    .font(ZType.microSemibold)
                    .lineLimit(1)
            }
            .foregroundStyle(isAddDropdownOpen ? Color.secondary : Color.primary)
        }
        .buttonStyle(HoverPillButtonStyle(
            horizontalPadding: 7, verticalPadding: 2.5, cornerRadius: 999,
            baseOpacity: isAddDropdownOpen ? 0.08 : 0.10
        ))
        .help(L("Search and add providers or custom agents"))
    }

    private func groupSection(title: String, items: [ProviderListItem], emptyMessage: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(title)
                    .font(ZType.microMedium)
                    .foregroundStyle(Color.secondary.opacity(0.88))
                if !items.isEmpty {
                    Text("\(items.count)")
                        .font(ZType.microMedium.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 0.5)
                        .background(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.06), in: Capsule())
                }
                Spacer(minLength: 0)
            }
            if items.isEmpty, let emptyMessage {
                Text(emptyMessage)
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2)
            } else {
                CardHairline()
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            CardHairline(leadingInset: 25)
                        }
                        providerCard(for: item)
                    }
                }
            }
        }
    }

    private func providerCard(for item: ProviderListItem) -> some View {
        let isExpanded = store.settingsExpandedProviderKey == item.key
        let hasDraft = store.hasUnsavedProviderKeyDraft(forProvider: item.key)
            || store.hasUnsavedSessionOrOAuthDraft(forProvider: item.key)
            || store.hasUnsavedProviderEnvVarDraft(forProvider: item.key)
            || (item.isCustom && store.hasUnsavedCustomEndpointDraft(forProvider: item.key))
        let showCollapsedDraftDot = !isExpanded && hasDraft
        let source = store.keySource(forProvider: item.key)
        let cardShape = RoundedRectangle(cornerRadius: 7, style: .continuous)

        return VStack(alignment: .leading, spacing: 7) {
            Button { toggleProvider(item.key) } label: {
                providerCardHeader(
                    for: item,
                    isExpanded: isExpanded,
                    showCollapsedDraftDot: showCollapsedDraftDot,
                    source: source
                )
            }
            .buttonStyle(.plain)

            if isExpanded {
                providerEditorBody(for: item)
                    .padding(.leading, 25)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .background(
            isExpanded
                ? Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.03)
                : Color.clear,
            in: cardShape
        )
        .padding(.horizontal, -6)
    }

    private func providerCardHeader(
        for item: ProviderListItem,
        isExpanded: Bool,
        showCollapsedDraftDot: Bool,
        source: APIKeySource
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            AgentIconView(
                clientID: item.iconClientID,
                size: 17,
                ringColor: Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
            )
            Text(item.displayName)
                .font(isExpanded ? ZType.rowTitleBold : ZType.rowTitle)
                .foregroundStyle(.primary)
                .lineLimit(1)
            if ProviderStatusEndpoint.supportsStatusPolling(for: item.key) {
                ProviderRowStatusIndicatorView(
                    providerName: item.displayName,
                    status: store.providerStatus(forProvider: item.key),
                    checksEnabled: store.quotaSettings.providerStatusChecksEnabled,
                    checkFailed: store.hasFailedProviderStatusCheck(forProvider: item.key)
                )
            }
            if item.isCustom {
                Text(L("Custom"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 0.5)
                    .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055), in: Capsule())
            }
            if showCollapsedDraftDot {
                Circle()
                    .fill(ZColor.warning(for: colorScheme))
                    .frame(width: 5.5, height: 5.5)
                    .help(L("Unsaved draft"))
                    .accessibilityLabel(L("Unsaved draft"))
                    .transition(ZMotion.shouldReduce(reduceMotion) ? .identity : .opacity)
            }
            Spacer(minLength: 4)
            ProviderCapabilityBadgeView(
                capability: store.runtimeCapability(forProvider: item.key),
                source: source
            )
            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .animation(ZMotion.micro(reduceMotion: reduceMotion), value: showCollapsedDraftDot)
        .contentShape(Rectangle())
    }
}

extension ProvidersAndKeysSectionView {
    func submitProviderKeyFromCapabilityControls(for item: ProviderListItem) {
        submitProviderKey(for: item)
    }
}

private extension ProvidersAndKeysSectionView {
    func inputBinding(for key: String) -> Binding<String> {
        Binding(
            get: { store.providerKeyDraft(forProvider: key) },
            set: { store.setProviderKeyDraft($0, forProvider: key) }
        )
    }

    func providerEditorBody(for item: ProviderListItem) -> some View {
        let key = item.key
        let supportedModes = ProviderAuthMode.supportedModes(for: key)
        let activeMode = store.authMode(forProvider: key)
        let removeAction: (() -> Void)? = item.isRemovable ? { removeProvider(item) } : nil

        return VStack(alignment: .leading, spacing: 6) {
            if supportedModes.count > 1 {
                ProviderAuthModePickerView(modes: supportedModes, selection: authModeBinding(for: key))
            }
            switch activeMode {
            case .apiKey:
                apiKeyEditorControls(for: item, onRemove: removeAction)
            case .sessionKey:
                sessionKeyEditorControls(for: item, onRemove: removeAction)
            case .browserOAuth:
                browserOAuthEditorControls(for: item, onRemove: removeAction)
            }
            if let statusURL = store.statusPageURL(forProvider: key) {
                HStack(spacing: 6) {
                    ProviderStatusLinkButton(providerName: item.displayName, url: statusURL) {
                        store.openProviderStatusPage(forProvider: key)
                    }
                    Spacer(minLength: 0)
                }
            }
            if !item.isCustom, let notice = store.statusNotice(forProvider: key) {
                CredentialStatusNoticeView(notice: notice)
            }
        }
    }

    func apiKeyEditorControls(for item: ProviderListItem, onRemove: (() -> Void)?) -> some View {
        if item.isCustom {
            return AnyView(customProviderAPIKeyEditorControls(for: item, onRemove: onRemove))
        }
        let key = item.key
        let binding = inputBinding(for: key)
        let inputValue = binding.wrappedValue
        let trimmedDraft = inputValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasKeychain = store.hasKeychainKey(forProvider: key)
        let source = store.keySource(forProvider: key)
        let isKiroLocalConfig = key == "kiro" && source == .localConfig
        let keychainDisabled = store.isKeychainAccessDisabled
        let capability = store.runtimeCapability(forProvider: key)
        let supportsCustomEnv = capability.supportsCustomEnvVarConfiguration
        let envVarValid = !supportsCustomEnv || isEnvVarDraftValid(for: key)
        let hasEnvVarDraft = supportsCustomEnv && store.hasUnsavedProviderEnvVarDraft(forProvider: key)
        let canSave = ((!trimmedDraft.isEmpty && !keychainDisabled) || hasEnvVarDraft)
            && envVarValid && !store.isTestingAPIKey
        let placeholder = apiKeyPlaceholder(
            for: item,
            hasKeychain: hasKeychain,
            isKiroLocalConfig: isKiroLocalConfig
        )

        return AnyView(VStack(alignment: .leading, spacing: 6) {
            if isKiroLocalConfig {
                kiroLocalConfigNotice()
            }
            if supportsCustomEnv {
                providerEnvVarField(for: key, isDisabled: store.isTestingAPIKey) {
                    guard canSave else { return }
                    submitUnmappedProviderKeyOrEnvVar(for: item)
                }
            }
            KeychainSecretFieldView(placeholder: placeholder, text: binding, isDisabled: keychainDisabled) {
                guard canSave else { return }
                if supportsCustomEnv {
                    submitUnmappedProviderKeyOrEnvVar(for: item)
                } else {
                    submitProviderKey(for: item)
                }
            }
            providerActionRow(
                for: item,
                inputValue: inputValue,
                trimmedDraft: trimmedDraft,
                hasKeychain: hasKeychain,
                onRemove: onRemove
            )
            if supportsCustomEnv {
                referenceOnlyGuidance(for: item, hasKeychain: hasKeychain)
            }
            if keychainDisabled {
                keychainDisabledNotice()
            }
        })
    }

    func apiKeyPlaceholder(
        for item: ProviderListItem,
        hasKeychain: Bool,
        isKiroLocalConfig: Bool
    ) -> String {
        if hasKeychain {
            return L("Saved in Keychain — enter to replace")
        }
        if isKiroLocalConfig {
            return L("Optional Keychain override token")
        }
        return item.inputPlaceholder
    }

    func kiroLocalConfigNotice() -> some View {
        HStack(alignment: .center, spacing: 5) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(ZColor.positive(for: colorScheme))
            Text(L("Auto-detected from local kiro-cli token database"))
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    func toggleAddDropdown() {
        let opening = !isAddDropdownOpen
        let apply = {
            isAddDropdownOpen = opening
            showCustomInput = false
            searchQuery = ""
            customNameInput = ""
        }
        if let anim = ZMotion.micro(reduceMotion: reduceMotion) { withAnimation(anim, apply) } else { apply() }
        if opening { isSearchFocused = true }
    }

    func closeAddDropdown() {
        isAddDropdownOpen = false
        showCustomInput = false
        searchQuery = ""
        customNameInput = ""
    }

    func selectCatalogEntry(_ entry: ProviderCatalogEntry) {
        store.addProviderKey(entry.key)
        closeAddDropdown()
        setExpandedProvider(entry.key)
    }

    func focusExistingProvider(_ key: String) {
        closeAddDropdown()
        setExpandedProvider(key)
    }

    func createCustomProvider(_ rawName: String) {
        guard let created = store.addCustomProvider(displayName: rawName) else { return }
        closeAddDropdown()
        setExpandedProvider(created.key)
    }

    func removeProvider(_ item: ProviderListItem) {
        store.clearProviderKeyDraft(forProvider: item.key)
        store.clearProviderEnvVarDraft(forProvider: item.key)
        if item.isCustom {
            store.clearCustomEndpointDraft(forProvider: item.key)
        }
        if store.settingsExpandedProviderKey == item.key { store.settingsExpandedProviderKey = nil }
        if item.isCustom { store.removeCustomProvider(key: item.key) } else { store.removeAddedProviderKey(item.key) }
    }

    func toggleProvider(_ key: String) {
        setExpandedProvider(store.settingsExpandedProviderKey == key ? nil : key)
    }

    func setExpandedProvider(_ key: String?) {
        if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
            withAnimation(anim) { store.settingsExpandedProviderKey = key }
        } else {
            store.settingsExpandedProviderKey = key
        }
    }

    func submitProviderKey(for item: ProviderListItem) {
        let value = store.providerKeyDraft(forProvider: item.key).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        Task { @MainActor in
            let saved: Bool = if ProviderConnectionProbe.supportsConnectionProbe(for: item.key) {
                await store.saveAndTestAPIKey(value, forProvider: item.key)
            } else {
                await store.saveAPIKeyOnly(value, forProvider: item.key)
            }
            if saved,
               store.providerKeyDraft(forProvider: item.key).trimmingCharacters(in: .whitespacesAndNewlines) == value
            {
                store.clearProviderKeyDraft(forProvider: item.key)
            }
        }
    }
}
