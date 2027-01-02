import Foundation
import ZMeterCore

extension Store {
    func hasSessionKeyInKeychain(forProvider rawProviderKey: String) -> Bool {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        if let cached = providerWebCredentialPresence[key] {
            return cached.hasSessionKey
        }
        return keySource(forProvider: key) == .sessionKey
    }

    func hasOAuthTokenInKeychain(forProvider rawProviderKey: String) -> Bool {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        if let cached = providerWebCredentialPresence[key] {
            return cached.hasOAuthToken
        }
        return keySource(forProvider: key) == .oauthToken
    }

    func refreshWebSessionKeychainPresence(for keys: [String], revision: UInt64) {
        service.loadWebSessionKeychainPresence(for: keys) { [weak self] presence in
            DispatchQueue.main.async {
                guard let self, revision == self.apiKeyStateRevision else { return }
                if self.providerWebCredentialPresence != presence {
                    self.providerWebCredentialPresence = presence
                }
                if let claudePresence = presence["claude"] {
                    if claudePresence.hasSessionKey {
                        if self.claudeOrganizations.isEmpty, !self.isLoadingClaudeOrganizations {
                            self.loadClaudeOrganizations(forceRefresh: false)
                        }
                    } else if !self.claudeOrganizations.isEmpty {
                        self.claudeOrganizations = []
                    }
                    if claudePresence.hasOAuthToken {
                        self.refreshClaudeOAuthOrganizationID()
                    } else {
                        self.claudeOAuthOrganizationID = nil
                    }
                }
            }
        }
    }

    func updateWebCredentialPresence(
        for rawProviderKey: String,
        hasAPIKey: Bool? = nil,
        hasSessionKey: Bool? = nil,
        hasOAuthToken: Bool? = nil
    ) {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard !key.isEmpty else { return }
        let current = providerWebCredentialPresence[key] ?? ProviderKeychainPresence(
            hasAPIKey: hasKeychainKey(forProvider: key),
            hasSessionKey: keySource(forProvider: key) == .sessionKey,
            hasOAuthToken: keySource(forProvider: key) == .oauthToken
        )
        providerWebCredentialPresence[key] = ProviderKeychainPresence(
            hasAPIKey: hasAPIKey ?? current.hasAPIKey,
            hasSessionKey: hasSessionKey ?? current.hasSessionKey,
            hasOAuthToken: hasOAuthToken ?? current.hasOAuthToken
        )
    }

    func clearAllCredentialsAndDrafts(forProvider rawProviderKey: String) {
        let targetKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard !targetKey.isEmpty else { return }
        clearProviderKeyDraft(forProvider: targetKey)
        clearSessionKeyDraft(forProvider: targetKey)
        clearCustomEndpointDraft(forProvider: targetKey)
        clearProviderEnvVarDraft(forProvider: targetKey)
        oauthCallbackURLDrafts.removeValue(forKey: targetKey)
        if activeOAuthProviderKey == targetKey {
            cancelBrowserOAuthSignIn(forProvider: targetKey, clearNotice: true)
        }
        providerStatusNotices.removeValue(forKey: targetKey)
        if targetKey == "claude" {
            clearClaudeOrganizationState(clearSavedPreference: true)
            claudeOAuthOrganizationID = nil
        }
        if targetKey == "z.ai" {
            quotaStatusNotice = nil
        }
        quotas.removeAll { ProviderCatalog.normalizeProviderKey($0.canonicalKey) == targetKey }

        let hadAnyKeychain = hasKeychainKey(forProvider: targetKey)
            || hasSessionKeyInKeychain(forProvider: targetKey)
            || hasOAuthTokenInKeychain(forProvider: targetKey)
        guard hadAnyKeychain else { return }

        clearKeychainCredential(
            delete: { completion in
                service.deleteAllProviderCredentialsFromKeychain(forProvider: targetKey) { state, presence in
                    completion((state, presence))
                }
            },
            applyClearedState: { store, result in
                let (state, presence) = result
                store.providerKeySources[targetKey] = state.source
                store.providerKeychainPresence[targetKey] = presence.hasAPIKey
                store.providerWebCredentialPresence[targetKey] = presence
                if targetKey == "z.ai" {
                    store.applyAPIKeyState(state)
                }
            }
        )
    }

    func testProviderConnection(
        forProvider rawProviderKey: String,
        authMode: ProviderAuthMode? = nil,
        overrideAPIKey: String? = nil,
        customEndpoint: CustomProviderEndpointConfig? = nil,
        isCustomEndpointDraft: Bool = false
    ) {
        guard !isTestingAPIKey else { return }
        let targetKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard !targetKey.isEmpty else { return }

        let targetID = "provider-test:\(targetKey)"
        apiKeyStateRevision &+= 1
        let context = APIKeyTestContext(
            targetKey: targetKey,
            targetID: targetID,
            revision: apiKeyStateRevision,
            authMode: authMode
        )
        quotaNoticeGeneration &+= 1
        testingKeyTargetID = targetID
        isTestingAPIKey = true
        providerStatusNotices.removeValue(forKey: targetKey)
        if targetKey == "z.ai" {
            quotaStatusNotice = nil
        }
        runProviderConnectionProbe(
            context: context,
            fromSave: false,
            overrideAPIKey: overrideAPIKey,
            customEndpoint: customEndpoint,
            isCustomEndpointDraft: isCustomEndpointDraft
        )
    }

    func runProviderConnectionProbe(
        context: APIKeyTestContext,
        fromSave: Bool,
        overrideAPIKey: String? = nil,
        customEndpoint: CustomProviderEndpointConfig? = nil,
        isCustomEndpointDraft: Bool = false
    ) {
        let isDraftProbe = overrideAPIKey != nil || isCustomEndpointDraft
        let resolvedCustomEndpoint = customEndpoint ?? customProviderEntry(for: context.targetKey)?.endpoint
        let customName = resolvedCustomEndpoint != nil ? providerDisplayName(for: context.targetKey) : nil
        service.testProviderConnection(
            forProvider: context.targetKey,
            authMode: context.authMode,
            overrideAPIKey: overrideAPIKey,
            customEndpoint: resolvedCustomEndpoint,
            customDisplayName: customName
        ) { [weak self] result in
            DispatchQueue.main.async {
                self?.handleProviderConnectionTestResult(
                    result,
                    context: context,
                    fromSave: fromSave,
                    isDraftProbe: isDraftProbe,
                    isCustomEndpoint: resolvedCustomEndpoint != nil
                )
            }
        }
    }

    private func handleProviderConnectionTestResult(
        _ result: Result<ProviderConnectionProbeResult, Error>,
        context: APIKeyTestContext,
        fromSave: Bool,
        isDraftProbe: Bool,
        isCustomEndpoint: Bool = false
    ) {
        guard context.revision == apiKeyStateRevision else { return }
        isTestingAPIKey = false
        if testingKeyTargetID == context.targetID {
            testingKeyTargetID = nil
        }

        let notice: QuotaStatusNotice
        switch result {
        case let .success(probe):
            if isDraftProbe {
                notice = draftStatusNotice(
                    for: probe,
                    targetKey: context.targetKey,
                    isCustomEndpoint: isCustomEndpoint
                )
            } else {
                applySuccessfulProbeState(probe, context: context)
                mergeProbedQuotas(probe.quotas)
                notice = statusNotice(
                    for: probe,
                    targetKey: context.targetKey,
                    fromSave: fromSave,
                    isCustomEndpoint: isCustomEndpoint
                )
                syncClaudeOrganizationsAfterProbe(probe, targetKey: context.targetKey)
            }
        case let .failure(error):
            if !isDraftProbe, (error as? ProviderConnectionTestError) == .missingCredential {
                applyMissingCredentialState(for: context)
            }
            let errorSource = expectedSource(for: context)
            notice = QuotaStatusNotice(
                kind: .error,
                message: ZMeterLogger.redact(
                    Self.conciseProviderConnectionErrorMessage(from: error, apiKeySource: errorSource)
                )
            )
        }

        providerStatusNotices[context.targetKey] = notice
        if context.targetKey == "z.ai" {
            quotaStatusNotice = notice
        }
        if !isDraftProbe {
            persistSnapshotCache()
            syncWidgetSnapshot(immediateReload: true)
        }
        onUpdate?()
    }

    private func applySuccessfulProbeState(
        _ probe: ProviderConnectionProbeResult,
        context: APIKeyTestContext
    ) {
        let key = context.targetKey
        let preservesExistingAPIKey = probe.source == .environment
            || probe.source == .localConfig
            || (context.authMode != .apiKey && context.authMode != nil)
        let hasAPIKey = probe.source == .keychain || (preservesExistingAPIKey && hasKeychainKey(forProvider: key))
        let hasOAuth = probe.source == .oauthToken || hasOAuthTokenInKeychain(forProvider: key)
        let hasSession = probe.source == .sessionKey || hasSessionKeyInKeychain(forProvider: key)
        providerWebCredentialPresence[key] = ProviderKeychainPresence(
            hasAPIKey: hasAPIKey,
            hasSessionKey: hasSession,
            hasOAuthToken: hasOAuth
        )
        providerKeychainPresence[key] = hasAPIKey
        providerKeySources[key] = effectiveKeySource(
            probedSource: probe.source,
            hasAPIKey: hasAPIKey,
            hasOAuth: hasOAuth,
            hasSession: hasSession
        )
        if key == "z.ai" {
            applyAPIKeyState(APIKeyState(source: providerKeySources[key] ?? probe.source, hasKeychainKey: hasAPIKey))
        }
    }

    private func applyMissingCredentialState(for context: APIKeyTestContext) {
        let key = context.targetKey
        switch context.authMode {
        case .sessionKey:
            updateWebCredentialPresence(for: key, hasSessionKey: false)
        case .browserOAuth:
            updateWebCredentialPresence(for: key, hasOAuthToken: false)
        case .apiKey:
            providerKeychainPresence[key] = false
            updateWebCredentialPresence(for: key, hasAPIKey: false)
            if hasOAuthTokenInKeychain(forProvider: key) {
                providerKeySources[key] = .oauthToken
            } else if hasSessionKeyInKeychain(forProvider: key) {
                providerKeySources[key] = .sessionKey
            } else {
                providerKeySources[key] = APIKeySource.none
            }
        case nil:
            providerKeySources[key] = APIKeySource.none
            providerKeychainPresence[key] = false
            providerWebCredentialPresence[key] = ProviderKeychainPresence()
        }
        if key == "z.ai" {
            applyAPIKeyState(APIKeyState(
                source: providerKeySources[key] ?? .none,
                hasKeychainKey: providerKeychainPresence[key] ?? false
            ))
        }
    }

    private func expectedSource(for context: APIKeyTestContext) -> APIKeySource {
        switch context.authMode {
        case .sessionKey: .sessionKey
        case .browserOAuth: .oauthToken
        case .apiKey: hasKeychainKey(forProvider: context.targetKey) ? .keychain : .none
        case nil: keySource(forProvider: context.targetKey)
        }
    }

    private func effectiveKeySource(
        probedSource: APIKeySource,
        hasAPIKey: Bool,
        hasOAuth: Bool,
        hasSession: Bool
    ) -> APIKeySource {
        if probedSource == .environment || probedSource == .localConfig {
            return probedSource
        }
        if hasAPIKey { return .keychain }
        if hasOAuth { return .oauthToken }
        if hasSession { return .sessionKey }
        return probedSource
    }

    private func mergeProbedQuotas(_ matched: [ProviderQuota]) {
        guard !matched.isEmpty else { return }
        let pausedKeys = Set(accountProfiles.filter(\.isPaused).map(\.accountKey))
        let activeMatched = matched.filter { !pausedKeys.contains($0.accountKey) }
        guard !activeMatched.isEmpty else { return }
        let newKeys = Set(activeMatched.map(\.accountKey))
        let remaining = quotas.filter { !newKeys.contains($0.accountKey) }
        quotas = QuotaParser.merge(tokscale: activeMatched + remaining, omp: [])
        lastSuccessfulQuotaFetch = now()
    }

    private func statusNotice(
        for probe: ProviderConnectionProbeResult,
        targetKey: String,
        fromSave: Bool,
        isCustomEndpoint: Bool = false
    ) -> QuotaStatusNotice {
        switch probe.status {
        case .connectedWithQuota:
            if ProviderCredentialRegistry.descriptor(for: targetKey)?.supportsLocalIDEQuota == true {
                return QuotaStatusNotice(kind: .success, message: L("Local quota updated"))
            }
            if isCustomEndpoint, let summary = Self.verifiedBalanceSummary(for: probe) {
                return QuotaStatusNotice(kind: .success, message: summary)
            }
            return QuotaStatusNotice(kind: .success, message: L("Connected — live quota updated"))
        case .connectedWithoutQuota:
            if ProviderCredentialRegistry.descriptor(for: targetKey) != nil {
                if fromSave {
                    if targetKey == "z.ai" {
                        return QuotaStatusNotice(
                            kind: .warning,
                            message: L("Key saved — no Z.ai quota returned yet")
                        )
                    }
                    let providerName = providerDisplayName(for: targetKey)
                    return QuotaStatusNotice(
                        kind: .warning,
                        message: String(format: L("Key saved — no %@ quota returned yet"), providerName)
                    )
                }
                let providerName = providerDisplayName(for: targetKey)
                return QuotaStatusNotice(
                    kind: .warning,
                    message: String(format: L("No %@ quota returned yet"), providerName)
                )
            }
            return QuotaStatusNotice(kind: .success, message: L("Connected — credentials verified"))
        case .credentialVerifiedNoEndpoint:
            return QuotaStatusNotice(
                kind: .warning,
                message: L("Credential found — no test endpoint for this provider")
            )
        }
    }

    static func conciseProviderConnectionErrorMessage(
        from error: Error,
        apiKeySource: APIKeySource,
        chinese: Bool = prefersChinese
    ) -> String {
        if let localError = error as? LocalIDEQuotaError {
            return localError.localizedUserMessage(chinese: chinese)
        }
        if let directError = error as? DirectAPIBalanceError {
            return directBalanceErrorMessage(directError, apiKeySource: apiKeySource, chinese: chinese)
        }
        if let probeError = error as? ProviderConnectionTestError {
            switch probeError {
            case .missingCredential:
                return missingCredentialMessage(for: apiKeySource, chinese: chinese)
            case .authenticationFailed:
                return authenticationFailedMessage(for: apiKeySource, chinese: chinese)
            case .timedOut:
                return L("Connection test timed out", chinese: chinese)
            case let .httpStatus(code) where code == 429:
                return DirectAPIBalanceError.httpStatus(429).localizedUserMessage(chinese: chinese)
            case let .httpStatus(code):
                return String(format: L("Connection test failed (HTTP %d)", chinese: chinese), code)
            case .networkError:
                return L("Connection test failed — check network and try again", chinese: chinese)
            }
        }
        return conciseQuotaErrorMessage(from: error, apiKeySource: apiKeySource, chinese: chinese)
    }
}
