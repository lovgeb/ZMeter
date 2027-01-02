import Foundation

extension Store {
    /// Returns `true` when any API key, web session, custom endpoint, or runtime
    /// environment variable draft on the Providers tab is unsaved.
    var hasUnsavedProviderDrafts: Bool {
        hasUnsavedProviderKeyDrafts
            || hasUnsavedWebSessionDrafts
            || hasUnsavedCustomEndpointDrafts
            || hasUnsavedProviderEnvVarDrafts
    }

    /// Returns `true` when embedded Settings has an unsaved user draft or a
    /// staged portable-preferences import preview that should survive popover close.
    var hasUnsavedSettingsDraft: Bool {
        !settingsAPIKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || hasUnsavedProviderDrafts
            || hasUnsavedExtensionSecretDrafts
            || hasUnsavedNetworkProxyDraft
            || stagedPortablePreferencesImport != nil
    }
}
