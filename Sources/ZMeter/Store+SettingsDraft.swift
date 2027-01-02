import Foundation

extension Store {
    /// Returns `true` when embedded Settings has an unsaved user draft or a
    /// staged portable-preferences import preview that should survive popover close.
    var hasUnsavedSettingsDraft: Bool {
        !settingsAPIKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || hasUnsavedProviderOrExtensionDrafts
            || hasUnsavedWebSessionDrafts
            || hasUnsavedCustomEndpointDrafts
            || hasUnsavedProviderEnvVarDrafts
            || hasUnsavedNetworkProxyDraft
            || stagedPortablePreferencesImport != nil
    }
}
