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
        quotaQueue.async { [self] in
            let saved = saveSessionKeyToKeychain(value, forProvider: providerKey)
            let source = currentAPIKeySource(forProvider: providerKey)
            let state = resolveAPIKeyState(
                forProvider: providerKey,
                resolvedSource: source,
                interactionMode: .interactive
            )
            completion(saved, state)
        }
    }

    @discardableResult
    func deleteSessionKeyFromKeychain(forProvider providerKey: String) -> Bool {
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
        quotaQueue.async { [self] in
            let deleted = deleteSessionKeyFromKeychain(forProvider: providerKey)
            let source = currentAPIKeySource(forProvider: providerKey)
            let state = resolveAPIKeyState(
                forProvider: providerKey,
                resolvedSource: source,
                interactionMode: .interactive
            )
            completion(deleted, state)
        }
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
        quotaQueue.async { [self] in
            let saved = saveOAuthTokenToKeychain(payload, forProvider: providerKey)
            let source = currentAPIKeySource(forProvider: providerKey)
            let state = resolveAPIKeyState(
                forProvider: providerKey,
                resolvedSource: source,
                interactionMode: .interactive
            )
            completion(saved, state)
        }
    }

    @discardableResult
    func deleteOAuthTokenFromKeychain(forProvider providerKey: String) -> Bool {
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
        quotaQueue.async { [self] in
            let deleted = deleteOAuthTokenFromKeychain(forProvider: providerKey)
            let source = currentAPIKeySource(forProvider: providerKey)
            let state = resolveAPIKeyState(
                forProvider: providerKey,
                resolvedSource: source,
                interactionMode: .interactive
            )
            completion(deleted, state)
        }
    }

    func exchangeBrowserOAuthCode(
        _ code: String,
        config: BrowserOAuthProviderConfig,
        session: BrowserOAuthSession,
        completion: @escaping (Result<OAuthTokenPayload, Error>) -> Void
    ) {
        quotaQueue.async { [self] in
            do {
                let payload = try BrowserOAuthTokenExchanger.exchangeCode(
                    code,
                    config: config,
                    session: session,
                    runner: directAPIResponseRunner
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
        keychain.readSessionKey(forProvider: providerKey) != nil
    }

    func hasOAuthTokenInKeychain(forProvider providerKey: String) -> Bool {
        keychain.readOAuthToken(forProvider: providerKey) != nil
    }

    func keychainPresence(
        forProvider providerKey: String,
        keychainStore: APIKeyStoring? = nil
    ) -> ProviderKeychainPresence {
        let activeKeychain = keychainStore ?? keychain
        let apiAccount = KeychainStore.providerAccount(for: providerKey)
        return ProviderKeychainPresence(
            hasAPIKey: activeKeychain.readKey(account: apiAccount) != nil,
            hasSessionKey: activeKeychain.readSessionKey(forProvider: providerKey) != nil,
            hasOAuthToken: activeKeychain.readOAuthToken(forProvider: providerKey) != nil
        )
    }

    func loadWebSessionKeychainPresence(
        for providerKeys: [String],
        completion: @escaping ([String: ProviderKeychainPresence]) -> Void
    ) {
        credentialQueue.async { [self] in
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
            _ = deleteAPIKeyFromKeychain(forProvider: providerKey)
            _ = deleteSessionKeyFromKeychain(forProvider: providerKey)
            _ = deleteOAuthTokenFromKeychain(forProvider: providerKey)
            let source = currentAPIKeySource(forProvider: providerKey)
            let presence = keychainPresence(forProvider: providerKey)
            completion(APIKeyState(source: source, hasKeychainKey: presence.hasAPIKey), presence)
        }
    }
}

extension TokscaleService {
    struct ConcurrentQuotaFetchResults {
        var tokscale: Result<[ProviderQuota], Error> = .failure(TokscaleError.binaryNotFound)
        var omp: Result<OmpUsageParser.ParsedResult, TokscaleError>?
        var agy: Result<ProviderQuota?, TokscaleError>?
        var extensions: [(id: String, result: Result<[ProviderQuota], Error>)] = []
        var directAPI: [(provider: String, result: Result<[ProviderQuota], Error>)] = []
        var webSession: [(provider: String, result: Result<[ProviderQuota], Error>)] = []
        var profileTok: [ProviderQuota] = []
        var profileOmp: [ProviderQuota] = []
    }

    func runConcurrentQuotaSources(
        profiles: [AccountProfile],
        extraEnv: [String: String],
        queue: DispatchQueue
    ) -> ConcurrentQuotaFetchResults {
        let group = DispatchGroup()
        let lock = NSLock()
        var results = ConcurrentQuotaFetchResults()

        func dispatch(_ work: @escaping () -> Void) {
            group.enter()
            queue.async {
                defer { group.leave() }
                work()
            }
        }

        func write(_ mutation: () -> Void) {
            lock.lock()
            mutation()
            lock.unlock()
        }

        dispatch { [self] in
            let value = runTokscaleQuota(extraEnvironment: extraEnv)
            write { results.tokscale = value }
        }
        dispatch { [self] in
            let value = runOptionalCLIQuota(tool: .omp) { try OmpUsageParser.parse(data: $0) }
            write { results.omp = value }
        }
        dispatch { [self] in
            let value = runOptionalCLIQuota(tool: .agy) { try AgyUsageParser.parse(data: $0) }
            write { results.agy = value }
        }
        dispatch { [self] in
            let value = runEnabledExtensions(queue: queue)
            write { results.extensions = value }
        }
        dispatch { [self] in
            let value = pollDirectAPIBalances(profiles: profiles, queue: queue)
            write { results.directAPI = value }
        }
        dispatch { [self] in
            let value = pollWebSessionQuotas(profiles: profiles, queue: queue)
            write { results.webSession = value }
        }

        let (profileTok, profileOmp) = pollActiveProfiles(profiles, group: group, queue: queue)
        group.wait()
        results.profileTok = profileTok
        results.profileOmp = profileOmp
        return results
    }

    func pollWebSessionQuotas(
        profiles: [AccountProfile],
        queue: DispatchQueue
    ) -> [(provider: String, result: Result<[ProviderQuota], Error>)] {
        let pausedProviders = Set(
            profiles
                .filter { $0.isPaused && ($0.credentialSource.isDefaultEnvironment || $0.accountKey == $0.providerKey) }
                .map(\.providerKey)
        )
        return WebSessionQuotaPoller.pollAll(
            keychain: keychain.nonInteractive,
            pausedProviderKeys: pausedProviders,
            queue: queue,
            runner: directAPIResponseRunner
        )
    }

    func runWebSessionProbe(
        providerKey: String,
        source: APIKeySource
    ) -> Result<ProviderConnectionProbeResult, Error> {
        let credential: WebSessionCredential? = switch source {
        case .oauthToken:
            keychain.readOAuthToken(forProvider: providerKey).map { .oauthToken($0) }
        case .sessionKey:
            keychain.readSessionKey(forProvider: providerKey).map { .sessionKey($0) }
        default:
            ProviderCredentialRegistry.resolveWebSessionCredential(for: providerKey, keychain: keychain)
        }
        guard let credential else {
            return .failure(ProviderConnectionTestError.missingCredential)
        }
        do {
            let activeCredential = try WebSessionQuotaPoller.refreshOAuthCredentialIfNeeded(
                for: providerKey,
                credential: credential,
                keychain: keychain,
                runner: directAPIResponseRunner
            )
            return ProviderConnectionProbe.probeWebSession(
                providerKey: providerKey,
                credential: activeCredential,
                runner: directAPIResponseRunner
            )
        } catch {
            return .failure(ProviderConnectionProbe.mapToConnectionError(error))
        }
    }
}
