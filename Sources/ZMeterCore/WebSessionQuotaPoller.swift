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

    public static func supports(providerKey rawProviderKey: String) -> Bool {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        return supportedProviderKeys.contains(key)
    }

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

    static func resolvePollTargets(
        keychain: APIKeyStoring,
        pausedProviderKeys: Set<String>,
        cursorStateDBURL: URL? = nil
    ) -> [(provider: String, credential: WebSessionCredential)] {
        let backgroundKeychain = keychain.nonInteractive
        let normalizedPaused = Set(pausedProviderKeys.map(ProviderCatalog.normalizeProviderKey))
        var targets: [(provider: String, credential: WebSessionCredential)] = []

        for providerKey in supportedProviderKeys {
            guard !normalizedPaused.contains(providerKey) else { continue }
            if let credential = ProviderCredentialRegistry.resolveWebSessionCredential(
                for: providerKey,
                keychain: backgroundKeychain,
                cursorStateDBURL: cursorStateDBURL
            ) {
                targets.append((provider: providerKey, credential: credential))
            }
        }
        return targets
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
        guard !targets.isEmpty else {
            completion([])
            return
        }

        let workerCount = min(max(1, maxConcurrency), targets.count)
        let collector = ResultCollector(count: targets.count, workerCount: workerCount)

        let backoffContext = BackoffContext(store: backoffStore, ignore: ignoreBackoff, now: now)

        for _ in 0 ..< workerCount {
            group.enter()
            queue.async {
                defer { group.leave() }
                while let index = collector.nextTargetIndex() {
                    let target = targets[index]
                    let outcome = pollSingleTargetSync(
                        target: target,
                        keychain: keychain,
                        runner: runner,
                        backoff: backoffContext
                    )
                    collector.set(index: index, value: (provider: target.provider, result: outcome))
                }
                if let snapshot = collector.completeWorker() {
                    completion(snapshot)
                }
            }
        }
    }

    private struct BackoffContext: @unchecked Sendable {
        let store: QuotaBackoffStore?
        let ignore: Bool
        let now: Date
    }

    private static func pollSingleTargetSync(
        target: (provider: String, credential: WebSessionCredential),
        keychain: APIKeyStoring,
        runner: DirectAPIHTTPTransport.ResponseRunner?,
        backoff: BackoffContext
    ) -> Result<[ProviderQuota], Error> {
        let source = QuotaSource.webSession(provider: target.provider)
        if !backoff.ignore, let remaining = backoff.store?.remainingBackoff(for: source, at: backoff.now) {
            return .failure(DirectAPIBalanceError.rateLimited(retryAfter: remaining))
        }
        do {
            let activeCredential = try refreshOAuthCredentialIfNeeded(
                for: target.provider,
                credential: target.credential,
                keychain: keychain,
                now: backoff.now,
                runner: runner
            )
            let quota = try fetchQuota(for: target.provider, credential: activeCredential, runner: runner)
            backoff.store?.recordSuccess(for: source)
            return .success([quota])
        } catch {
            let mapped = DirectAPIHTTPTransport.mapTransportError(error)
            if case let .rateLimited(retryAfter) = mapped {
                backoff.store?.recordRateLimit(for: source, retryAfter: retryAfter, at: backoff.now)
            }
            return .failure(mapped)
        }
    }

    private final class ResultCollector: @unchecked Sendable {
        private let lock = NSLock()
        private let targetCount: Int
        private var nextIndex = 0
        private var remainingWorkers: Int
        private var slots: [(provider: String, result: Result<[ProviderQuota], Error>)?]

        init(count: Int, workerCount: Int) {
            targetCount = count
            remainingWorkers = workerCount
            slots = Array(repeating: nil, count: count)
        }

        func nextTargetIndex() -> Int? {
            lock.lock()
            defer { lock.unlock() }
            guard nextIndex < targetCount else { return nil }
            let index = nextIndex
            nextIndex += 1
            return index
        }

        func set(index: Int, value: (provider: String, result: Result<[ProviderQuota], Error>)) {
            lock.lock()
            slots[index] = value
            lock.unlock()
        }

        func completeWorker() -> [(provider: String, result: Result<[ProviderQuota], Error>)]? {
            lock.lock()
            defer { lock.unlock() }
            remainingWorkers -= 1
            guard remainingWorkers == 0 else { return nil }
            return slots.compactMap { $0 }
        }
    }
}
