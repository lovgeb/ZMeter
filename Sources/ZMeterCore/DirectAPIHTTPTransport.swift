import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Bounded HTTP response captured by the direct API transport.
public struct DirectAPIHTTPResponse: Equatable, Sendable {
    public let statusCode: Int
    public let body: Data

    public init(statusCode: Int, body: Data) {
        self.statusCode = statusCode
        self.body = body
    }
}

/// Typed errors emitted by direct HTTP balance requests and response parsing.
public enum DirectAPIBalanceError: Error, Equatable, Sendable {
    case invalidURL
    case authenticationFailed(statusCode: Int)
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

    public static let defaultTimeout: TimeInterval = 10
    public static let defaultMaxResponseBytes = 256 * 1024
    public static let defaultMaxRedirects = URLSessionProviderStatusTransport.defaultMaxRedirects

    public static func isAllowedRequestURL(_ url: URL?) -> Bool {
        guard let url,
              url.scheme?.lowercased() == "https",
              url.user == nil,
              url.password == nil,
              let host = url.host?.lowercased(), !host.isEmpty,
              !URLSessionProviderStatusTransport.isLoopbackOrIPLiteral(host: host) else { return false }
        return true
    }

    public static func makeSessionConfiguration(timeout: TimeInterval = defaultTimeout) -> URLSessionConfiguration {
        let effectiveTimeout = max(1, timeout)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = effectiveTimeout
        config.timeoutIntervalForResource = effectiveTimeout
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return config
    }

    public static func performRequest(
        _ request: URLRequest,
        maxResponseBytes: Int = defaultMaxResponseBytes,
        maxRedirects: Int = defaultMaxRedirects,
        configuration: URLSessionConfiguration? = nil
    ) throws -> DirectAPIHTTPResponse {
        guard isAllowedRequestURL(request.url) else {
            throw DirectAPIBalanceError.invalidURL
        }
        let effectiveTimeout = request.timeoutInterval > 0 ? request.timeoutInterval : defaultTimeout
        let config = configuration ?? makeSessionConfiguration(timeout: effectiveTimeout)
        let clampedMaxBytes = max(0, maxResponseBytes)
        let clampedMaxRedirects = max(0, maxRedirects)

        #if canImport(FoundationNetworking)
            return try performBufferedRequest(
                request,
                timeout: effectiveTimeout,
                maxResponseBytes: clampedMaxBytes,
                configuration: config
            )
        #else
            return try performStreamingRequest(
                request,
                timeout: effectiveTimeout,
                maxResponseBytes: clampedMaxBytes,
                maxRedirects: clampedMaxRedirects,
                configuration: config
            )
        #endif
    }

    public static func mapTransportError(_ error: Error) -> DirectAPIBalanceError {
        if let balanceError = error as? DirectAPIBalanceError {
            return balanceError
        }
        if let transportError = error as? ProviderStatusTransportError {
            switch transportError {
            case .invalidResponse:
                return .networkError("Invalid HTTP response")
            case .disallowedRedirect:
                return .disallowedRedirect
            case let .responseTooLarge(maxBytes):
                return .responseTooLarge(maxBytes: maxBytes)
            }
        }
        if let urlError = error as? URLError, urlError.code == .timedOut {
            return .timedOut
        }
        return .networkError(ZMeterLogger.redact(error.localizedDescription))
    }

    #if canImport(FoundationNetworking)
        private static func performBufferedRequest(
            _ request: URLRequest,
            timeout: TimeInterval,
            maxResponseBytes: Int,
            configuration: URLSessionConfiguration
        ) throws -> DirectAPIHTTPResponse {
            let session = URLSession(configuration: configuration)
            defer { session.finishTasksAndInvalidate() }

            let semaphore = DispatchSemaphore(value: 0)
            let box = DirectAPIBufferedResultBox()
            let task = session.dataTask(with: request) { data, response, error in
                if let error {
                    box.store(.failure(mapTransportError(error)))
                } else if let http = response as? HTTPURLResponse {
                    let body = data ?? Data()
                    if http.expectedContentLength > Int64(maxResponseBytes) || body.count > maxResponseBytes {
                        box.store(.failure(DirectAPIBalanceError.responseTooLarge(maxBytes: maxResponseBytes)))
                    } else {
                        box.store(.success(DirectAPIHTTPResponse(statusCode: http.statusCode, body: body)))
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
        private static func performStreamingRequest(
            _ request: URLRequest,
            timeout: TimeInterval,
            maxResponseBytes: Int,
            maxRedirects: Int,
            configuration: URLSessionConfiguration
        ) throws -> DirectAPIHTTPResponse {
            let semaphore = DispatchSemaphore(value: 0)
            let delegate = DirectAPIStreamingDelegate(
                maxResponseBytes: maxResponseBytes,
                maxRedirects: maxRedirects,
                semaphore: semaphore
            )
            let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
            defer { session.invalidateAndCancel() }

            let task = session.dataTask(with: request)
            task.resume()

            if semaphore.wait(timeout: .now() + timeout + 1) == .timedOut {
                task.cancel()
                delegate.recordTimeout()
                throw DirectAPIBalanceError.timedOut
            }
            return try delegate.takeResult()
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
#else
    private final class DirectAPIStreamingDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let maxResponseBytes: Int
        private let maxRedirects: Int
        private let semaphore: DispatchSemaphore
        private let lock = NSLock()

        private var redirectCount = 0
        private var httpResponse: HTTPURLResponse?
        private var body = Data()
        private var finished = false
        private var result: Result<DirectAPIHTTPResponse, Error>?

        init(maxResponseBytes: Int, maxRedirects: Int, semaphore: DispatchSemaphore) {
            self.maxResponseBytes = maxResponseBytes
            self.maxRedirects = maxRedirects
            self.semaphore = semaphore
        }

        func recordTimeout() {
            lock.lock()
            if !finished {
                finished = true
                result = .failure(DirectAPIBalanceError.timedOut)
            }
            lock.unlock()
        }

        func takeResult() throws -> DirectAPIHTTPResponse {
            lock.lock()
            let outcome = result
            lock.unlock()
            guard let outcome else {
                throw DirectAPIBalanceError.networkError("No HTTP response returned")
            }
            return try outcome.get()
        }

        func urlSession(
            _: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection _: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            let allowed: Bool
            var shouldSignal = false
            lock.lock()
            if finished {
                allowed = false
            } else if URLSessionProviderStatusTransport.isAllowedRedirect(
                from: task.originalRequest?.url,
                to: request.url
            ), redirectCount < maxRedirects {
                redirectCount += 1
                allowed = true
            } else {
                allowed = false
                finished = true
                result = .failure(DirectAPIBalanceError.disallowedRedirect)
                shouldSignal = true
            }
            lock.unlock()

            if allowed {
                completionHandler(request)
            } else {
                completionHandler(nil)
                task.cancel()
                if shouldSignal { semaphore.signal() }
            }
        }

        func urlSession(
            _: URLSession,
            dataTask _: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            let disposition: URLSession.ResponseDisposition
            var shouldSignal = false
            lock.lock()
            if finished {
                disposition = .cancel
            } else if let http = response as? HTTPURLResponse {
                if http.expectedContentLength > Int64(maxResponseBytes) {
                    disposition = .cancel
                    finished = true
                    result = .failure(DirectAPIBalanceError.responseTooLarge(maxBytes: maxResponseBytes))
                    shouldSignal = true
                } else {
                    httpResponse = http
                    body = Data()
                    if http.expectedContentLength > 0 {
                        body.reserveCapacity(min(Int(http.expectedContentLength), maxResponseBytes))
                    }
                    disposition = .allow
                }
            } else {
                disposition = .cancel
                finished = true
                result = .failure(DirectAPIBalanceError.networkError("Invalid HTTP response"))
                shouldSignal = true
            }
            lock.unlock()

            completionHandler(disposition)
            if shouldSignal { semaphore.signal() }
        }

        func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            var exceeded = false
            lock.lock()
            if !finished {
                if data.count > maxResponseBytes - body.count {
                    finished = true
                    result = .failure(DirectAPIBalanceError.responseTooLarge(maxBytes: maxResponseBytes))
                    exceeded = true
                } else {
                    body.append(data)
                }
            }
            lock.unlock()

            if exceeded {
                dataTask.cancel()
                semaphore.signal()
            }
        }

        func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: Error?) {
            var shouldSignal = false
            lock.lock()
            if !finished {
                finished = true
                shouldSignal = true
                if let error {
                    result = .failure(DirectAPIHTTPTransport.mapTransportError(error))
                } else if let http = httpResponse {
                    result = .success(DirectAPIHTTPResponse(statusCode: http.statusCode, body: body))
                } else {
                    result = .failure(DirectAPIBalanceError.networkError("Invalid HTTP response"))
                }
            }
            lock.unlock()
            if shouldSignal { semaphore.signal() }
        }
    }
#endif
