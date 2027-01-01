import Foundation
import ZMeterCore

extension Store {
    var settingsProviderEnvVarDrafts: [String: String] {
        get { settingsStore.settingsProviderEnvVarDrafts }
        set { settingsStore.settingsProviderEnvVarDrafts = newValue }
    }

    func runtimeCapability(forProvider rawProviderKey: String) -> ProviderRuntimeCapability {
        ProviderCredentialRegistry.runtimeCapability(
            for: rawProviderKey,
            customProviders: quotaSettings.customProviders,
            customProviderEnvVars: quotaSettings.customProviderEnvVars
        )
    }

    func savedProviderEnvVar(forProvider rawProviderKey: String) -> String {
        quotaSettings.customEnvironmentVariable(forProvider: rawProviderKey) ?? ""
    }

    func providerEnvVarDraft(forProvider rawProviderKey: String) -> String {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        if let draft = settingsProviderEnvVarDrafts[key] {
            return draft
        }
        return savedProviderEnvVar(forProvider: key)
    }

    func setProviderEnvVarDraft(_ value: String, forProvider rawProviderKey: String) {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard !key.isEmpty else { return }
        let baseline = savedProviderEnvVar(forProvider: key)
        if value == baseline {
            settingsProviderEnvVarDrafts.removeValue(forKey: key)
        } else if settingsProviderEnvVarDrafts[key] != value {
            settingsProviderEnvVarDrafts[key] = value
        }
    }

    func clearProviderEnvVarDraft(forProvider rawProviderKey: String) {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard !key.isEmpty else { return }
        settingsProviderEnvVarDrafts.removeValue(forKey: key)
    }

    func hasUnsavedProviderEnvVarDraft(forProvider rawProviderKey: String) -> Bool {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard let draft = settingsProviderEnvVarDrafts[key] else { return false }
        return draft != savedProviderEnvVar(forProvider: key)
    }

    var hasUnsavedProviderEnvVarDrafts: Bool {
        settingsProviderEnvVarDrafts.keys.contains { hasUnsavedProviderEnvVarDraft(forProvider: $0) }
    }

    func validateProviderEnvVarDraft(
        _ rawValue: String,
        forProvider rawProviderKey: String
    ) -> Result<String?, ProviderEnvVarValidationError> {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .success(nil) }
        switch ProviderEnvironmentVariableValidator.validate(
            trimmed,
            forProvider: rawProviderKey,
            existingCustomBindings: quotaSettings.allCustomProviderEnvironmentVariables
        ) {
        case let .success(valid):
            return .success(valid)
        case let .failure(error):
            return .failure(error)
        }
    }

    func saveNoticeForSavedAPIKey(forProvider rawProviderKey: String) -> QuotaStatusNotice {
        let capability = runtimeCapability(forProvider: rawProviderKey)
        if let envVar = capability.primaryTokscaleEnvVar {
            return QuotaStatusNotice(
                kind: .success,
                message: String(format: L("Saved in Keychain and wired to %@."), envVar)
            )
        }
        if case .referenceOnly = capability {
            return QuotaStatusNotice(
                kind: .info,
                message: L("Saved in Keychain (not wired to runtime. Add an env var to inject into tokscale).")
            )
        }
        return QuotaStatusNotice(kind: .success, message: L("Saved in Keychain"))
    }

    @discardableResult
    func saveUnmappedProviderConfiguration(
        forProvider rawProviderKey: String,
        rawAPIKey: String,
        rawEnvVar: String
    ) async -> Bool {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard !key.isEmpty else { return false }

        let envVarResult = persistProviderEnvVar(rawEnvVar, forProvider: key)
        guard case let .success(savedEnvVar) = envVarResult else {
            return false
        }

        let trimmedKey = rawAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            return await saveAPIKeyOnly(trimmedKey, forProvider: key)
        }

        let hasKey = hasKeychainKey(forProvider: key)
        if let savedEnvVar {
            providerStatusNotices[key] = QuotaStatusNotice(
                kind: .success,
                message: hasKey
                    ? String(format: L("Saved in Keychain and wired to %@."), savedEnvVar)
                    : String(format: L("Runtime env var set to %@."), savedEnvVar)
            )
        } else if hasKey {
            providerStatusNotices[key] = QuotaStatusNotice(
                kind: .info,
                message: L("Saved in Keychain (not wired to runtime. Add an env var to inject into tokscale).")
            )
        } else {
            providerStatusNotices[key] = QuotaStatusNotice(
                kind: .info,
                message: L("Runtime env var cleared.")
            )
        }
        onUpdate?()
        return true
    }

    @discardableResult
    func persistProviderEnvVar(
        _ rawEnvVar: String,
        forProvider rawProviderKey: String
    ) -> Result<String?, ProviderEnvVarValidationError> {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard !key.isEmpty else { return .success(nil) }
        var nextSettings = quotaSettings
        let result = nextSettings.updateCustomEnvironmentVariable(rawEnvVar, forProvider: key)
        switch result {
        case let .success(savedEnvVar):
            applyQuotaSettings(nextSettings)
            clearProviderEnvVarDraft(forProvider: key)
            return .success(savedEnvVar)
        case let .failure(error):
            providerStatusNotices[key] = QuotaStatusNotice(
                kind: .error,
                message: error.localizedMessage(customProviders: quotaSettings.customProviders)
            )
            onUpdate?()
            return .failure(error)
        }
    }
}
