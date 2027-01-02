import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Bounded HTTP response captured by the direct API transport.
public struct DirectAPIHTTPResponse: Equatable, Sendable {
    public let statusCode: Int
    public let body: Data
    public let retryAfter: TimeInterval?

    public init(statusCode: Int, body: Data, retryAfter: TimeInterval? = nil) {
        self.statusCode = statusCode
        self.body = body
        self.retryAfter = retryAfter
    }
}

/// Typed errors emitted by direct HTTP balance requests and response parsing.
public enum DirectAPIBalanceError: Error, Equatable, Sendable {
    case invalidURL
    case authenticationFailed(statusCode: Int)
    case rateLimited(retryAfter: TimeInterval?)
    case httpStatus(Int)
    case timedOut
    case disallowedRedirect
    case responseTooLarge(maxBytes: Int)
    case malformedResponse(String)
    case networkError(String)

    public var redactedDescription: String {
        switch self {
        case .invalidURL:
            return "Invalid HTTPS endpoint URL"
        case let .authenticationFailed(statusCode):
            return "HTTP \(statusCode) authentication failed"
        case let .rateLimited(retryAfter):
            if let retryAfter,
               retryAfter.isFinite,
               retryAfter > 0,
               let seconds = SafeNumerics.safeSaturatingRoundedInt(ceil(retryAfter)),
               seconds > 0
            {
                return "HTTP 429 rate limited (retry after \(seconds)s)"
            }
            return "HTTP 429 rate limited"
        case let .httpStatus(code):
            return "HTTP \(code)"
        case .timedOut:
            return "Request timed out"
        case .disallowedRedirect:
            return "Disallowed HTTP redirect"
        case let .responseTooLarge(maxBytes):
            return "Response exceeded \(TokscaleError.formatByteLimit(maxBytes)) limit"
        case let .malformedResponse(reason):
            let cleaned = ZMeterLogger.redact(reason).trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? "Malformed JSON response" : cleaned
        case let .networkError(reason):
            let cleaned = ZMeterLogger.redact(reason).trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? "Network request failed" : cleaned
        }
    }
}

extension DirectAPIBalanceError: LocalizedError {
    public var errorDescription: String? {
        redactedDescription
    }
}

/// Secure, bounded HTTP transport for direct pay-as-you-go API balance queries.
/// Enforces HTTPS-only URLs, ephemeral no-cookie sessions, strict same-host HTTPS redirect
/// validation, a 10-second per-request timeout, and a bounded response body cap.
public enum DirectAPIHTTPTransport {
    public typealias ResponseRunner = @Sendable (URLRequest) throws -> DirectAPIHTTPResponse
    public typealias AsyncResponseRunner = @Sendable (URLRequest) async throws -> DirectAPIHTTPResponse

    public static let defaultTimeout: TimeInterval = 10
    public static let defaultMaxResponseBytes = 256 * 1024
    public static let defaultMaxRedirects = URLSessionProviderStatusTransport.defaultMaxRedirects

    private static let sharedSessionPool = ProxyAwareSessionPool {
        makeSessionConfiguration(timeout: defaultTimeout)
    }

    static var sharedSession: URLSession {
        sharedSessionPool.currentSession
    }

    static func makeAsyncRunner(from runner: ResponseRunner?) -> AsyncResponseRunner? {
        guard let runner else { return nil }
        return { request in
            try runner(request)
        }
    }

    static func resolveSession(
        configuration: URLSessionConfiguration?,
        session: URLSession?
    ) -> (session: URLSession, ownsSession: Bool) {
        if let configuration {
            return (URLSession(configuration: configuration), true)
        }
        if let session {
            return (session, false)
        }
        return (sharedSession, false)
    }

    public static func isStrictLoopbackHost(_ host: String) -> Bool {
        let normalized = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        return normalized == "localhost" || normalized == "127.0.0.1"
    }

    public static func isAllowedRequestURL(_ url: URL?) -> Bool {
        isAllowedRequestURL(url, allowLoopbackHTTP: false)
    }

    public static func isAllowedRequestURL(_ url: URL?, allowLoopbackHTTP: Bool) -> Bool {
        guard let url,
              url.user == nil,
              url.password == nil,
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(), !host.isEmpty else { return false }

        if scheme == "https", !URLSessionProviderStatusTransport.isLoopbackOrIPLiteral(host: host) {
            return true
        }
        if allowLoopbackHTTP, scheme == "http" || scheme == "https", isStrictLoopbackHost(host) {
            return true
        }
        return false
    }

    public static func makeSessionConfiguration(timeout: TimeInterval = defaultTimeout) -> URLSessionConfiguration {
        BoundedHTTPTransport.makeHardenedSessionConfiguration(
            timeout: max(1, timeout),
            requestCachePolicy: .reloadIgnoringLocalCacheData
        )
    }

    public static func performRequestAsync(
        _ request: URLRequest,
        maxResponseBytes: Int = defaultMaxResponseBytes,
        maxRedirects: Int = defaultMaxRedirects,
        allowLoopbackHTTP: Bool = false,
        configuration: URLSessionConfiguration? = nil,
        session: URLSession? = nil
    ) async throws -> DirectAPIHTTPResponse {
        guard isAllowedRequestURL(request.url, allowLoopbackHTTP: allowLoopbackHTTP) else {
            throw DirectAPIBalanceError.invalidURL
        }
        try Task.checkCancellation()

        let effectiveTimeout = request.timeoutInterval > 0 ? request.timeoutInterval : defaultTimeout
        var effectiveRequest = request
        effectiveRequest.timeoutInterval = effectiveTimeout
        let clampedMaxBytes = max(0, maxResponseBytes)
        let clampedMaxRedirects = max(0, maxRedirects)
        let isLoopbackRequest = allowLoopbackHTTP
            && request.url?.host.map(isStrictLoopbackHost) == true
        let redirectPolicy: BoundedHTTPRedirectPolicy = isLoopbackRequest
            ? .rejectAll
            : .sameHostHTTPS(maxRedirects: clampedMaxRedirects)

        let delegate = BoundedHTTPStreamingDelegate(
            maxResponseBytes: clampedMaxBytes,
            redirectPolicy: redirectPolicy
        )

        #if canImport(FoundationNetworking)
            let config = configuration ?? session?.configuration ?? makeSessionConfiguration(timeout: effectiveTimeout)
            let activeSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            defer { activeSession.invalidateAndCancel() }
            let task = activeSession.dataTask(with: effectiveRequest)
        #else
            let resolved = resolveSession(configuration: configuration, session: session)
            defer {
                if resolved.ownsSession {
                    resolved.session.finishTasksAndInvalidate()
                }
            }
            let task = resolved.session.dataTask(with: effectiveRequest)
            task.delegate = delegate
        #endif

        do {
            let response = try await BoundedHTTPTransport.executeAsync(
                task: task,
                delegate: delegate,
                timeout: effectiveTimeout
            )
            return DirectAPIHTTPResponse(
                statusCode: response.statusCode,
                body: response.body,
                retryAfter: response.retryAfter
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw mapTransportError(error)
        }
    }

    public static func performRequest(
        _ request: URLRequest,
        maxResponseBytes: Int = defaultMaxResponseBytes,
        maxRedirects: Int = defaultMaxRedirects,
        allowLoopbackHTTP: Bool = false,
        configuration: URLSessionConfiguration? = nil
    ) throws -> DirectAPIHTTPResponse {
        guard isAllowedRequestURL(request.url, allowLoopbackHTTP: allowLoopbackHTTP) else {
            throw DirectAPIBalanceError.invalidURL
        }
        let effectiveTimeout = request.timeoutInterval > 0 ? request.timeoutInterval : defaultTimeout
        var effectiveRequest = request
        effectiveRequest.timeoutInterval = effectiveTimeout
        let clampedMaxBytes = max(0, maxResponseBytes)
        let clampedMaxRedirects = max(0, maxRedirects)
        let isLoopbackRequest = allowLoopbackHTTP
            && request.url?.host.map(isStrictLoopbackHost) == true
        let redirectPolicy: BoundedHTTPRedirectPolicy = isLoopbackRequest
            ? .rejectAll
            : .sameHostHTTPS(maxRedirects: clampedMaxRedirects)

        #if canImport(FoundationNetworking)
            _ = redirectPolicy
            return try performBufferedRequest(
                effectiveRequest,
                timeout: effectiveTimeout,
                maxResponseBytes: clampedMaxBytes,
                configuration: configuration
            )
        #else
            return try performStreamingRequest(
                effectiveRequest,
                timeout: effectiveTimeout,
                maxResponseBytes: clampedMaxBytes,
                redirectPolicy: redirectPolicy,
                configuration: configuration
            )
        #endif
    }

    public static func mapTransportError(_ error: Error) -> DirectAPIBalanceError {
        if let balanceError = error as? DirectAPIBalanceError {
            return balanceError
        }
        if let streamingError = error as? BoundedHTTPStreamingError {
            return mapStreamingError(streamingError)
        }
        if let transportError = error as? ProviderStatusTransportError {
            return mapProviderStatusError(transportError)
        }
        if let urlError = error as? URLError, urlError.code == .timedOut {
            return .timedOut
        }
        return .networkError(ZMeterLogger.redact(error.localizedDescription))
    }
}

private extension DirectAPIHTTPTransport {
    static func mapProviderStatusError(_ error: ProviderStatusTransportError) -> DirectAPIBalanceError {
        switch error {
        case .invalidResponse:
            .networkError("Invalid HTTP response")
        case .disallowedRedirect:
            .disallowedRedirect
        case let .responseTooLarge(maxBytes):
            .responseTooLarge(maxBytes: maxBytes)
        }
    }

    static func mapStreamingError(_ error: BoundedHTTPStreamingError) -> DirectAPIBalanceError {
        switch error {
        case .invalidResponse:
            .networkError("Invalid HTTP response")
        case .noResponse:
            .networkError("No HTTP response returned")
        case .disallowedRedirect:
            .disallowedRedirect
        case let .responseTooLarge(maxBytes):
            .responseTooLarge(maxBytes: maxBytes)
        case .timedOut:
            .timedOut
        }
    }

    #if canImport(FoundationNetworking)
        static func performBufferedRequest(
            _ request: URLRequest,
            timeout: TimeInterval,
            maxResponseBytes: Int,
            configuration: URLSessionConfiguration?
        ) throws -> DirectAPIHTTPResponse {
            let resolved = resolveSession(configuration: configuration, session: nil)
            defer {
                if resolved.ownsSession {
                    resolved.session.finishTasksAndInvalidate()
                }
            }

            let semaphore = DispatchSemaphore(value: 0)
            let box = DirectAPIBufferedResultBox()
            let task = resolved.session.dataTask(with: request) { data, response, error in
                if let error {
                    box.store(.failure(mapTransportError(error)))
                } else if let http = response as? HTTPURLResponse {
                    let body = data ?? Data()
                    if http.expectedContentLength > Int64(maxResponseBytes) || body.count > maxResponseBytes {
                        box.store(.failure(DirectAPIBalanceError.responseTooLarge(maxBytes: maxResponseBytes)))
                    } else {
                        let retryAfter = parseRetryAfter(http.value(forHTTPHeaderField: "Retry-After"))
                        box.store(.success(DirectAPIHTTPResponse(
                            statusCode: http.statusCode,
                            body: body,
                            retryAfter: retryAfter
                        )))
                    }
                } else {
                    box.store(.failure(DirectAPIBalanceError.networkError("Invalid HTTP response")))
                }
                semaphore.signal()
            }
            task.resume()

            if semaphore.wait(timeout: .now() + timeout + 1) == .timedOut {
                task.cancel()
                throw DirectAPIBalanceError.timedOut
            }
            guard let outcome = box.load() else {
                throw DirectAPIBalanceError.networkError("No HTTP response returned")
            }
            return try outcome.get()
        }
    #else
        static func performStreamingRequest(
            _ request: URLRequest,
            timeout: TimeInterval,
            maxResponseBytes: Int,
            redirectPolicy: BoundedHTTPRedirectPolicy,
            configuration: URLSessionConfiguration?
        ) throws -> DirectAPIHTTPResponse {
            let config = configuration ?? makeSessionConfiguration(timeout: timeout)
            let pooledSession: URLSession? = configuration == nil ? sharedSession : nil
            do {
                let response = try BoundedHTTPTransport.executeSync(
                    request: request,
                    timeout: timeout,
                    maxResponseBytes: maxResponseBytes,
                    redirectPolicy: redirectPolicy,
                    configuration: config,
                    session: pooledSession
                )
                return DirectAPIHTTPResponse(
                    statusCode: response.statusCode,
                    body: response.body,
                    retryAfter: response.retryAfter
                )
            } catch {
                throw mapTransportError(error)
            }
        }
    #endif
}

#if canImport(FoundationNetworking)
    private final class DirectAPIBufferedResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<DirectAPIHTTPResponse, Error>?

        func store(_ value: Result<DirectAPIHTTPResponse, Error>) {
            lock.lock()
            result = value
            lock.unlock()
        }

        func load() -> Result<DirectAPIHTTPResponse, Error>? {
            lock.lock()
            defer { lock.unlock() }
            return result
        }
    }
#endif
