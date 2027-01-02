import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public extension WebSessionQuotaPoller {
    /// Fetches live quota for a single provider asynchronously.
    static func fetchQuotaAsync(
        for rawProviderKey: String,
        credential: WebSessionCredential,
        preferredClaudeOrganizationID: String? = nil,
        timeout: TimeInterval = DirectAPIHTTPTransport.defaultTimeout,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner? = nil
    ) async throws -> ProviderQuota {
        let providerKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        let execute: DirectAPIHTTPTransport.AsyncResponseRunner = runner ?? { request in
            try await DirectAPIHTTPTransport.performRequestAsync(request)
        }

        switch providerKey {
        case "claude":
            return try await fetchClaudeQuotaAsync(
                credential: credential,
                preferredOrganizationID: preferredClaudeOrganizationID,
                timeout: timeout,
                runner: execute
            )
        case "codex":
            return try await fetchCodexQuotaAsync(credential: credential, timeout: timeout, runner: execute)
        case "cursor":
            return try await fetchCursorQuotaAsync(credential: credential, timeout: timeout, runner: execute)
        default:
            throw DirectAPIBalanceError.malformedResponse(
                "Web-session quota polling is not supported for \(providerKey)"
            )
        }
    }

    /// Discovers all Claude organizations accessible under a saved session key asynchronously.
    static func fetchClaudeOrganizationsAsync(
        credential: WebSessionCredential,
        forceRefresh: Bool = false,
        timeout: TimeInterval = DirectAPIHTTPTransport.defaultTimeout,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner? = nil
    ) async throws -> [ClaudeOrganization] {
        guard case let .sessionKey(rawSecret) = credential else {
            throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
        }
        guard let cookieHeader = normalizeCookieHeader(raw: rawSecret, providerKey: "claude") else {
            throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
        }
        let execute: DirectAPIHTTPTransport.AsyncResponseRunner = runner ?? { request in
            try await DirectAPIHTTPTransport.performRequestAsync(request)
        }
        return try await resolveClaudeOrganizationsAsync(
            cookieHeader: cookieHeader,
            forceRefresh: forceRefresh,
            timeout: timeout,
            runner: execute
        )
    }

    /// Refreshes an expired OAuth token asynchronously via `refresh_token` if available and persists it to Keychain.
    static func refreshOAuthCredentialIfNeededAsync(
        for rawProviderKey: String,
        credential: WebSessionCredential,
        keychain: APIKeyStoring,
        now: Date = Date(),
        runner: DirectAPIHTTPTransport.AsyncResponseRunner? = nil
    ) async throws -> WebSessionCredential {
        guard case let .oauthToken(payload) = credential, payload.isExpired(at: now) else {
            return credential
        }
        let providerKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        let oauthConfig = BrowserOAuthProviderConfig.config(for: providerKey)
        guard let refreshToken = payload.refreshToken, let config = oauthConfig else {
            throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
        }
        do {
            let refreshed = try await BrowserOAuthTokenExchanger.refreshTokenAsync(
                refreshToken,
                config: config,
                now: now,
                runner: runner
            )
            _ = keychain.saveOAuthToken(refreshed, forProvider: providerKey)
            return .oauthToken(refreshed)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
        }
    }

    /// Polls all configured web-session providers concurrently using bounded Swift structured concurrency
    /// without blocking GCD worker threads.
    static func pollAllAsync(
        keychain: APIKeyStoring,
        pausedProviderKeys: Set<String> = [],
        preferredClaudeOrganizationID: String? = nil,
        maxConcurrency: Int = defaultMaxConcurrency,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner? = nil,
        cursorStateDBURL: URL? = nil,
        backoffStore: QuotaBackoffStore? = nil,
        ignoreBackoff: Bool = false,
        now: Date = Date()
    ) async -> [(provider: String, result: Result<[ProviderQuota], Error>)] {
        let targets = resolvePollTargets(
            keychain: keychain,
            pausedProviderKeys: pausedProviderKeys,
            cursorStateDBURL: cursorStateDBURL
        )
        let backoff = QuotaBackoffContext(store: backoffStore, ignore: ignoreBackoff, now: now)
        return await QuotaPollingSupport.pollConcurrentlyAsync(
            targets: targets,
            maxConcurrency: maxConcurrency,
            backoff: backoff,
            source: { .webSession(provider: $0.provider) },
            fetch: { target in
                let activeCredential = try await refreshOAuthCredentialIfNeededAsync(
                    for: target.provider,
                    credential: target.credential,
                    keychain: keychain,
                    now: backoff.now,
                    runner: runner
                )
                return try await fetchQuotaAsync(
                    for: target.provider,
                    credential: activeCredential,
                    preferredClaudeOrganizationID: preferredClaudeOrganizationID,
                    runner: runner
                )
            }
        )
    }
}

extension WebSessionQuotaPoller {
    static func executeRequestAsync(
        _ request: URLRequest,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> DirectAPIHTTPResponse {
        try await QuotaPollingSupport.executeMappedRequestAsync(request, runner: runner)
    }
}
