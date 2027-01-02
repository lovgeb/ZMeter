import Foundation

public extension QuotaDisplaySettings {
    /// Returns the configured custom runtime environment variable for a custom or unmapped catalog provider.
    func customEnvironmentVariable(forProvider rawKey: String) -> String? {
        let key = ProviderCatalog.normalizeProviderKey(rawKey)
        guard !key.isEmpty else { return nil }
        if let customEntry = customProviders.first(where: { $0.key == key }) {
            return ProviderEnvironmentVariableValidator.sanitize(customEntry.environmentVariable)
        }
        return ProviderEnvironmentVariableValidator.sanitize(customProviderEnvVars[key])
    }

    /// Merged map of all valid custom and unmapped catalog provider key -> runtime env var bindings.
    var allCustomProviderEnvironmentVariables: [String: String] {
        var combined: [String: String] = [:]
        var claimedEnvVars = Set<String>()

        for entry in customProviders {
            guard let cleanEntry = entry.sanitized,
                  !ProviderCatalog.isReservedProviderKey(cleanEntry.key),
                  let envVar = ProviderEnvironmentVariableValidator.sanitize(cleanEntry.environmentVariable),
                  claimedEnvVars.insert(envVar).inserted else { continue }
            combined[cleanEntry.key] = envVar
        }

        for rawKey in customProviderEnvVars.keys.sorted() {
            let key = ProviderCatalog.normalizeProviderKey(rawKey)
            guard !key.isEmpty,
                  combined[key] == nil,
                  ProviderCredentialRegistry.descriptor(for: key) == nil,
                  ProviderCredentialRegistry.extraProviderEnvironmentVariables[key] == nil,
                  let envVar = ProviderEnvironmentVariableValidator.sanitize(customProviderEnvVars[rawKey]),
                  claimedEnvVars.insert(envVar).inserted else { continue }
            combined[key] = envVar
        }

        return combined
    }

    /// Validates and updates the optional runtime environment variable for a custom or unmapped catalog provider.
    /// Passing `nil` or a whitespace-only string clears any existing binding.
    @discardableResult
    mutating func updateCustomEnvironmentVariable(
        _ rawEnvVar: String?,
        forProvider rawKey: String
    ) -> Result<String?, ProviderEnvVarValidationError> {
        let key = ProviderCatalog.normalizeProviderKey(rawKey)
        guard !key.isEmpty else { return .success(nil) }

        let trimmed = rawEnvVar?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            if let index = customProviders.firstIndex(where: { $0.key == key }) {
                customProviders[index].environmentVariable = nil
            } else {
                customProviderEnvVars.removeValue(forKey: key)
            }
            return .success(nil)
        }

        switch ProviderEnvironmentVariableValidator.validate(
            trimmed,
            forProvider: key,
            existingCustomBindings: allCustomProviderEnvironmentVariables
        ) {
        case let .failure(error):
            return .failure(error)
        case let .success(validEnvVar):
            if let index = customProviders.firstIndex(where: { $0.key == key }) {
                customProviders[index].environmentVariable = validEnvVar
            } else {
                customProviderEnvVars[key] = validEnvVar
            }
            return .success(validEnvVar)
        }
    }
}

extension QuotaDisplaySettings {
    static func sanitizeCustomProviderEnvVars(
        _ raw: [String: String],
        customProviders: [CustomProviderEntry] = []
    ) -> [String: String] {
        var claimedEnvVars = Set<String>()
        var customKeys = Set<String>()
        for entry in customProviders {
            guard let clean = entry.sanitized else { continue }
            customKeys.insert(clean.key)
            if let envVar = ProviderEnvironmentVariableValidator.sanitize(clean.environmentVariable) {
                claimedEnvVars.insert(envVar)
            }
        }

        var result: [String: String] = [:]
        for rawKey in raw.keys.sorted() {
            let key = ProviderCatalog.normalizeProviderKey(rawKey)
            guard !key.isEmpty,
                  result[key] == nil,
                  !customKeys.contains(key),
                  ProviderCredentialRegistry.descriptor(for: key) == nil,
                  ProviderCredentialRegistry.extraProviderEnvironmentVariables[key] == nil,
                  let envVar = ProviderEnvironmentVariableValidator.sanitize(raw[rawKey]),
                  claimedEnvVars.insert(envVar).inserted else { continue }
            result[key] = envVar
        }
        return result
    }
}
