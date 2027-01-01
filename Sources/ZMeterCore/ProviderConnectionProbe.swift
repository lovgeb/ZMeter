import Foundation

/// Lightweight authenticated HTTP probe endpoint for known non-built-in API providers.
public struct ProviderConnectionProbeEndpoint: Equatable, Sendable {
    public let providerKey: String
    public let url: URL

    public init(providerKey: String, url: URL) {
        self.providerKey = providerKey
        self.url = url
    }
}

/// Outcome of an isolated per-provider connection test.
public struct ProviderConnectionProbeResult: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case connectedWithQuota
        case connectedWithoutQuota
        case credentialVerifiedNoEndpoint
    }

    public let providerKey: String
    public let source: APIKeySource
    public let status: Status
    public let quotas: [ProviderQuota]

    public init(
        providerKey: String,
        source: APIKeySource,
        status: Status,
        quotas: [ProviderQuota] = []
    ) {
        self.providerKey = providerKey
        self.source = source
        self.status = status
        self.quotas = quotas
    }
}

/// Typed errors emitted by isolated per-provider connection probes.
public enum ProviderConnectionTestError: Error, Equatable, Sendable {
    case missingCredential
    case authenticationFailed(statusCode: Int)
    case httpStatus(Int)
    case timedOut
    case networkError(String)
}

/// Registry and executor for lightweight authenticated HTTP probes of non-built-in API providers.
public enum ProviderConnectionProbe {
    public static let defaultTimeout: TimeInterval = 10

    private static let endpointStrings: [String: String] = [
        "copilot": "https://api.github.com/copilot_internal/user",
        "cursor": "https://cursor.com/api/usage-summary",
        "deepseek": "https://api.deepseek.com/user/balance",
        "openrouter": "https://openrouter.ai/api/v1/credits",
        "mistral": "https://api.mistral.ai/v1/models",
        "cohere": "https://api.cohere.com/v2/models",
        "perplexity": "https://api.perplexity.ai/models",
        "grok": "https://api.x.ai/v1/models",
        "qwen": "https://dashscope.aliyuncs.com/compatible-mode/v1/models",
        "stepfun": "https://api.stepfun.com/v1/models",
        "nvidia": "https://integrate.api.nvidia.com/v1/models"
    ]

    public static func endpoint(for rawProviderKey: String) -> ProviderConnectionProbeEndpoint? {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard let urlString = endpointStrings[key], let url = URL(string: urlString) else {
            return nil
        }
        return ProviderConnectionProbeEndpoint(providerKey: key, url: url)
    }

    public static func supportsConnectionProbe(for rawProviderKey: String) -> Bool {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        guard !key.isEmpty else { return false }
        return ProviderCredentialRegistry.descriptor(for: key) != nil || endpoint(for: key) != nil
    }

    public static func makeEphemeralSessionConfiguration(
        timeout: TimeInterval = defaultTimeout
    ) -> URLSessionConfiguration {
        DirectAPIHTTPTransport.makeSessionConfiguration(timeout: timeout)
    }

    public static func makeRequest(
        for endpoint: ProviderConnectionProbeEndpoint,
        apiKey: String,
        timeout: TimeInterval = defaultTimeout
    ) -> URLRequest {
        DirectAPIBalancePoller.makeAuthorizedRequest(url: endpoint.url, apiKey: apiKey, timeout: timeout)
    }

    public static func makeSessionRequest(
        url: URL,
        cookieHeader: String,
        timeout: TimeInterval = defaultTimeout,
        additionalHeaders: [String: String] = [:]
    ) -> URLRequest {
        WebSessionQuotaPoller.makeSessionRequest(
            url: url,
            cookieHeader: cookieHeader,
            timeout: timeout,
            additionalHeaders: additionalHeaders
        )
    }

    public static func makeOAuthRequest(
        url: URL,
        accessToken: String,
        tokenType: String = "Bearer",
        timeout: TimeInterval = defaultTimeout,
        additionalHeaders: [String: String] = [:]
    ) -> URLRequest {
        WebSessionQuotaPoller.makeOAuthRequest(
            url: url,
            accessToken: accessToken,
            tokenType: tokenType,
            timeout: timeout,
            additionalHeaders: additionalHeaders
        )
    }

    /// Probes a web-session or Browser OAuth credential asynchronously using pooled ephemeral HTTP transport.
    public static func probeWebSessionAsync(
        providerKey rawProviderKey: String,
        credential: WebSessionCredential,
        timeout: TimeInterval = defaultTimeout,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner? = nil
    ) async -> Result<ProviderConnectionProbeResult, Error> {
        let providerKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        do {
            let quota = try await WebSessionQuotaPoller.fetchQuotaAsync(
                for: providerKey,
                credential: credential,
                timeout: timeout,
                runner: runner
            )
            let hasQuota = quota.hasWindowQuota || !quota.metrics.isEmpty
            let status: ProviderConnectionProbeResult.Status = hasQuota
                ? .connectedWithQuota
                : .connectedWithoutQuota
            let quotas = hasQuota ? [quota] : []
            return .success(ProviderConnectionProbeResult(
                providerKey: providerKey,
                source: credential.source,
                status: status,
                quotas: quotas
            ))
        } catch {
            return .failure(mapToConnectionError(error))
        }
    }

    /// Probes a web-session or Browser OAuth credential using ephemeral no-cookie HTTP transport.
    public static func probeWebSession(
        providerKey rawProviderKey: String,
        credential: WebSessionCredential,
        timeout: TimeInterval = defaultTimeout,
        runner: DirectAPIHTTPTransport.ResponseRunner? = nil
    ) -> Result<ProviderConnectionProbeResult, Error> {
        let providerKey = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        do {
            let quota = try WebSessionQuotaPoller.fetchQuota(
                for: providerKey,
                credential: credential,
                timeout: timeout,
                runner: runner
            )
            let hasQuota = quota.hasWindowQuota || !quota.metrics.isEmpty
            let status: ProviderConnectionProbeResult.Status = hasQuota
                ? .connectedWithQuota
                : .connectedWithoutQuota
            let quotas = hasQuota ? [quota] : []
            return .success(ProviderConnectionProbeResult(
                providerKey: providerKey,
                source: credential.source,
                status: status,
                quotas: quotas
            ))
        } catch {
            return .failure(mapToConnectionError(error))
        }
    }

    public static func evaluateHTTPStatus(
        _ statusCode: Int,
        providerKey: String,
        source: APIKeySource
    ) -> Result<ProviderConnectionProbeResult, Error> {
        switch statusCode {
        case 200 ... 299:
            .success(ProviderConnectionProbeResult(
                providerKey: providerKey,
                source: source,
                status: .connectedWithoutQuota
            ))
        case 401, 403:
            .failure(ProviderConnectionTestError.authenticationFailed(statusCode: statusCode))
        default:
            .failure(ProviderConnectionTestError.httpStatus(statusCode))
        }
    }

    /// Performs a bounded HTTP probe asynchronously for `endpoint`.
    public static func probeAsync(
        endpoint: ProviderConnectionProbeEndpoint,
        apiKey: String,
        source: APIKeySource,
        timeout: TimeInterval = defaultTimeout,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner? = nil
    ) async -> Result<ProviderConnectionProbeResult, Error> {
        let descriptor = ProviderCredentialRegistry.resolvedDescriptor(for: endpoint.providerKey)
        ZMeterLogger.registerSensitiveValue(apiKey, forKey: descriptor.keychainAccount)

        if DirectAPIBalancePoller.supports(providerKey: endpoint.providerKey) {
            do {
                let quota = try await DirectAPIBalancePoller.fetchBalanceAsync(
                    for: endpoint.providerKey,
                    apiKey: apiKey,
                    timeout: timeout,
                    runner: runner
                )
                return .success(ProviderConnectionProbeResult(
                    providerKey: endpoint.providerKey,
                    source: source,
                    status: .connectedWithQuota,
                    quotas: [quota]
                ))
            } catch {
                return .failure(mapToConnectionError(error))
            }
        }

        let request = makeRequest(for: endpoint, apiKey: apiKey, timeout: timeout)
        do {
            let response: DirectAPIHTTPResponse = if let runner {
                try await runner(request)
            } else {
                try await performBoundedHTTPProbeAsync(request: request)
            }
            return evaluateHTTPStatus(response.statusCode, providerKey: endpoint.providerKey, source: source)
        } catch {
            return .failure(mapToConnectionError(error))
        }
    }

    /// Performs a bounded HTTP probe for `endpoint`, delegating balance-capable providers
    /// (such as DeepSeek and OpenRouter) to `DirectAPIBalancePoller` so valid keys return
    /// `.connectedWithQuota` with live `ProviderQuota` entries.
    public static func probe(
        endpoint: ProviderConnectionProbeEndpoint,
        apiKey: String,
        source: APIKeySource,
        timeout: TimeInterval = defaultTimeout,
        runner: DirectAPIHTTPTransport.ResponseRunner? = nil
    ) -> Result<ProviderConnectionProbeResult, Error> {
        let descriptor = ProviderCredentialRegistry.resolvedDescriptor(for: endpoint.providerKey)
        ZMeterLogger.registerSensitiveValue(apiKey, forKey: descriptor.keychainAccount)

        if DirectAPIBalancePoller.supports(providerKey: endpoint.providerKey) {
            do {
                let quota = try DirectAPIBalancePoller.fetchBalance(
                    for: endpoint.providerKey,
                    apiKey: apiKey,
                    timeout: timeout,
                    runner: runner
                )
                return .success(ProviderConnectionProbeResult(
                    providerKey: endpoint.providerKey,
                    source: source,
                    status: .connectedWithQuota,
                    quotas: [quota]
                ))
            } catch {
                return .failure(mapToConnectionError(error))
            }
        }

        let request = makeRequest(for: endpoint, apiKey: apiKey, timeout: timeout)
        do {
            let response = try runner?(request) ?? performBoundedHTTPProbe(request: request)
            return evaluateHTTPStatus(response.statusCode, providerKey: endpoint.providerKey, source: source)
        } catch {
            return .failure(mapToConnectionError(error))
        }
    }

    public static func performBoundedHTTPProbeAsync(request: URLRequest) async throws -> DirectAPIHTTPResponse {
        do {
            return try await DirectAPIHTTPTransport.performRequestAsync(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw mapToConnectionError(error)
        }
    }

    public static func performBoundedHTTPProbe(request: URLRequest) throws -> DirectAPIHTTPResponse {
        do {
            return try DirectAPIHTTPTransport.performRequest(request)
        } catch {
            throw mapToConnectionError(error)
        }
    }

    public static func performHTTPProbe(request: URLRequest) throws -> Int {
        try performBoundedHTTPProbe(request: request).statusCode
    }
}

public extension ProviderConnectionProbe {
    static func mapToConnectionError(_ error: Error) -> ProviderConnectionTestError {
        if let probeError = error as? ProviderConnectionTestError {
            return probeError
        }
        let mapped = DirectAPIHTTPTransport.mapTransportError(error)
        switch mapped {
        case let .authenticationFailed(statusCode):
            return .authenticationFailed(statusCode: statusCode)
        case .rateLimited:
            return .httpStatus(429)
        case let .httpStatus(code):
            return .httpStatus(code)
        case .timedOut:
            return .timedOut
        case .invalidURL, .disallowedRedirect, .responseTooLarge, .malformedResponse, .networkError:
            return .networkError(mapped.redactedDescription)
        }
    }
}
