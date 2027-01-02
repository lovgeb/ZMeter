import CryptoKit
import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Direct web-session and browser-OAuth quota poller using ephemeral no-cookie URLSession instances.
/// Never reads third-party browser cookie databases or requests Full Disk Access.
public enum WebSessionQuotaPoller {
    public static let defaultMaxConcurrency = 3
    public static let supportedProviderKeys: [String] = [
        "claude",
        "codex",
        "cursor"
    ]

    static let claudeOrgsURLString = "https://claude.ai/api/organizations"
    static let claudeOAuthUsageURLString = "https://api.anthropic.com/api/oauth/usage"
    static let codexUsageURLString = "https://chatgpt.com/backend-api/wham/usage"
    static let cursorUsageSummaryURLString = "https://cursor.com/api/usage-summary"

    private static let orgCacheLock = NSLock()
    private static var claudeOrgCache: [String: String] = [:]

    /// Normalizes a user-pasted `sessionKey` token or `Cookie:` header string into a safe
    /// single-line HTTP `Cookie` header value and registers it with `ZMeterLogger`.
    public static func normalizeCookieHeader(raw: String, providerKey rawProviderKey: String) -> String? {
        let providerKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        var cleaned = raw
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        if cleaned.lowercased().hasPrefix("cookie:") {
            cleaned = String(cleaned.dropFirst("cookie:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !cleaned.isEmpty else { return nil }

        let account = KeychainStore.providerSessionAccount(for: providerKey)
        ZMeterLogger.registerSensitiveValue(cleaned, forKey: account)

        let headerValue: String
        if cleaned.contains("=") {
            headerValue = cleaned
        } else {
            let cookieName = defaultCookieName(for: providerKey)
            headerValue = "\(cookieName)=\(cleaned)"
        }
        ZMeterLogger.registerSensitiveValue(headerValue, forKey: "\(account).cookie")
        return headerValue
    }

    public static func makeSessionRequest(
        url: URL,
        cookieHeader: String,
        timeout: TimeInterval = DirectAPIHTTPTransport.defaultTimeout,
        additionalHeaders: [String: String] = [:]
    ) -> URLRequest {
        QuotaPollingSupport.makeJSONGetRequest(
            url: url,
            timeout: timeout,
            httpShouldHandleCookies: false,
            headers: ["Cookie": cookieHeader],
            additionalHeaders: additionalHeaders
        )
    }

    public static func makeOAuthRequest(
        url: URL,
        accessToken: String,
        tokenType: String = "Bearer",
        timeout: TimeInterval = DirectAPIHTTPTransport.defaultTimeout,
        additionalHeaders: [String: String] = [:]
    ) -> URLRequest {
        QuotaPollingSupport.makeJSONGetRequest(
            url: url,
            timeout: timeout,
            httpShouldHandleCookies: false,
            headers: ["Authorization": "\(tokenType) \(accessToken)"],
            additionalHeaders: additionalHeaders
        )
    }

    /// Fetches live quota for a single provider authenticated by a manual session key or OAuth token.
    public static func fetchQuota(
        for rawProviderKey: String,
        credential: WebSessionCredential,
        timeout: TimeInterval = DirectAPIHTTPTransport.defaultTimeout,
        runner: DirectAPIHTTPTransport.ResponseRunner? = nil
    ) throws -> ProviderQuota {
        let providerKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        let execute: DirectAPIHTTPTransport.ResponseRunner = runner ?? { request in
            try DirectAPIHTTPTransport.performRequest(request)
        }

        switch providerKey {
        case "claude":
            return try fetchClaudeQuota(credential: credential, timeout: timeout, runner: execute)
        case "codex":
            return try fetchCodexQuota(credential: credential, timeout: timeout, runner: execute)
        case "cursor":
            return try fetchCursorQuota(credential: credential, timeout: timeout, runner: execute)
        default:
            throw DirectAPIBalanceError.malformedResponse(
                "Web-session quota polling is not supported for \(providerKey)"
            )
        }
    }

    /// Refreshes an expired OAuth token via `refresh_token` if available and persists it to Keychain.
    public static func refreshOAuthCredentialIfNeeded(
        for rawProviderKey: String,
        credential: WebSessionCredential,
        keychain: APIKeyStoring,
        now: Date = Date(),
        runner: DirectAPIHTTPTransport.ResponseRunner? = nil
    ) throws -> WebSessionCredential {
        guard case let .oauthToken(payload) = credential, payload.isExpired(at: now) else {
            return credential
        }
        let providerKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        let oauthConfig = BrowserOAuthProviderConfig.config(for: providerKey)
        guard let refreshToken = payload.refreshToken, let config = oauthConfig else {
            throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
        }
        do {
            let refreshed = try BrowserOAuthTokenExchanger.refreshToken(
                refreshToken,
                config: config,
                now: now,
                runner: runner
            )
            _ = keychain.saveOAuthToken(refreshed, forProvider: providerKey)
            return .oauthToken(refreshed)
        } catch {
            throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
        }
    }

    /// Polls all configured web-session providers concurrently with a bounded concurrency cap.
    public static func pollAll(
        keychain: APIKeyStoring,
        pausedProviderKeys: Set<String> = [],
        maxConcurrency: Int = defaultMaxConcurrency,
        queue: DispatchQueue = DispatchQueue.global(qos: .utility),
        runner: DirectAPIHTTPTransport.ResponseRunner? = nil,
        cursorStateDBURL: URL? = nil,
        backoffStore: QuotaBackoffStore? = nil,
        ignoreBackoff: Bool = false,
        now: Date = Date()
    ) -> [(provider: String, result: Result<[ProviderQuota], Error>)] {
        let group = DispatchGroup()
        let resultLock = NSLock()
        var results: [(provider: String, result: Result<[ProviderQuota], Error>)] = []
        enqueuePollAll(
            keychain: keychain,
            pausedProviderKeys: pausedProviderKeys,
            maxConcurrency: maxConcurrency,
            queue: queue,
            group: group,
            runner: runner,
            cursorStateDBURL: cursorStateDBURL,
            backoffStore: backoffStore,
            ignoreBackoff: ignoreBackoff,
            now: now
        ) { snapshot in
            resultLock.lock()
            results = snapshot
            resultLock.unlock()
        }
        group.wait()
        return results
    }

    public static func clearOrganizationCache() {
        orgCacheLock.lock()
        claudeOrgCache.removeAll()
        orgCacheLock.unlock()
    }

    private static func defaultCookieName(for providerKey: String) -> String {
        switch providerKey {
        case "claude": "sessionKey"
        case "codex": "__Secure-next-auth.session-token"
        case "cursor": "WorkosCursorSessionToken"
        default: "sessionKey"
        }
    }

    static func executeRequest(
        _ request: URLRequest,
        runner: DirectAPIHTTPTransport.ResponseRunner
    ) throws -> DirectAPIHTTPResponse {
        try QuotaPollingSupport.executeMappedRequest(request, runner: runner)
    }

    struct PollTarget: Sendable {
        let provider: String
        let credential: WebSessionCredential
    }

    static func resolvePollTargets(
        keychain: APIKeyStoring,
        pausedProviderKeys: Set<String>,
        cursorStateDBURL: URL? = nil
    ) -> [(provider: String, credential: WebSessionCredential)] {
        resolvePollEntries(
            keychain: keychain,
            pausedProviderKeys: pausedProviderKeys,
            cursorStateDBURL: cursorStateDBURL,
            backoff: QuotaBackoffContext()
        ).compactMap { entry in
            if case let .poll(target) = entry {
                return (provider: target.provider, credential: target.credential)
            }
            return nil
        }
    }

    static func resolvePollEntries(
        keychain: APIKeyStoring,
        pausedProviderKeys: Set<String>,
        cursorStateDBURL: URL? = nil,
        backoff: QuotaBackoffContext = QuotaBackoffContext()
    ) -> [QuotaPollingSupport.ResolvedPollTarget<PollTarget>] {
        let backgroundKeychain = keychain.nonInteractive
        let normalizedPaused = Set(pausedProviderKeys.map(ProviderCatalog.normalizeProviderKey))
        var entries: [QuotaPollingSupport.ResolvedPollTarget<PollTarget>] = []

        for providerKey in supportedProviderKeys {
            guard !normalizedPaused.contains(providerKey) else { continue }
            if !backoff.ignore,
               let remaining = backoff.store?.remainingBackoff(
                   for: .webSession(provider: providerKey),
                   at: backoff.now
               )
            {
                entries.append(.rateLimited(provider: providerKey, retryAfter: remaining))
                continue
            }
            if let credential = ProviderCredentialRegistry.resolveWebSessionCredential(
                for: providerKey,
                keychain: backgroundKeychain,
                cursorStateDBURL: cursorStateDBURL
            ) {
                entries.append(.poll(PollTarget(provider: providerKey, credential: credential)))
            }
        }
        return entries
    }

    static func cachedClaudeOrg(for cookieHeader: String) -> String? {
        let cacheKey = digestHex(cookieHeader)
        orgCacheLock.lock()
        defer { orgCacheLock.unlock() }
        let cached = claudeOrgCache[cacheKey]
        return (cached?.isEmpty == false) ? cached : nil
    }

    static func storeCachedClaudeOrg(_ orgID: String, for cookieHeader: String) {
        let cacheKey = digestHex(cookieHeader)
        orgCacheLock.lock()
        claudeOrgCache[cacheKey] = orgID
        orgCacheLock.unlock()
    }

    static func invalidateCachedClaudeOrg(for cookieHeader: String) {
        let cacheKey = digestHex(cookieHeader)
        orgCacheLock.lock()
        claudeOrgCache.removeValue(forKey: cacheKey)
        orgCacheLock.unlock()
    }

    private static func digestHex(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

extension WebSessionQuotaPoller {
    static func enqueuePollAll(
        keychain: APIKeyStoring,
        pausedProviderKeys: Set<String> = [],
        maxConcurrency: Int = defaultMaxConcurrency,
        queue: DispatchQueue = DispatchQueue.global(qos: .utility),
        group: DispatchGroup,
        runner: DirectAPIHTTPTransport.ResponseRunner? = nil,
        cursorStateDBURL: URL? = nil,
        backoffStore: QuotaBackoffStore? = nil,
        ignoreBackoff: Bool = false,
        now: Date = Date(),
        completion: @escaping ([(provider: String, result: Result<[ProviderQuota], Error>)]) -> Void
    ) {
        let targets = resolvePollTargets(
            keychain: keychain,
            pausedProviderKeys: pausedProviderKeys,
            cursorStateDBURL: cursorStateDBURL
        )
        let dispatch = QuotaWorkerDispatch(
            maxConcurrency: maxConcurrency,
            queue: queue,
            group: group,
            backoff: QuotaBackoffContext(store: backoffStore, ignore: ignoreBackoff, now: now)
        )
        QuotaPollingSupport.enqueuePollConcurrently(
            targets: targets,
            dispatch: dispatch,
            source: { .webSession(provider: $0.provider) },
            fetch: { target in
                let activeCredential = try refreshOAuthCredentialIfNeeded(
                    for: target.provider,
                    credential: target.credential,
                    keychain: keychain,
                    now: dispatch.backoff.now,
                    runner: runner
                )
                return try fetchQuota(for: target.provider, credential: activeCredential, runner: runner)
            },
            completion: completion
        )
    }
}
