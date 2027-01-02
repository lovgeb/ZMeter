import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public extension DirectAPIBalancePoller {
    static let ampBalanceURLString = "https://ampcode.com/api/internal?userDisplayBalanceInfo"

    static func makeAmpBalanceRequest(
        apiKey: String,
        timeout: TimeInterval = DirectAPIHTTPTransport.defaultTimeout
    ) throws -> URLRequest {
        guard let url = URL(string: ampBalanceURLString) else {
            throw DirectAPIBalanceError.invalidURL
        }
        var request = makeAuthorizedRequest(
            url: url,
            apiKey: apiKey,
            timeout: timeout,
            additionalHeaders: ["Content-Type": "application/json"],
            httpShouldHandleCookies: false
        )
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"method":"userDisplayBalanceInfo","params":{}}"#.utf8)
        return request
    }

    static func fetchAmpQuotaAsync(
        apiKey: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> ProviderQuota {
        let request = try makeAmpBalanceRequest(apiKey: apiKey, timeout: timeout)
        let response = try await QuotaPollingSupport.executeMappedRequestAsync(request, runner: runner)
        try validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
        return try AmpUsageParser.parse(data: response.body)
    }

    static func fetchAmpQuota(
        apiKey: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.ResponseRunner
    ) throws -> ProviderQuota {
        let request = try makeAmpBalanceRequest(apiKey: apiKey, timeout: timeout)
        let response = try QuotaPollingSupport.executeMappedRequest(request, runner: runner)
        try validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
        return try AmpUsageParser.parse(data: response.body)
    }
}
