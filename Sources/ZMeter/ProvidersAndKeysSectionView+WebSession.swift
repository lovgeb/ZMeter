import SwiftUI
import ZMeterCore

extension ProvidersAndKeysSectionView {
    func authModeBinding(for key: String) -> Binding<ProviderAuthMode> {
        Binding(
            get: { store.authMode(forProvider: key) },
            set: { store.setAuthMode($0, forProvider: key) }
        )
    }

    func sessionKeyBinding(for key: String) -> Binding<String> {
        Binding(
            get: { store.sessionKeyDraft(forProvider: key) },
            set: { store.setSessionKeyDraft($0, forProvider: key) }
        )
    }

    func oauthCallbackBinding(for key: String) -> Binding<String> {
        Binding(
            get: { store.oauthCallbackDraft(forProvider: key) },
            set: { store.setOAuthCallbackDraft($0, forProvider: key) }
        )
    }

    func keychainDisabledNotice() -> some View {
        Text(L("Enable Keychain access above to save keys in macOS Keychain"))
            .font(ZType.micro)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    func sessionKeyEditorControls(for item: ProviderListItem, onRemove: (() -> Void)?) -> some View {
        let key = item.key
        let binding = sessionKeyBinding(for: key)
        let inputValue = binding.wrappedValue
        let hasDraft = !inputValue.isEmpty
        let trimmedDraft = inputValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSavedSession = store.hasSessionKeyInKeychain(forProvider: key)
        let hasLocalSession = key == "cursor" && store.keySource(forProvider: key) == .localConfig
        let keychainDisabled = store.isKeychainAccessDisabled
        let canSave = !trimmedDraft.isEmpty && !store.isTestingAPIKey && !keychainDisabled
        let canTest = (hasSavedSession || hasLocalSession) && !store.isTestingAPIKey && !keychainDisabled
        let placeholder = hasSavedSession
            ? L("Session key saved in Keychain — paste to replace")
            : L("Paste sessionKey or Cookie header")

        return VStack(alignment: .leading, spacing: 6) {
            KeychainSecretFieldView(placeholder: placeholder, text: binding, isDisabled: keychainDisabled) {
                guard canSave else { return }
                submitSessionKey(for: item)
            }
            KeychainActionRowView(
                saveTitle: L("Save & Test"),
                isTesting: store.isTestingKeyTarget("provider-session:\(key)"),
                canSave: canSave,
                hasDraft: hasDraft,
                canDiscard: hasDraft && !store.isTestingAPIKey,
                hasSavedKey: hasSavedSession,
                canRemoveSavedKey: hasSavedSession && !store.isTestingAPIKey && !keychainDisabled,
                onSave: { submitSessionKey(for: item) },
                onDiscard: { store.clearSessionKeyDraft(forProvider: key) },
                onRemoveSavedKey: { store.clearSavedSessionKey(forProvider: key) },
                canTest: canTest,
                isTestingConnection: store.isTestingKeyTarget("provider-test:\(key)"),
                onTest: { store.testProviderConnection(forProvider: key, authMode: .sessionKey) },
                onRemove: onRemove
            )
            if key == "claude", hasSavedSession {
                claudeOrganizationPickerSection(isDisabled: keychainDisabled)
            }
            if keychainDisabled {
                keychainDisabledNotice()
            }
        }
    }

    func browserOAuthEditorControls(for item: ProviderListItem, onRemove: (() -> Void)?) -> some View {
        let key = item.key
        let isSignedIn = store.hasOAuthTokenInKeychain(forProvider: key)
        let isAwaiting = store.activeOAuthProviderKey == key
        let keychainDisabled = store.isKeychainAccessDisabled
        let isBusy = (isAwaiting && store.isExchangingOAuthToken)
            || store.isTestingKeyTarget("provider-oauth:\(key)")
            || store.isTestingKeyTarget("provider-test:\(key)")

        return VStack(alignment: .leading, spacing: 6) {
            BrowserOAuthSignInControlsView(
                providerName: item.displayName,
                isSignedIn: isSignedIn,
                isAwaitingCallback: isAwaiting,
                authorizeURL: isAwaiting ? store.activeOAuthAuthorizeURL : nil,
                browserLaunchFailed: isAwaiting && store.activeOAuthBrowserLaunchFailed,
                isBusy: isBusy,
                isDisabled: keychainDisabled,
                callbackURLText: oauthCallbackBinding(for: key),
                onSignIn: { store.startBrowserOAuthSignIn(forProvider: key) },
                onCancel: { store.cancelBrowserOAuthSignIn(forProvider: key) },
                onReopenBrowser: { store.reopenActiveOAuthAuthorizeURL(forProvider: key) },
                onCopyAuthorizeURL: { store.copyToPasteboard($0.absoluteString) },
                onSubmitCallback: {
                    store.completeBrowserOAuthWithCallbackURL(
                        store.oauthCallbackDraft(forProvider: key),
                        forProvider: key
                    )
                },
                onTest: { store.testProviderConnection(forProvider: key, authMode: .browserOAuth) },
                onClear: { store.clearSavedOAuthToken(forProvider: key) },
                onRemove: onRemove
            )
            if key == "claude", isSignedIn, let orgID = store.claudeOAuthOrganizationID, !orgID.isEmpty {
                claudeOAuthOrganizationSubtitle(orgID: orgID)
            }
            if keychainDisabled {
                keychainDisabledNotice()
            }
        }
    }

    private func claudeOrganizationSelectionBinding() -> Binding<String> {
        Binding(
            get: { store.resolvedClaudeOrganizationID ?? "" },
            set: { store.selectClaudeOrganization($0) }
        )
    }

    private func claudeOrganizationPickerSection(isDisabled: Bool) -> some View {
        let organizations = store.claudeOrganizations
        let isLoading = store.isLoadingClaudeOrganizations
        let pickerDisabled = isDisabled || store.isTestingAPIKey || isLoading || organizations.isEmpty
        let refreshDisabled = isDisabled || store.isTestingAPIKey || isLoading

        return VStack(alignment: .leading, spacing: 6) {
            CardHairline()
            SettingsMenuPickerRow(
                title: L("Organization"),
                selection: claudeOrganizationSelectionBinding(),
                footnote: L("Tracked workspace for 5h and 7d quota polling."),
                isDisabled: pickerDisabled
            ) {
                if organizations.isEmpty {
                    let placeholder = isLoading
                        ? L("Loading organizations…")
                        : (store.resolvedClaudeOrganizationID.map { $0.count > 8 ? String($0.prefix(8)) : $0 }
                            ?? L("Auto-detect"))
                    Text(placeholder).tag(store.resolvedClaudeOrganizationID ?? "")
                } else {
                    ForEach(organizations) { org in
                        Text(org.displayLabel()).tag(org.id)
                    }
                }
            } trailing: {
                claudeOrganizationRefreshButton(isLoading: isLoading, isDisabled: refreshDisabled)
            }
        }
        .padding(.top, 2)
    }

    private func claudeOrganizationRefreshButton(isLoading: Bool, isDisabled: Bool) -> some View {
        Button {
            store.loadClaudeOrganizations(forceRefresh: true)
        } label: {
            Group {
                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.7)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .semibold))
                }
            }
            .frame(width: 20, height: 20)
            .foregroundStyle(isDisabled ? Color.secondary.opacity(0.5) : Color.secondary)
            .background(Color.primary.opacity(0.08), in: Circle())
            .overlay {
                Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(L("Refresh organizations"))
        .accessibilityLabel(L("Refresh organizations"))
    }

    private func claudeOAuthOrganizationSubtitle(orgID: String) -> some View {
        let displayID = store.quotaSettings.hidePersonalInfo
            ? "••••••••"
            : orgID
        return HStack(spacing: 4) {
            Text("\(L("Organization")):")
                .font(ZType.micro)
                .foregroundStyle(.secondary)
            Text(displayID)
                .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }

    private func submitSessionKey(for item: ProviderListItem) {
        let value = store.sessionKeyDraft(forProvider: item.key).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        Task { @MainActor in
            _ = await store.saveAndTestSessionKey(value, forProvider: item.key)
        }
    }
}
