import Foundation

public extension KeychainStore {
    /// Returns the Keychain account identifier for a Z.ai profile.
    /// Preserves `glmAccount` for the default profile and uses
    /// `z.ai-glm-api-key.<profileId>` for added profiles.
    static func glmAccount(forProfileID profileID: String?) -> String {
        guard let profileID else { return glmAccount }
        let trimmed = profileID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return glmAccount }
        return "\(glmAccount).\(trimmed)"
    }

    /// Deterministically maps a canonical or raw provider key to its Keychain account
    /// under `com.zmeter.menubar.provider-keys`, preserving `glmAccount` for Z.ai.
    static func providerAccount(for rawProviderKey: String) -> String {
        let canonical = SubscriptionAttribution.canonicalKey(for: rawProviderKey)
        if canonical == "z.ai" {
            return glmAccount
        }
        let sanitized = sanitizeAccountComponent(canonical.isEmpty ? rawProviderKey : canonical)
        return "provider.\(sanitized).api-key"
    }

    /// Deterministically maps a canonical or raw provider key to its scoped Keychain account
    /// for manual web session keys / Cookie headers under `com.zmeter.menubar.provider-keys`.
    static func providerSessionAccount(for rawProviderKey: String) -> String {
        let canonical = SubscriptionAttribution.canonicalKey(for: rawProviderKey)
        let sanitized = sanitizeAccountComponent(canonical.isEmpty ? rawProviderKey : canonical)
        return "provider.\(sanitized).session-key"
    }

    /// Deterministically maps a canonical or raw provider key to its scoped Keychain account
    /// for system-browser OAuth token payloads under `com.zmeter.menubar.provider-keys`.
    static func providerOAuthAccount(for rawProviderKey: String) -> String {
        let canonical = SubscriptionAttribution.canonicalKey(for: rawProviderKey)
        let sanitized = sanitizeAccountComponent(canonical.isEmpty ? rawProviderKey : canonical)
        return "provider.\(sanitized).oauth-token"
    }

    /// Deterministically maps a local extension secret descriptor to its scoped Keychain
    /// account under `com.zmeter.menubar.provider-keys`.
    /// Uses `:` as a delimiter forbidden in sanitized components to prevent collisions.
    static func extensionSecretAccount(extensionID: String, secretID: String) -> String {
        let extComponent = sanitizeAccountComponent(extensionID)
        let secretComponent = sanitizeAccountComponent(secretID)
        return "ext:\(extComponent):\(secretComponent)"
    }

    /// Returns the legacy dot-delimited Keychain account (`ext.<ext>.<secret>`) for read-only
    /// migration when neither sanitized component contains `.`, avoiding ambiguous collisions.
    static func legacyExtensionSecretAccount(extensionID: String, secretID: String) -> String? {
        let extComponent = sanitizeAccountComponent(extensionID)
        let secretComponent = sanitizeAccountComponent(secretID)
        guard !extComponent.contains("."), !secretComponent.contains(".") else {
            return nil
        }
        return "ext.\(extComponent).\(secretComponent)"
    }

    private static func sanitizeAccountComponent(_ raw: String) -> String {
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(lowered.unicodeScalars.count)
        for scalar in lowered.unicodeScalars {
            let value = scalar.value
            let isAlphaNum = (0x30 ... 0x39).contains(value) || (0x61 ... 0x7A).contains(value)
            let isAllowedPunct = value == 0x2D || value == 0x2E || value == 0x5F
            scalars.append(isAlphaNum || isAllowedPunct ? scalar : UnicodeScalar(0x5F))
        }
        let result = String(String.UnicodeScalarView(scalars))
        return result.isEmpty ? "unknown" : result
    }
}
