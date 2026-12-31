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

    func sessionKeyEditorControls(for item: ProviderListItem, onRemove: (() -> Void)?) -> some View {
        let key = item.key
        let binding = sessionKeyBinding(for: key)
        let inputValue = binding.wrappedValue
        let hasDraft = !inputValue.isEmpty
        let trimmedDraft = inputValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSavedSession = store.hasSessionKeyInKeychain(forProvider: key)
        let hasLocalSession = key == "cursor" && store.keySource(forProvider: key) == .localConfig
        let canSave = !trimmedDraft.isEmpty && !store.isTestingAPIKey
        let canTest = (hasSavedSession || hasLocalSession) && !store.isTestingAPIKey
        let placeholder = hasSavedSession
            ? L("Session key saved in Keychain — paste to replace")
            : L("Paste sessionKey or Cookie header")

        return VStack(alignment: .leading, spacing: 6) {
            KeychainSecretFieldView(placeholder: placeholder, text: binding) {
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
                canRemoveSavedKey: hasSavedSession && !store.isTestingAPIKey,
                onSave: { submitSessionKey(for: item) },
                onDiscard: { store.clearSessionKeyDraft(forProvider: key) },
                onRemoveSavedKey: { store.clearSavedSessionKey(forProvider: key) },
                canTest: canTest,
                isTestingConnection: store.isTestingKeyTarget("provider-test:\(key)"),
                onTest: { store.testProviderConnection(forProvider: key, authMode: .sessionKey) },
                onRemove: onRemove
            )
        }
    }

    func browserOAuthEditorControls(for item: ProviderListItem, onRemove: (() -> Void)?) -> some View {
        let key = item.key
        let isSignedIn = store.hasOAuthTokenInKeychain(forProvider: key)
        let isAwaiting = store.activeOAuthProviderKey == key
        let isBusy = (isAwaiting && store.isExchangingOAuthToken)
            || store.isTestingKeyTarget("provider-oauth:\(key)")
            || store.isTestingKeyTarget("provider-test:\(key)")

        return BrowserOAuthSignInControlsView(
            isSignedIn: isSignedIn,
            isAwaitingCallback: isAwaiting,
            listeningPort: isAwaiting ? store.activeOAuthPort : nil,
            isBusy: isBusy,
            callbackURLText: oauthCallbackBinding(for: key),
            onSignIn: { store.startBrowserOAuthSignIn(forProvider: key) },
            onCancel: { store.cancelBrowserOAuthSignIn(forProvider: key) },
            onSubmitCallback: {
                store.completeBrowserOAuthWithCallbackURL(store.oauthCallbackDraft(forProvider: key), forProvider: key)
            },
            onTest: { store.testProviderConnection(forProvider: key, authMode: .browserOAuth) },
            onClear: { store.clearSavedOAuthToken(forProvider: key) },
            onRemove: onRemove
        )
    }

    private func submitSessionKey(for item: ProviderListItem) {
        let value = store.sessionKeyDraft(forProvider: item.key).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        Task { @MainActor in
            _ = await store.saveAndTestSessionKey(value, forProvider: item.key)
        }
    }
}
