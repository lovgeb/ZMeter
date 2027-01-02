import Foundation
import ZMeterCore

extension Store {
    var settingsCustomEndpointDrafts: [String: CustomProviderEndpointDraft] {
        get { settingsStore.settingsCustomEndpointDrafts }
        set { settingsStore.settingsCustomEndpointDrafts = newValue }
    }

    func customProviderEntry(for rawProviderKey: String) -> CustomProviderEntry? {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard !key.isEmpty else { return nil }
        return quotaSettings.customProviders.first { $0.key == key }
    }

    func customEndpointDraft(forProvider rawProviderKey: String) -> CustomProviderEndpointDraft {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        if let draft = settingsCustomEndpointDrafts[key] {
            return draft
        }
        return CustomProviderEndpointDraft(from: customProviderEntry(for: key)?.endpoint)
    }

    func setCustomEndpointDraft(_ draft: CustomProviderEndpointDraft, forProvider rawProviderKey: String) {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard !key.isEmpty else { return }
        let baseline = CustomProviderEndpointDraft(from: customProviderEntry(for: key)?.endpoint)
        if draft == baseline {
            settingsCustomEndpointDrafts.removeValue(forKey: key)
        } else if settingsCustomEndpointDrafts[key] != draft {
            settingsCustomEndpointDrafts[key] = draft
        }
    }

    func clearCustomEndpointDraft(forProvider rawProviderKey: String) {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard !key.isEmpty else { return }
        settingsCustomEndpointDrafts.removeValue(forKey: key)
    }

    func hasUnsavedCustomEndpointDraft(forProvider rawProviderKey: String) -> Bool {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard let draft = settingsCustomEndpointDrafts[key] else { return false }
        let baseline = CustomProviderEndpointDraft(from: customProviderEntry(for: key)?.endpoint)
        return draft != baseline
    }

    var hasUnsavedCustomEndpointDrafts: Bool {
        settingsCustomEndpointDrafts.keys.contains { hasUnsavedCustomEndpointDraft(forProvider: $0) }
    }

    func testCustomProviderEndpoint(
        forProvider rawProviderKey: String,
        draft: CustomProviderEndpointDraft,
        overrideAPIKey: String? = nil
    ) {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard !key.isEmpty, let config = draft.toEndpointConfig() else { return }
        let trimmedOverride = overrideAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveOverride = (trimmedOverride?.isEmpty == false) ? trimmedOverride : nil
        testProviderConnection(
            forProvider: key,
            authMode: .apiKey,
            overrideAPIKey: effectiveOverride,
            customEndpoint: config,
            isCustomEndpointDraft: hasUnsavedCustomEndpointDraft(forProvider: key) || effectiveOverride != nil
        )
    }

    @discardableResult
    func saveCustomProviderConfiguration(
        forProvider rawProviderKey: String,
        rawAPIKey: String,
        draft: CustomProviderEndpointDraft,
        rawEnvVar: String? = nil
    ) async -> Bool {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard !key.isEmpty else { return false }

        if let rawEnvVar {
            guard case .success = persistProviderEnvVar(rawEnvVar, forProvider: key) else {
                return false
            }
        }

        let trimmedKey = rawAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpointConfig = draft.toEndpointConfig()
        let isPollingReady = endpointConfig?.isConfigured == true && draft.readiness(hasAPIKey: true).isReadyForPolling
        let hasIncompleteEndpoint = draft.hasAnyEndpointInput && !isPollingReady

        var nextSettings = quotaSettings
        nextSettings.updateCustomProviderEndpoint(endpointConfig, forKey: key)
        applyQuotaSettings(nextSettings)
        if endpointConfig != nil || !draft.hasAnyValuePath {
            clearCustomEndpointDraft(forProvider: key)
        }

        if !trimmedKey.isEmpty {
            return await saveCustomProviderKeyAndEndpoint(
                trimmedKey: trimmedKey,
                forProvider: key,
                endpointConfig: endpointConfig,
                isPollingReady: isPollingReady,
                hasIncompleteEndpoint: hasIncompleteEndpoint
            )
        }

        if let endpointConfig, isPollingReady {
            finalizeConfiguredCustomEndpointSave(forProvider: key, endpointConfig: endpointConfig)
            return true
        }

        quotas.removeAll { ProviderCatalog.normalizeProviderKey($0.canonicalKey) == key }
        providerStatusNotices[key] = customProviderSaveNoticeWithoutEndpoint(
            forProvider: key,
            hasIncompleteEndpoint: hasIncompleteEndpoint
        )
        onUpdate?()
        return true
    }

    private func saveCustomProviderKeyAndEndpoint(
        trimmedKey: String,
        forProvider key: String,
        endpointConfig: CustomProviderEndpointConfig?,
        isPollingReady: Bool,
        hasIncompleteEndpoint: Bool
    ) async -> Bool {
        if let endpointConfig, isPollingReady {
            return await saveAndTestAPIKey(
                trimmedKey,
                forProvider: key,
                customEndpoint: endpointConfig
            )
        }
        let saved = await saveAPIKeyOnly(trimmedKey, forProvider: key)
        if saved, hasIncompleteEndpoint {
            quotas.removeAll { ProviderCatalog.normalizeProviderKey($0.canonicalKey) == key }
            providerStatusNotices[key] = incompleteCustomEndpointWarningNotice()
            onUpdate?()
        }
        return saved
    }

    private func finalizeConfiguredCustomEndpointSave(
        forProvider key: String,
        endpointConfig: CustomProviderEndpointConfig
    ) {
        let hasSavedCred = hasKeychainKey(forProvider: key) || keySource(forProvider: key) != .none
        if hasSavedCred {
            testProviderConnection(
                forProvider: key,
                authMode: .apiKey,
                overrideAPIKey: nil,
                customEndpoint: endpointConfig,
                isCustomEndpointDraft: false
            )
        } else {
            providerStatusNotices[key] = QuotaStatusNotice(
                kind: .warning,
                message: L("Endpoint saved — add an API key to poll")
            )
            onUpdate?()
        }
    }

    private func incompleteCustomEndpointWarningNotice() -> QuotaStatusNotice {
        let key = "Endpoint saved — polling is paused until both a valid URL and at least one JSON value path are set."
        return QuotaStatusNotice(kind: .warning, message: L(key))
    }

    private func customProviderSaveNoticeWithoutEndpoint(
        forProvider key: String,
        hasIncompleteEndpoint: Bool
    ) -> QuotaStatusNotice {
        if hasIncompleteEndpoint {
            return incompleteCustomEndpointWarningNotice()
        }
        let hasSavedKey = hasKeychainKey(forProvider: key)
        if let envVar = quotaSettings.customEnvironmentVariable(forProvider: key) {
            return QuotaStatusNotice(
                kind: .success,
                message: hasSavedKey
                    ? String(format: L("Saved in Keychain and wired to %@."), envVar)
                    : String(format: L("Runtime env var set to %@."), envVar)
            )
        }
        if hasSavedKey {
            return QuotaStatusNotice(
                kind: .info,
                message: L("Saved in Keychain (not wired to runtime. Add an env var to inject into tokscale).")
            )
        }
        return QuotaStatusNotice(kind: .success, message: L("Endpoint settings saved"))
    }

    func draftStatusNotice(
        for probe: ProviderConnectionProbeResult,
        targetKey: String,
        isCustomEndpoint: Bool = false
    ) -> QuotaStatusNotice {
        switch probe.status {
        case .connectedWithQuota:
            if isCustomEndpoint, let summary = Self.verifiedBalanceSummary(for: probe) {
                return QuotaStatusNotice(kind: .success, message: summary)
            }
            return QuotaStatusNotice(
                kind: .success,
                message: L("Draft verified — click Save & Test to store in Keychain")
            )
        case .connectedWithoutQuota:
            if ProviderCredentialRegistry.descriptor(for: targetKey) != nil {
                let providerName = providerDisplayName(for: targetKey)
                return QuotaStatusNotice(
                    kind: .warning,
                    message: String(
                        format: L("Draft tested — no %@ quota returned yet. Click Save & Test to store in Keychain"),
                        providerName
                    )
                )
            }
            return QuotaStatusNotice(
                kind: .success,
                message: L("Draft verified — click Save & Test to store in Keychain")
            )
        case .credentialVerifiedNoEndpoint:
            return QuotaStatusNotice(
                kind: .warning,
                message: L("Credential found — no test endpoint for this provider")
            )
        }
    }

    static func verifiedBalanceSummary(
        for probe: ProviderConnectionProbeResult,
        chinese: Bool = prefersChinese
    ) -> String? {
        guard let quota = probe.quotas.first,
              let metric = quota.metrics.first,
              let value = metric.remainingLabel,
              !value.isEmpty else { return nil }
        let label = L(metric.label, chinese: chinese)
        if let pct = metric.remainingPercent, pct.isFinite {
            let roundedPct = Int(min(max(pct.rounded(), 0), 100))
            return String(
                format: L("Verified: %@ %@ (%d%% left)", chinese: chinese),
                label,
                value,
                roundedPct
            )
        }
        return String(format: L("Verified: %@ %@", chinese: chinese), label, value)
    }

    static func directBalanceErrorMessage(
        _ error: DirectAPIBalanceError,
        apiKeySource: APIKeySource,
        chinese: Bool
    ) -> String {
        switch error {
        case .invalidURL:
            L("Invalid HTTPS endpoint URL", chinese: chinese)
        case .authenticationFailed:
            authenticationFailedMessage(for: apiKeySource, chinese: chinese)
        case let .httpStatus(code):
            String(format: L("Connection test failed (HTTP %d)", chinese: chinese), code)
        case .timedOut:
            L("Connection test timed out", chinese: chinese)
        case .disallowedRedirect:
            L("Disallowed HTTP redirect", chinese: chinese)
        case .responseTooLarge, .malformedResponse:
            error.redactedDescription
        case .networkError:
            L("Connection test failed — check network and try again", chinese: chinese)
        case .rateLimited:
            L("Quota request rate limited", chinese: chinese)
        }
    }

    static func missingCredentialMessage(for source: APIKeySource, chinese: Bool) -> String {
        switch source {
        case .sessionKey:
            L("No session key found for this provider", chinese: chinese)
        case .oauthToken:
            L("Not signed in — click Sign In to connect via Browser OAuth", chinese: chinese)
        default:
            L("No API key found for this provider", chinese: chinese)
        }
    }

    static func authenticationFailedMessage(for source: APIKeySource, chinese: Bool) -> String {
        switch source {
        case .sessionKey:
            L("Session expired or invalid — paste a fresh session key", chinese: chinese)
        case .oauthToken:
            L("Browser OAuth session expired — sign in again", chinese: chinese)
        default:
            L("Authentication failed — check your API key", chinese: chinese)
        }
    }
}
