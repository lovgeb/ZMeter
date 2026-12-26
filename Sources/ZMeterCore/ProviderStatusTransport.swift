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

private final class ProviderStatusRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let maxRedirects: Int
    private let lock = NSLock()
    private var redirectCount = 0
    private var rejectedRedirect = false

    init(maxRedirects: Int) {
        self.maxRedirects = max(0, maxRedirects)
    }

    var didRejectRedirect: Bool {
        lock.lock()
        defer { lock.unlock() }
        return rejectedRedirect
    }

    func urlSession(
        _: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let allowed = evaluateRedirect(
            originalURL: task.originalRequest?.url,
            targetURL: request.url
        )
        if allowed {
            completionHandler(request)
        } else {
            lock.lock()
            rejectedRedirect = true
            lock.unlock()
            completionHandler(nil)
            task.cancel()
        }
    }

    private func evaluateRedirect(originalURL: URL?, targetURL: URL?) -> Bool {
        guard URLSessionProviderStatusTransport.isAllowedRedirect(from: originalURL, to: targetURL) else {
            return false
        }
        lock.lock()
        defer { lock.unlock() }
        guard redirectCount < maxRedirects else { return false }
        redirectCount += 1
        return true
    }
}

public struct URLSessionProviderStatusTransport: ProviderStatusTransport {
    public static let defaultTimeout: TimeInterval = ProviderStatusService.defaultRequestTimeout
    public static let defaultMaxResponseBytes = 1_048_576
    public static let defaultMaxRedirects = 3

    private let session: URLSession
    private let maxResponseBytes: Int
    private let maxRedirects: Int

    public init(
        session: URLSession = URLSessionProviderStatusTransport.makeDefaultSession(),
        maxResponseBytes: Int = URLSessionProviderStatusTransport.defaultMaxResponseBytes,
        maxRedirects: Int = URLSessionProviderStatusTransport.defaultMaxRedirects
    ) {
        self.session = session
        self.maxResponseBytes = max(0, maxResponseBytes)
        self.maxRedirects = max(0, maxRedirects)
    }

    public static func makeDefaultSession(timeout: TimeInterval = defaultTimeout) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config)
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
            let (data, response) = try await session.data(for: request)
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
            let redirectDelegate = ProviderStatusRedirectDelegate(maxRedirects: maxRedirects)
            let bytes: URLSession.AsyncBytes
            let response: URLResponse
            do {
                (bytes, response) = try await session.bytes(for: request, delegate: redirectDelegate)
            } catch {
                if redirectDelegate.didRejectRedirect {
                    throw ProviderStatusTransportError.disallowedRedirect
                }
                throw error
            }
            if redirectDelegate.didRejectRedirect {
                throw ProviderStatusTransportError.disallowedRedirect
            }
            guard let httpResponse = response as? HTTPURLResponse else {
                throw ProviderStatusTransportError.invalidResponse
            }
            let data = try await readBoundedBody(
                from: bytes,
                expectedLength: httpResponse.expectedContentLength
            )
            return ProviderStatusHTTPResponse(
                statusCode: httpResponse.statusCode,
                etag: httpResponse.value(forHTTPHeaderField: "ETag"),
                body: data
            )
        }

        private func readBoundedBody(
            from bytes: URLSession.AsyncBytes,
            expectedLength: Int64
        ) async throws -> Data {
            if expectedLength > Int64(maxResponseBytes) {
                bytes.task.cancel()
                throw ProviderStatusTransportError.responseTooLarge(maxBytes: maxResponseBytes)
            }
            var data = Data()
            if expectedLength > 0 {
                data.reserveCapacity(min(Int(expectedLength), maxResponseBytes))
            }
            for try await byte in bytes {
                if data.count >= maxResponseBytes {
                    bytes.task.cancel()
                    throw ProviderStatusTransportError.responseTooLarge(maxBytes: maxResponseBytes)
                }
                data.append(byte)
            }
            return data
        }
    #endif
}
