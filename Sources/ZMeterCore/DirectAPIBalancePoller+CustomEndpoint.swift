import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public extension DirectAPIBalancePoller {
    /// Builds an authenticated HTTP GET request for a declarative custom provider JSON endpoint.
    static func makeCustomEndpointRequest(
        endpoint: CustomProviderEndpointConfig,
        apiKey: String,
        timeout: TimeInterval = DirectAPIHTTPTransport.defaultTimeout
    ) throws -> URLRequest {
        guard let url = endpoint.resolvedURL, DirectAPIHTTPTransport.isAllowedRequestURL(
            url,
            allowLoopbackHTTP: endpoint.allowLoopbackHTTP
        ) else {
            throw DirectAPIBalanceError.invalidURL
        }
        let headerName = CustomProviderEndpointConfig.sanitizeHeaderName(endpoint.authHeaderName)
        let resolvedHeaderName = headerName.isEmpty
            ? CustomProviderEndpointConfig.defaultAuthHeaderName
            : headerName
        let headerValue = endpoint.authorizationHeaderValue(for: apiKey)
        return QuotaPollingSupport.makeJSONGetRequest(
            url: url,
            timeout: timeout,
            httpShouldHandleCookies: false,
            headers: [resolvedHeaderName: headerValue]
        )
    }

    /// Fetches and parses live balance quota for a declarative custom provider endpoint synchronously.
    static func fetchCustomBalance(
        for entry: CustomProviderEntry,
        endpoint overrideEndpoint: CustomProviderEndpointConfig? = nil,
        apiKey: String,
        timeout: TimeInterval = DirectAPIHTTPTransport.defaultTimeout,
        runner: DirectAPIHTTPTransport.ResponseRunner? = nil
    ) throws -> ProviderQuota {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
        }
        let descriptor = ProviderCredentialRegistry.resolvedDescriptor(for: entry.key)
        ZMeterLogger.registerSensitiveValue(trimmedKey, forKey: descriptor.keychainAccount)

        guard let endpoint = (overrideEndpoint ?? entry.endpoint)?.sanitized else {
            throw DirectAPIBalanceError.invalidURL
        }
        let request = try makeCustomEndpointRequest(endpoint: endpoint, apiKey: trimmedKey, timeout: timeout)
        let execute: DirectAPIHTTPTransport.ResponseRunner = runner ?? { req in
            try DirectAPIHTTPTransport.performRequest(req, allowLoopbackHTTP: endpoint.allowLoopbackHTTP)
        }
        let response = try QuotaPollingSupport.executeMappedRequest(request, runner: execute)
        try validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
        return try CustomEndpointJSONExtractor.parseQuota(data: response.body, entry: entry, endpoint: endpoint)
    }

    /// Fetches and parses live balance quota for a declarative custom provider endpoint asynchronously.
    static func fetchCustomBalanceAsync(
        for entry: CustomProviderEntry,
        endpoint overrideEndpoint: CustomProviderEndpointConfig? = nil,
        apiKey: String,
        timeout: TimeInterval = DirectAPIHTTPTransport.defaultTimeout,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner? = nil
    ) async throws -> ProviderQuota {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
        }
        let descriptor = ProviderCredentialRegistry.resolvedDescriptor(for: entry.key)
        ZMeterLogger.registerSensitiveValue(trimmedKey, forKey: descriptor.keychainAccount)

        guard let endpoint = (overrideEndpoint ?? entry.endpoint)?.sanitized else {
            throw DirectAPIBalanceError.invalidURL
        }
        let request = try makeCustomEndpointRequest(endpoint: endpoint, apiKey: trimmedKey, timeout: timeout)
        let execute: DirectAPIHTTPTransport.AsyncResponseRunner = runner ?? { req in
            try await DirectAPIHTTPTransport.performRequestAsync(req, allowLoopbackHTTP: endpoint.allowLoopbackHTTP)
        }
        let response: DirectAPIHTTPResponse
        do {
            response = try await execute(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw DirectAPIHTTPTransport.mapTransportError(error)
        }
        try validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
        return try CustomEndpointJSONExtractor.parseQuota(data: response.body, entry: entry, endpoint: endpoint)
    }
}
