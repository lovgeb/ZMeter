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
            completion(saved, APIKeyState(source: source, hasKeychainKey: source == .keychain))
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
            completion(deleted, APIKeyState(source: source, hasKeychainKey: source == .keychain))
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
            completion(saved, APIKeyState(source: source, hasKeychainKey: source == .keychain))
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
            completion(deleted, APIKeyState(source: source, hasKeychainKey: source == .keychain))
        }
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
        keychain.readSessionKey(forProvider: providerKey) != nil
    }

    func hasOAuthTokenInKeychain(forProvider providerKey: String) -> Bool {
        keychain.readOAuthToken(forProvider: providerKey) != nil
    }

    func keychainPresence(forProvider providerKey: String) -> ProviderKeychainPresence {
        ProviderKeychainPresence(
            hasAPIKey: hasKeychainAPIKey(forProvider: providerKey),
            hasSessionKey: hasSessionKeyInKeychain(forProvider: providerKey),
            hasOAuthToken: hasOAuthTokenInKeychain(forProvider: providerKey)
        )
    }

    func loadWebSessionKeychainPresence(
        for providerKeys: [String],
        completion: @escaping ([String: ProviderKeychainPresence]) -> Void
    ) {
        credentialQueue.async { [self] in
            var result: [String: ProviderKeychainPresence] = [:]
            for rawKey in providerKeys {
                let key = ProviderCatalog.normalizeProviderKey(rawKey)
                guard !key.isEmpty, result[key] == nil else { continue }
                result[key] = keychainPresence(forProvider: key)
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

    func runConcurrentQuotaSourcesAsync(
        profiles: [AccountProfile],
        extraEnv: [String: String],
        queue: DispatchQueue
    ) async -> ConcurrentQuotaFetchResults {
        async let tokscale = runOnDispatchQueue(queue) { [self] in
            runTokscaleQuota(extraEnvironment: extraEnv)
        }
        async let omp = runOnDispatchQueue(queue) { [self] in
            runOptionalCLIQuota(tool: .omp) { try OmpUsageParser.parse(data: $0) }
        }
        async let agy = runOnDispatchQueue(queue) { [self] in
            runOptionalCLIQuota(tool: .agy) { try AgyUsageParser.parse(data: $0) }
        }
        async let extensions = runOnDispatchQueue(queue) { [self] in
            runEnabledExtensions(queue: queue)
        }
        async let profileResults = runOnDispatchQueue(queue) { [self] in
            pollActiveProfiles(profiles, group: DispatchGroup(), queue: queue)
        }
        async let directAPI = pollDirectAPIBalancesAsync(profiles: profiles)
        async let webSession = pollWebSessionQuotasAsync(profiles: profiles)

        let (profileTok, profileOmp) = await profileResults
        return await ConcurrentQuotaFetchResults(
            tokscale: tokscale,
            omp: omp,
            agy: agy,
            extensions: extensions,
            directAPI: directAPI,
            webSession: webSession,
            profileTok: profileTok,
            profileOmp: profileOmp
        )
    }

    private func runOnDispatchQueue<T>(
        _ queue: DispatchQueue,
        _ work: @escaping () -> T
    ) async -> T {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: work())
            }
        }
    }

    func pollWebSessionQuotasAsync(
        profiles: [AccountProfile]
    ) async -> [(provider: String, result: Result<[ProviderQuota], Error>)] {
        let pausedProviders = Set(
            profiles
                .filter { $0.isPaused && ($0.credentialSource.isDefaultEnvironment || $0.accountKey == $0.providerKey) }
                .map(\.providerKey)
        )
        return await WebSessionQuotaPoller.pollAllAsync(
            keychain: keychain,
            pausedProviderKeys: pausedProviders,
            runner: resolvedAsyncDirectAPIRunner
        )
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
            keychain: keychain,
            pausedProviderKeys: pausedProviders,
            queue: queue,
            runner: directAPIResponseRunner
        )
    }

    func runWebSessionProbeAsync(
        providerKey: String,
        source: APIKeySource
    ) async -> Result<ProviderConnectionProbeResult, Error> {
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
            let activeCredential = try await WebSessionQuotaPoller.refreshOAuthCredentialIfNeededAsync(
                for: providerKey,
                credential: credential,
                keychain: keychain,
                runner: resolvedAsyncDirectAPIRunner
            )
            return await ProviderConnectionProbe.probeWebSessionAsync(
                providerKey: providerKey,
                credential: activeCredential,
                runner: resolvedAsyncDirectAPIRunner
            )
        } catch {
            return .failure(ProviderConnectionProbe.mapToConnectionError(error))
        }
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
