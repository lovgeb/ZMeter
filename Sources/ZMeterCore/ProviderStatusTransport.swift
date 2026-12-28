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

#if !canImport(FoundationNetworking)
    private final class ProviderStatusStreamingDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let maxResponseBytes: Int
        private let maxRedirects: Int
        private let lock = NSLock()

        private var redirectCount = 0
        private var httpResponse: HTTPURLResponse?
        private var body = Data()
        private var finished = false
        private var cancelled = false
        private var task: URLSessionDataTask?
        private var continuation: CheckedContinuation<ProviderStatusHTTPResponse, Error>?

        init(maxResponseBytes: Int, maxRedirects: Int) {
            self.maxResponseBytes = max(0, maxResponseBytes)
            self.maxRedirects = max(0, maxRedirects)
        }

        func start(
            task: URLSessionDataTask,
            continuation: CheckedContinuation<ProviderStatusHTTPResponse, Error>
        ) {
            let shouldCancel: Bool
            lock.lock()
            if cancelled || finished {
                finished = true
                shouldCancel = true
            } else {
                self.task = task
                self.continuation = continuation
                shouldCancel = false
            }
            lock.unlock()

            if shouldCancel {
                task.cancel()
                continuation.resume(throwing: CancellationError())
            } else {
                task.resume()
            }
        }

        func cancel() {
            let continuationToResume: CheckedContinuation<ProviderStatusHTTPResponse, Error>?
            let taskToCancel: URLSessionDataTask?
            lock.lock()
            cancelled = true
            if finished || continuation == nil {
                continuationToResume = nil
                taskToCancel = nil
            } else {
                taskToCancel = task
                continuationToResume = finishLocked()
            }
            lock.unlock()

            taskToCancel?.cancel()
            continuationToResume?.resume(throwing: CancellationError())
        }

        func urlSession(
            _: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection _: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            let allowed: Bool
            let continuationToFail: CheckedContinuation<ProviderStatusHTTPResponse, Error>?

            lock.lock()
            if finished {
                allowed = false
                continuationToFail = nil
            } else if URLSessionProviderStatusTransport.isAllowedRedirect(
                from: task.originalRequest?.url,
                to: request.url
            ), redirectCount < maxRedirects {
                redirectCount += 1
                allowed = true
                continuationToFail = nil
            } else {
                allowed = false
                continuationToFail = finishLocked()
            }
            lock.unlock()

            if allowed {
                completionHandler(request)
            } else {
                completionHandler(nil)
                task.cancel()
                continuationToFail?.resume(throwing: ProviderStatusTransportError.disallowedRedirect)
            }
        }

        func urlSession(
            _: URLSession,
            dataTask _: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            let disposition: URLSession.ResponseDisposition
            let failureError: Error?
            let continuationToFail: CheckedContinuation<ProviderStatusHTTPResponse, Error>?

            lock.lock()
            if finished {
                disposition = .cancel
                failureError = nil
                continuationToFail = nil
            } else if let httpResponse = response as? HTTPURLResponse {
                if httpResponse.expectedContentLength > Int64(maxResponseBytes) {
                    disposition = .cancel
                    failureError = ProviderStatusTransportError.responseTooLarge(maxBytes: maxResponseBytes)
                    continuationToFail = finishLocked()
                } else {
                    self.httpResponse = httpResponse
                    body = Data()
                    if httpResponse.expectedContentLength > 0 {
                        body.reserveCapacity(min(Int(httpResponse.expectedContentLength), maxResponseBytes))
                    }
                    disposition = .allow
                    failureError = nil
                    continuationToFail = nil
                }
            } else {
                disposition = .cancel
                failureError = ProviderStatusTransportError.invalidResponse
                continuationToFail = finishLocked()
            }
            lock.unlock()

            completionHandler(disposition)
            if let failureError {
                continuationToFail?.resume(throwing: failureError)
            }
        }

        func urlSession(
            _: URLSession,
            dataTask: URLSessionDataTask,
            didReceive data: Data
        ) {
            let continuationToFail: CheckedContinuation<ProviderStatusHTTPResponse, Error>?

            lock.lock()
            if finished {
                continuationToFail = nil
            } else if data.count > maxResponseBytes - body.count {
                continuationToFail = finishLocked()
            } else {
                body.append(data)
                continuationToFail = nil
            }
            lock.unlock()

            if let continuationToFail {
                dataTask.cancel()
                continuationToFail.resume(
                    throwing: ProviderStatusTransportError.responseTooLarge(maxBytes: maxResponseBytes)
                )
            }
        }

        func urlSession(
            _: URLSession,
            task _: URLSessionTask,
            didCompleteWithError error: Error?
        ) {
            let continuationToResume: CheckedContinuation<ProviderStatusHTTPResponse, Error>?
            let result: Result<ProviderStatusHTTPResponse, Error>?

            lock.lock()
            if finished {
                continuationToResume = nil
                result = nil
            } else {
                continuationToResume = finishLocked()
                if let error {
                    result = .failure(error)
                } else if let httpResponse {
                    result = .success(
                        ProviderStatusHTTPResponse(
                            statusCode: httpResponse.statusCode,
                            etag: httpResponse.value(forHTTPHeaderField: "ETag"),
                            body: body
                        )
                    )
                } else {
                    result = .failure(ProviderStatusTransportError.invalidResponse)
                }
            }
            lock.unlock()

            if let continuationToResume, let result {
                continuationToResume.resume(with: result)
            }
        }

        private func finishLocked() -> CheckedContinuation<ProviderStatusHTTPResponse, Error>? {
            finished = true
            let activeContinuation = continuation
            continuation = nil
            task = nil
            return activeContinuation
        }
    }
#endif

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
            let delegate = ProviderStatusStreamingDelegate(
                maxResponseBytes: maxResponseBytes,
                maxRedirects: maxRedirects
            )
            let task = session.dataTask(with: request)
            task.delegate = delegate

            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    delegate.start(task: task, continuation: continuation)
                }
            } onCancel: {
                delegate.cancel()
            }
        }
    #endif
}
