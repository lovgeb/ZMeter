import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public extension WebSessionQuotaPoller {
    /// Fetches live quota for a single provider asynchronously.
    static func fetchQuotaAsync(
        for rawProviderKey: String,
        credential: WebSessionCredential,
        timeout: TimeInterval = DirectAPIHTTPTransport.defaultTimeout,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner? = nil
    ) async throws -> ProviderQuota {
        let providerKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        let execute: DirectAPIHTTPTransport.AsyncResponseRunner = runner ?? { request in
            try await DirectAPIHTTPTransport.performRequestAsync(request)
        }

        switch providerKey {
        case "claude":
            return try await fetchClaudeQuotaAsync(credential: credential, timeout: timeout, runner: execute)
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
        maxConcurrency: Int = defaultMaxConcurrency,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner? = nil,
        cursorStateDBURL: URL? = nil
    ) async -> [(provider: String, result: Result<[ProviderQuota], Error>)] {
        let targets = resolvePollTargets(
            keychain: keychain,
            pausedProviderKeys: pausedProviderKeys,
            cursorStateDBURL: cursorStateDBURL
        )
        guard !targets.isEmpty else { return [] }

        let limit = max(1, maxConcurrency)
        var slots: [(provider: String, result: Result<[ProviderQuota], Error>)?] = Array(
            repeating: nil,
            count: targets.count
        )

        await withTaskGroup(of: (Int, String, Result<[ProviderQuota], Error>).self) { group in
            var nextIndex = 0

            func enqueueNext() {
                guard nextIndex < targets.count, !Task.isCancelled else { return }
                let index = nextIndex
                let target = targets[index]
                nextIndex += 1
                group.addTask {
                    let outcome: Result<[ProviderQuota], Error>
                    do {
                        try Task.checkCancellation()
                        let activeCredential = try await refreshOAuthCredentialIfNeededAsync(
                            for: target.provider,
                            credential: target.credential,
                            keychain: keychain,
                            runner: runner
                        )
                        let quota = try await fetchQuotaAsync(
                            for: target.provider,
                            credential: activeCredential,
                            runner: runner
                        )
                        outcome = .success([quota])
                    } catch {
                        outcome = .failure(DirectAPIHTTPTransport.mapTransportError(error))
                    }
                    return (index, target.provider, outcome)
                }
            }

            for _ in 0 ..< min(limit, targets.count) {
                enqueueNext()
            }

            for await (index, provider, outcome) in group {
                slots[index] = (provider: provider, result: outcome)
                enqueueNext()
            }
        }

        return slots.compactMap { $0 }
    }
}

extension WebSessionQuotaPoller {
    static func executeRequestAsync(
        _ request: URLRequest,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> DirectAPIHTTPResponse {
        do {
            return try await runner(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw DirectAPIHTTPTransport.mapTransportError(error)
        }
    }
}
