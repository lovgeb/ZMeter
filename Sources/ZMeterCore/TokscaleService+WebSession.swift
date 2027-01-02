import Foundation

public extension TokscaleService {
    @discardableResult
    func saveSessionKeyToKeychain(_ value: String, forProvider providerKey: String) -> Bool {
        let saved = keychain.saveSessionKey(value, forProvider: providerKey)
        if saved, let cookie = WebSessionQuotaPoller.normalizeCookieHeader(raw: value, providerKey: providerKey) {
            let account = KeychainStore.providerSessionAccount(for: providerKey)
            ZMeterLogger.registerSensitiveValue(cookie, forKey: "\(account).cookie")
        }
        return saved
    }

    func saveSessionKeyToKeychain(
        _ value: String,
        forProvider providerKey: String,
        completion: @escaping (Bool, APIKeyState) -> Void
    ) {
        performQuotaQueueKeychainMutation(
            forProvider: providerKey,
            mutation: { [self] in saveSessionKeyToKeychain(value, forProvider: providerKey) },
            completion: completion
        )
    }

    /// Invalidates cached local credential probes (`gh auth token`, Cursor, and Windsurf `state.vscdb`).
    func invalidateLocalCredentialCaches() {
        ProviderCredentialRegistry.invalidateGitHubCLITokenCache()
        CursorLocalTokenReader.invalidateCache()
        WindsurfLocalQuotaReader.invalidateCache()
    }

    @discardableResult
    func deleteSessionKeyFromKeychain(forProvider providerKey: String) -> Bool {
        invalidateLocalCredentialCaches()
        let deleted = keychain.deleteSessionKey(forProvider: providerKey)
        if deleted {
            _ = resolveAPIKeyWithSource(forProvider: providerKey)
        }
        return deleted
    }

    func deleteSessionKeyFromKeychain(
        forProvider providerKey: String,
        completion: @escaping (Bool, APIKeyState) -> Void
    ) {
        performQuotaQueueKeychainMutation(
            forProvider: providerKey,
            mutation: { [self] in deleteSessionKeyFromKeychain(forProvider: providerKey) },
            completion: completion
        )
    }

    @discardableResult
    func saveOAuthTokenToKeychain(_ payload: OAuthTokenPayload, forProvider providerKey: String) -> Bool {
        keychain.saveOAuthToken(payload, forProvider: providerKey)
    }

    func saveOAuthTokenToKeychain(
        _ payload: OAuthTokenPayload,
        forProvider providerKey: String,
        completion: @escaping (Bool, APIKeyState) -> Void
    ) {
        performQuotaQueueKeychainMutation(
            forProvider: providerKey,
            mutation: { [self] in saveOAuthTokenToKeychain(payload, forProvider: providerKey) },
            completion: completion
        )
    }

    @discardableResult
    func deleteOAuthTokenFromKeychain(forProvider providerKey: String) -> Bool {
        invalidateLocalCredentialCaches()
        let deleted = keychain.deleteOAuthToken(forProvider: providerKey)
        if deleted {
            _ = resolveAPIKeyWithSource(forProvider: providerKey)
        }
        return deleted
    }

    func deleteOAuthTokenFromKeychain(
        forProvider providerKey: String,
        completion: @escaping (Bool, APIKeyState) -> Void
    ) {
        performQuotaQueueKeychainMutation(
            forProvider: providerKey,
            mutation: { [self] in deleteOAuthTokenFromKeychain(forProvider: providerKey) },
            completion: completion
        )
    }

    func exchangeBrowserOAuthCode(
        _ code: String,
        config: BrowserOAuthProviderConfig,
        session: BrowserOAuthSession,
        completion: @escaping (Result<OAuthTokenPayload, Error>) -> Void
    ) {
        Task(priority: .utility) { [self] in
            do {
                let payload = try await BrowserOAuthTokenExchanger.exchangeCodeAsync(
                    code,
                    config: config,
                    session: session,
                    runner: resolvedAsyncDirectAPIRunner
                )
                guard saveOAuthTokenToKeychain(payload, forProvider: config.providerKey) else {
                    completion(.failure(BrowserOAuthError.tokenExchangeFailed(
                        "Failed to save OAuth token to Keychain"
                    )))
                    return
                }
                completion(.success(payload))
            } catch {
                completion(.failure(error))
            }
        }
    }

    func hasSessionKeyInKeychain(forProvider providerKey: String) -> Bool {
        guard ProviderAuthMode.supportsSessionKey(for: providerKey) else { return false }
        return keychain.readSessionKey(forProvider: providerKey) != nil
    }

    func hasOAuthTokenInKeychain(forProvider providerKey: String) -> Bool {
        guard ProviderAuthMode.supportsBrowserOAuth(for: providerKey) else { return false }
        return keychain.readOAuthToken(forProvider: providerKey) != nil
    }

    func keychainPresence(
        forProvider providerKey: String,
        keychainStore: APIKeyStoring? = nil
    ) -> ProviderKeychainPresence {
        let activeKeychain = keychainStore ?? keychain
        let apiAccount = KeychainStore.providerAccount(for: providerKey)
        return ProviderKeychainPresence(
            hasAPIKey: activeKeychain.readKey(account: apiAccount) != nil,
            hasSessionKey: ProviderAuthMode.supportsSessionKey(for: providerKey)
                && activeKeychain.readSessionKey(forProvider: providerKey) != nil,
            hasOAuthToken: ProviderAuthMode.supportsBrowserOAuth(for: providerKey)
                && activeKeychain.readOAuthToken(forProvider: providerKey) != nil
        )
    }

    func loadWebSessionKeychainPresence(
        for providerKeys: [String],
        completion: @escaping ([String: ProviderKeychainPresence]) -> Void
    ) {
        credentialQueue.async { [self] in
            keychain.preloadCache()
            let backgroundKeychain = keychain.nonInteractive
            var result: [String: ProviderKeychainPresence] = [:]
            for rawKey in providerKeys {
                let key = ProviderCatalog.normalizeProviderKey(rawKey)
                guard !key.isEmpty, result[key] == nil else { continue }
                result[key] = keychainPresence(forProvider: key, keychainStore: backgroundKeychain)
            }
            completion(result)
        }
    }

    func deleteAllProviderCredentialsFromKeychain(
        forProvider providerKey: String,
        completion: @escaping (APIKeyState, ProviderKeychainPresence) -> Void
    ) {
        credentialQueue.async { [self] in
            invalidateLocalCredentialCaches()
            _ = deleteAPIKeyFromKeychain(forProvider: providerKey)
            _ = deleteSessionKeyFromKeychain(forProvider: providerKey)
            _ = deleteOAuthTokenFromKeychain(forProvider: providerKey)
            let source = currentAPIKeySource(forProvider: providerKey)
            let presence = keychainPresence(forProvider: providerKey)
            completion(APIKeyState(source: source, hasKeychainKey: presence.hasAPIKey), presence)
        }
    }

    func discoverClaudeOrganizations(
        forceRefresh: Bool = false,
        completion: @escaping (Result<[ClaudeOrganization], Error>) -> Void
    ) {
        Task(priority: .utility) { [self] in
            let nonInteractiveKey = keychain.nonInteractive.readSessionKey(forProvider: "claude")
            guard let sessionKey = nonInteractiveKey ?? keychain.readSessionKey(forProvider: "claude") else {
                completion(.failure(ProviderConnectionTestError.missingCredential))
                return
            }
            do {
                let organizations = try await WebSessionQuotaPoller.fetchClaudeOrganizationsAsync(
                    credential: .sessionKey(sessionKey),
                    forceRefresh: forceRefresh,
                    runner: resolvedAsyncDirectAPIRunner
                )
                completion(.success(organizations))
            } catch {
                completion(.failure(ProviderConnectionProbe.mapToConnectionError(error)))
            }
        }
    }

    func loadClaudeOAuthOrganizationID(completion: @escaping (String?) -> Void) {
        credentialQueue.async { [self] in
            let orgID = keychain.nonInteractive.readOAuthToken(forProvider: "claude")?.organizationID
            completion(orgID)
        }
    }

    func invalidateClaudeWebSessionBackoff() {
        backoffStore.recordSuccess(for: .webSession(provider: "claude"))
    }
}

private extension TokscaleService {
    func performQuotaQueueKeychainMutation(
        forProvider providerKey: String,
        mutation: @escaping () -> Bool,
        completion: @escaping (Bool, APIKeyState) -> Void
    ) {
        quotaQueue.async { [self] in
            let succeeded = mutation()
            let source = currentAPIKeySource(forProvider: providerKey)
            let state = resolveAPIKeyState(
                forProvider: providerKey,
                resolvedSource: source,
                interactionMode: .interactive
            )
            completion(succeeded, state)
        }
    }
}

extension TokscaleService {
    func pollWebSessionQuotasAsync(
        profiles: [AccountProfile],
        ignoreBackoff: Bool = false,
        preferredClaudeOrganizationID: String? = nil
    ) async -> [(provider: String, result: Result<[ProviderQuota], Error>)] {
        let pausedProviders = Set(
            profiles
                .filter { $0.isPaused && ($0.credentialSource.isDefaultEnvironment || $0.accountKey == $0.providerKey) }
                .map(\.providerKey)
        )
        let resolvedClaudeOrgID = preferredClaudeOrganizationID
            ?? QuotaDisplayPersistence.load(from: userDefaults).claudeOrganizationID
        return await WebSessionQuotaPoller.pollAllAsync(
            keychain: keychain.nonInteractive,
            pausedProviderKeys: pausedProviders,
            preferredClaudeOrganizationID: resolvedClaudeOrgID,
            runner: resolvedAsyncDirectAPIRunner,
            cursorStateDBURL: cursorStateDBURL,
            backoffStore: backoffStore,
            ignoreBackoff: ignoreBackoff,
            now: now()
        )
    }

    func runWebSessionProbeAsync(
        providerKey: String,
        source: APIKeySource,
        preferredClaudeOrganizationID: String? = nil
    ) async -> Result<ProviderConnectionProbeResult, Error> {
        let credential: WebSessionCredential? = switch source {
        case .oauthToken:
            keychain.readOAuthToken(forProvider: providerKey).map { .oauthToken($0) }
        case .sessionKey:
            keychain.readSessionKey(forProvider: providerKey).map { .sessionKey($0) }
                ?? ProviderCredentialRegistry.resolveLocalWebSessionCredential(
                    for: providerKey,
                    cursorStateDBURL: cursorStateDBURL
                )
        default:
            ProviderCredentialRegistry.resolveWebSessionCredential(
                for: providerKey,
                keychain: keychain,
                cursorStateDBURL: cursorStateDBURL
            )
        }
        guard let credential else {
            return .failure(ProviderConnectionTestError.missingCredential)
        }
        let resolvedClaudeOrgID = preferredClaudeOrganizationID
            ?? QuotaDisplayPersistence.load(from: userDefaults).claudeOrganizationID
        do {
            let activeCredential = try await WebSessionQuotaPoller.refreshOAuthCredentialIfNeededAsync(
                for: providerKey,
                credential: credential,
                keychain: keychain,
                runner: resolvedAsyncDirectAPIRunner
            )
            return await ProviderConnectionProbe.probeWebSessionAsync(
                providerKey: providerKey,
                credential: activeCredential,
                preferredClaudeOrganizationID: resolvedClaudeOrgID,
                runner: resolvedAsyncDirectAPIRunner
            )
        } catch {
            return .failure(ProviderConnectionProbe.mapToConnectionError(error))
        }
    }
}
