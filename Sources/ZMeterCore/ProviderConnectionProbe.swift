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
        "deepseek": "https://api.deepseek.com/models",
        "openrouter": "https://openrouter.ai/api/v1/auth/key",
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

    public static func makeRequest(
        for endpoint: ProviderConnectionProbeEndpoint,
        apiKey: String,
        timeout: TimeInterval = defaultTimeout
    ) -> URLRequest {
        var request = URLRequest(
            url: endpoint.url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: timeout
        )
        request.httpMethod = "GET"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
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

    private final class HTTPProbeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var statusCode: Int?
        private var error: Error?

        func record(statusCode: Int?, error: Error?) {
            lock.lock()
            self.statusCode = statusCode
            self.error = error
            lock.unlock()
        }

        func snapshot() -> (statusCode: Int?, error: Error?) {
            lock.lock()
            defer { lock.unlock() }
            return (statusCode, error)
        }
    }

    public static func performHTTPProbe(request: URLRequest) throws -> Int {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = request.timeoutInterval
        config.timeoutIntervalForResource = request.timeoutInterval
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData

        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let semaphore = DispatchSemaphore(value: 0)
        let box = HTTPProbeBox()

        let task = session.dataTask(with: request) { _, response, error in
            if let error {
                box.record(statusCode: nil, error: error)
            } else if let http = response as? HTTPURLResponse {
                box.record(statusCode: http.statusCode, error: nil)
            } else {
                box.record(
                    statusCode: nil,
                    error: ProviderConnectionTestError.networkError("Invalid HTTP response")
                )
            }
            semaphore.signal()
        }
        task.resume()

        let waitResult = semaphore.wait(timeout: .now() + request.timeoutInterval + 1)
        if waitResult == .timedOut {
            task.cancel()
            throw ProviderConnectionTestError.timedOut
        }

        let (statusCode, error) = box.snapshot()
        if let error {
            if let urlError = error as? URLError, urlError.code == .timedOut {
                throw ProviderConnectionTestError.timedOut
            }
            throw ProviderConnectionTestError.networkError(ZMeterLogger.redact(error.localizedDescription))
        }
        guard let statusCode else {
            throw ProviderConnectionTestError.networkError("No HTTP status returned")
        }
        return statusCode
    }
}
