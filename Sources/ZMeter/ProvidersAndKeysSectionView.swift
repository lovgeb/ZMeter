import SwiftUI
import ZMeterCore

struct ProviderListItem: Identifiable, Equatable {
    var id: String { key }
    let key: String
    let displayName: String
    let iconClientID: String
    let isBuiltInCredentialProvider: Bool
    let isDetectedLocally: Bool
    let isManuallyAdded: Bool
    let isCustom: Bool
    let inputPlaceholder: String

    var isRemovable: Bool {
        isCustom || (isManuallyAdded && !isDetectedLocally)
    }
}

/// Provider/agent Keychain credential editor prioritizing locally detected agents,
/// with a searchable dropdown to add other known providers/agents or create custom entries.
struct ProvidersAndKeysSectionView: View {
    @EnvironmentObject var store: Store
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
            addProviderButton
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
        .buttonStyle(
            HoverPillButtonStyle(
                horizontalPadding: 7,
                verticalPadding: 2.5,
                cornerRadius: 999,
                baseOpacity: isAddDropdownOpen ? 0.08 : 0.10
            )
        )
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
        let showCollapsedDraftDot = !isExpanded && store.hasUnsavedProviderKeyDraft(forProvider: item.key)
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
            KeySourceBadgeView(source: source)
            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .animation(ZMotion.micro(reduceMotion: reduceMotion), value: showCollapsedDraftDot)
        .contentShape(Rectangle())
    }

    private func inputBinding(for key: String) -> Binding<String> {
        Binding(
            get: { store.providerKeyDraft(forProvider: key) },
            set: { store.setProviderKeyDraft($0, forProvider: key) }
        )
    }

    private func providerEditorBody(for item: ProviderListItem) -> some View {
        let key = item.key
        let binding = inputBinding(for: key)
        let inputValue = binding.wrappedValue
        let source = store.keySource(forProvider: key)
        let hasKeychain = store.hasKeychainKey(forProvider: key)
        let canSave = !inputValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !store.isTestingAPIKey
        let canClear = (hasKeychain || !inputValue.isEmpty) && !store.isTestingAPIKey
        let canTest = source != .none && !store.isTestingAPIKey
        let supportsProbe = ProviderConnectionProbe.supportsConnectionProbe(for: key)
        let placeholder = hasKeychain ? L("Saved in Keychain — enter to replace") : item.inputPlaceholder

        return VStack(alignment: .leading, spacing: 6) {
            KeychainSecretFieldView(placeholder: placeholder, text: binding) {
                guard canSave else { return }
                submitProviderKey(for: item)
            }
            KeychainActionRowView(
                saveTitle: supportsProbe ? L("Save & Test") : L("Save"),
                isTesting: store.isTestingKeyTarget("provider:\(key)"),
                canSave: canSave,
                canClear: canClear,
                onSave: { submitProviderKey(for: item) },
                onClear: {
                    store.clearProviderKeyDraft(forProvider: key)
                    if hasKeychain { store.clearSavedAPIKey(forProvider: key) }
                },
                canTest: canTest,
                isTestingConnection: store.isTestingKeyTarget("provider-test:\(key)"),
                onTest: { store.testProviderConnection(forProvider: key) },
                onRemove: item.isRemovable ? { removeProvider(item) } : nil
            )
            if let notice = store.statusNotice(forProvider: key) {
                CredentialStatusNoticeView(notice: notice)
            }
        }
    }

    private func buildItems(detectedKeys: Set<String>) -> (detected: [ProviderListItem], added: [ProviderListItem]) {
        let quotaKeys = Set(store.quotas.map { ProviderCatalog.normalizeProviderKey($0.canonicalKey) })
        let addedKeySet = Set(store.quotaSettings.addedProviderKeys)
        let customKeys = Set(store.quotaSettings.customProviders.map(\.key))
        var detectedItems: [ProviderListItem] = []
        var addedItems: [ProviderListItem] = []
        var placedKeys = Set<String>()

        for entry in ProviderCatalog.allEntries {
            let isDetected = detectedKeys.contains(entry.key)
            let isAdded = addedKeySet.contains(entry.key)
            let hasCred = entry.isBuiltInCredentialProvider && store.keySource(forProvider: entry.key) != .none
            guard isDetected || isAdded || hasCred else { continue }
            placedKeys.insert(entry.key)
            let item = ProviderListItem(
                key: entry.key,
                displayName: entry.displayName(),
                iconClientID: entry.iconClientID,
                isBuiltInCredentialProvider: entry.isBuiltInCredentialProvider,
                isDetectedLocally: isDetected,
                isManuallyAdded: isAdded,
                isCustom: false,
                inputPlaceholder: entry.inputPlaceholder()
            )
            if isDetected { detectedItems.append(item) } else { addedItems.append(item) }
        }
        detectedItems.sort { sortDetected($0, before: $1, quotaKeys: quotaKeys) }
        appendExtraItems(into: &addedItems, placedKeys: &placedKeys, customKeys: customKeys)
        return (detectedItems, addedItems)
    }

    private func sortDetected(_ lhs: ProviderListItem, before rhs: ProviderListItem, quotaKeys: Set<String>) -> Bool {
        let lRank = detectedSortRank(lhs, quotaKeys: quotaKeys)
        let rRank = detectedSortRank(rhs, quotaKeys: quotaKeys)
        if lRank != rRank { return lRank < rRank }
        return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
    }

    private func appendExtraItems(
        into addedItems: inout [ProviderListItem],
        placedKeys: inout Set<String>,
        customKeys: Set<String>
    ) {
        for key in store.quotaSettings.addedProviderKeys where !placedKeys.contains(key) && !customKeys.contains(key) {
            placedKeys.insert(key)
            let name = store.providerDisplayName(for: key)
            addedItems.append(ProviderListItem(
                key: key,
                displayName: name,
                iconClientID: ProviderCatalog.iconClientID(for: key),
                isBuiltInCredentialProvider: ProviderCredentialRegistry.descriptor(for: key) != nil,
                isDetectedLocally: false,
                isManuallyAdded: true,
                isCustom: false,
                inputPlaceholder: String(format: L("Enter %@ API key"), name)
            ))
        }
        for custom in store.quotaSettings.customProviders where !placedKeys.contains(custom.key) {
            placedKeys.insert(custom.key)
            addedItems.append(ProviderListItem(
                key: custom.key,
                displayName: custom.displayName,
                iconClientID: custom.key,
                isBuiltInCredentialProvider: false,
                isDetectedLocally: false,
                isManuallyAdded: true,
                isCustom: true,
                inputPlaceholder: String(format: L("Enter %@ API key"), custom.displayName)
            ))
        }
    }

    private func detectedSortRank(_ item: ProviderListItem, quotaKeys: Set<String>) -> Int {
        let hasLiveQuota = quotaKeys.contains(item.key)
        let hasCredential = store.keySource(forProvider: item.key) != .none
        if item.isBuiltInCredentialProvider, hasLiveQuota { return 0 }
        if item.isBuiltInCredentialProvider, hasCredential { return 1 }
        if item.isBuiltInCredentialProvider { return 2 }
        return hasCredential ? 3 : 4
    }

    private func toggleAddDropdown() {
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

    private func closeAddDropdown() {
        isAddDropdownOpen = false
        showCustomInput = false
        searchQuery = ""
        customNameInput = ""
    }

    private func selectCatalogEntry(_ entry: ProviderCatalogEntry) {
        store.addProviderKey(entry.key)
        closeAddDropdown()
        setExpandedProvider(entry.key)
    }

    private func focusExistingProvider(_ key: String) {
        closeAddDropdown()
        setExpandedProvider(key)
    }

    private func createCustomProvider(_ rawName: String) {
        guard let created = store.addCustomProvider(displayName: rawName) else { return }
        closeAddDropdown()
        setExpandedProvider(created.key)
    }

    private func removeProvider(_ item: ProviderListItem) {
        store.clearProviderKeyDraft(forProvider: item.key)
        if store.settingsExpandedProviderKey == item.key { store.settingsExpandedProviderKey = nil }
        if item.isCustom { store.removeCustomProvider(key: item.key) } else { store.removeAddedProviderKey(item.key) }
    }

    private func toggleProvider(_ key: String) {
        setExpandedProvider(store.settingsExpandedProviderKey == key ? nil : key)
    }

    private func setExpandedProvider(_ key: String?) {
        if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
            withAnimation(anim) { store.settingsExpandedProviderKey = key }
        } else {
            store.settingsExpandedProviderKey = key
        }
    }

    private func submitProviderKey(for item: ProviderListItem) {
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
