import Foundation
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public enum ProviderStatusTransportError: Error, Equatable, Sendable {
    case invalidResponse
    case disallowedRedirect
    case responseTooLarge(maxBytes: Int)
}

public struct URLSessionProviderStatusTransport: ProviderStatusTransport {
    public static let defaultTimeout: TimeInterval = ProviderStatusService.defaultRequestTimeout
    public static let defaultMaxResponseBytes = 1_048_576
    public static let defaultMaxRedirects = 3

    private static let sharedSessionPool = ProxyAwareSessionPool {
        BoundedHTTPTransport.makeHardenedSessionConfiguration(timeout: defaultTimeout)
    }

    static var sharedSession: URLSession {
        sharedSessionPool.currentSession
    }

    private let customSession: URLSession?
    private let maxResponseBytes: Int
    private let maxRedirects: Int

    var activeSession: URLSession {
        customSession ?? Self.sharedSession
    }

    public init(
        session: URLSession? = nil,
        maxResponseBytes: Int = URLSessionProviderStatusTransport.defaultMaxResponseBytes,
        maxRedirects: Int = URLSessionProviderStatusTransport.defaultMaxRedirects
    ) {
        customSession = session
        self.maxResponseBytes = max(0, maxResponseBytes)
        self.maxRedirects = max(0, maxRedirects)
    }

    public static func makeDefaultSession(timeout: TimeInterval = defaultTimeout) -> URLSession {
        URLSession(configuration: BoundedHTTPTransport.makeHardenedSessionConfiguration(timeout: timeout))
    }

    static func isAllowedRedirect(from originalURL: URL?, to targetURL: URL?) -> Bool {
        guard let originalURL, let targetURL,
              targetURL.scheme?.lowercased() == "https",
              targetURL.user == nil,
              targetURL.password == nil,
              let originalHost = originalURL.host?.lowercased(), !originalHost.isEmpty,
              let targetHost = targetURL.host?.lowercased(), !targetHost.isEmpty,
              !isLoopbackOrIPLiteral(host: targetHost),
              targetHost == originalHost,
              (targetURL.port ?? 443) == (originalURL.port ?? 443) else { return false }
        return true
    }

    static func isLoopbackOrIPLiteral(host: String) -> Bool {
        let normalized = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        if normalized == "localhost" || normalized.hasSuffix(".localhost") {
            return true
        }
        var addr4 = in_addr()
        if inet_pton(AF_INET, normalized, &addr4) == 1 {
            return true
        }
        var addr6 = in6_addr()
        if inet_pton(AF_INET6, normalized, &addr6) == 1 {
            return true
        }
        return false
    }

    public func fetch(_ request: URLRequest) async throws -> ProviderStatusHTTPResponse {
        #if canImport(FoundationNetworking)
            try await fetchBuffered(request)
        #else
            try await fetchStreaming(request)
        #endif
    }

    #if canImport(FoundationNetworking)
        private func fetchBuffered(_ request: URLRequest) async throws -> ProviderStatusHTTPResponse {
            let (data, response) = try await activeSession.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw ProviderStatusTransportError.invalidResponse
            }
            if httpResponse.expectedContentLength > Int64(maxResponseBytes) || data.count > maxResponseBytes {
                throw ProviderStatusTransportError.responseTooLarge(maxBytes: maxResponseBytes)
            }
            return ProviderStatusHTTPResponse(
                statusCode: httpResponse.statusCode,
                etag: httpResponse.value(forHTTPHeaderField: "ETag"),
                body: data
            )
        }
    #else
        private func fetchStreaming(_ request: URLRequest) async throws -> ProviderStatusHTTPResponse {
            let delegate = BoundedHTTPStreamingDelegate(
                maxResponseBytes: maxResponseBytes,
                redirectPolicy: .sameHostHTTPS(maxRedirects: maxRedirects)
            )
            let task = activeSession.dataTask(with: request)
            task.delegate = delegate

            do {
                let response = try await BoundedHTTPTransport.executeAsync(task: task, delegate: delegate)
                return ProviderStatusHTTPResponse(
                    statusCode: response.statusCode,
                    etag: response.etag,
                    body: response.body
                )
            } catch let error as BoundedHTTPStreamingError {
                throw Self.mapStreamingError(error)
            }
        }

        private static func mapStreamingError(_ error: BoundedHTTPStreamingError) -> Error {
            switch error {
            case .invalidResponse, .noResponse:
                ProviderStatusTransportError.invalidResponse
            case .disallowedRedirect:
                ProviderStatusTransportError.disallowedRedirect
            case let .responseTooLarge(maxBytes):
                ProviderStatusTransportError.responseTooLarge(maxBytes: maxBytes)
            case .timedOut:
                URLError(.timedOut)
            }
        }
    #endif
}
