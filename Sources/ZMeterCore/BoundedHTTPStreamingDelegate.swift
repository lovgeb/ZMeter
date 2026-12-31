import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

enum BoundedHTTPRedirectPolicy: Equatable, Sendable {
    case rejectAll
    case sameHostHTTPS(maxRedirects: Int)
}

enum BoundedHTTPStreamingError: Error, Equatable, Sendable {
    case invalidResponse
    case noResponse
    case disallowedRedirect
    case responseTooLarge(maxBytes: Int)
    case timedOut
}

struct BoundedHTTPResponse: Equatable, Sendable {
    let statusCode: Int
    let etag: String?
    let body: Data
}

enum BoundedHTTPTransport {
    static func makeHardenedSessionConfiguration(
        timeout: TimeInterval,
        requestCachePolicy: URLRequest.CachePolicy? = nil,
        waitsForConnectivity: Bool? = nil
    ) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        if let requestCachePolicy {
            config.requestCachePolicy = requestCachePolicy
        }
        #if !os(Linux)
            if let waitsForConnectivity {
                config.waitsForConnectivity = waitsForConnectivity
            }
        #endif
        return config
    }

    static func executeAsync(
        task: URLSessionDataTask,
        delegate: BoundedHTTPStreamingDelegate
    ) async throws -> BoundedHTTPResponse {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(task: task, continuation: continuation)
            }
        } onCancel: {
            delegate.cancel()
        }
    }

    static func executeSync(
        request: URLRequest,
        timeout: TimeInterval,
        maxResponseBytes: Int,
        redirectPolicy: BoundedHTTPRedirectPolicy,
        configuration: URLSessionConfiguration
    ) throws -> BoundedHTTPResponse {
        let semaphore = DispatchSemaphore(value: 0)
        let delegate = BoundedHTTPStreamingDelegate(
            maxResponseBytes: maxResponseBytes,
            redirectPolicy: redirectPolicy,
            semaphore: semaphore
        )
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let task = session.dataTask(with: request)
        task.resume()

        if semaphore.wait(timeout: .now() + timeout + 1) == .timedOut {
            task.cancel()
            delegate.recordTimeout()
            throw BoundedHTTPStreamingError.timedOut
        }
        return try delegate.takeResult()
    }
}

private enum BoundedHTTPCompletionMode {
    case async
    case sync(DispatchSemaphore)
}

private struct BoundedHTTPTerminalAction {
    let continuation: CheckedContinuation<BoundedHTTPResponse, Error>?
    let result: Result<BoundedHTTPResponse, Error>
    let semaphore: DispatchSemaphore?

    func complete() {
        continuation?.resume(with: result)
        semaphore?.signal()
    }
}

final class BoundedHTTPStreamingDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maxResponseBytes: Int
    private let redirectPolicy: BoundedHTTPRedirectPolicy
    private let completionMode: BoundedHTTPCompletionMode
    private let lock = NSLock()

    private var redirectCount = 0
    private var httpResponse: HTTPURLResponse?
    private var body = Data()
    private var finished = false
    private var cancelled = false
    private var task: URLSessionDataTask?
    private var continuation: CheckedContinuation<BoundedHTTPResponse, Error>?
    private var syncResult: Result<BoundedHTTPResponse, Error>?

    init(
        maxResponseBytes: Int,
        redirectPolicy: BoundedHTTPRedirectPolicy,
        semaphore: DispatchSemaphore? = nil
    ) {
        self.maxResponseBytes = max(0, maxResponseBytes)
        self.redirectPolicy = redirectPolicy
        completionMode = semaphore.map { .sync($0) } ?? .async
    }

    func start(
        task: URLSessionDataTask,
        continuation: CheckedContinuation<BoundedHTTPResponse, Error>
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
        let terminalAction: BoundedHTTPTerminalAction?
        let taskToCancel: URLSessionDataTask?
        lock.lock()
        cancelled = true
        if finished || continuation == nil {
            terminalAction = nil
            taskToCancel = nil
        } else {
            taskToCancel = task
            terminalAction = finishLocked(with: .failure(CancellationError()))
        }
        lock.unlock()

        taskToCancel?.cancel()
        terminalAction?.complete()
    }

    func recordTimeout() {
        lock.lock()
        if !finished {
            finished = true
            syncResult = .failure(BoundedHTTPStreamingError.timedOut)
        }
        lock.unlock()
    }

    func takeResult() throws -> BoundedHTTPResponse {
        lock.lock()
        let outcome = syncResult
        lock.unlock()
        guard let outcome else {
            throw BoundedHTTPStreamingError.noResponse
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
        let terminalAction: BoundedHTTPTerminalAction?

        lock.lock()
        if finished {
            allowed = false
            terminalAction = nil
        } else if isRedirectAllowedLocked(from: task.originalRequest?.url, to: request.url) {
            allowed = true
            terminalAction = nil
        } else {
            allowed = false
            terminalAction = finishLocked(with: .failure(BoundedHTTPStreamingError.disallowedRedirect))
        }
        lock.unlock()

        if allowed {
            completionHandler(request)
        } else {
            completionHandler(nil)
            task.cancel()
            terminalAction?.complete()
        }
    }

    func urlSession(
        _: URLSession,
        dataTask _: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let disposition: URLSession.ResponseDisposition
        let terminalAction: BoundedHTTPTerminalAction?

        lock.lock()
        if finished {
            disposition = .cancel
            terminalAction = nil
        } else if let httpResponse = response as? HTTPURLResponse {
            if httpResponse.expectedContentLength > Int64(maxResponseBytes) {
                disposition = .cancel
                terminalAction = finishLocked(
                    with: .failure(BoundedHTTPStreamingError.responseTooLarge(maxBytes: maxResponseBytes))
                )
            } else {
                self.httpResponse = httpResponse
                body = Data()
                if httpResponse.expectedContentLength > 0 {
                    body.reserveCapacity(min(Int(httpResponse.expectedContentLength), maxResponseBytes))
                }
                disposition = .allow
                terminalAction = nil
            }
        } else {
            disposition = .cancel
            terminalAction = finishLocked(with: .failure(BoundedHTTPStreamingError.invalidResponse))
        }
        lock.unlock()

        completionHandler(disposition)
        terminalAction?.complete()
    }

    func urlSession(
        _: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        let terminalAction: BoundedHTTPTerminalAction?

        lock.lock()
        if finished {
            terminalAction = nil
        } else if data.count > maxResponseBytes - body.count {
            terminalAction = finishLocked(
                with: .failure(BoundedHTTPStreamingError.responseTooLarge(maxBytes: maxResponseBytes))
            )
        } else {
            body.append(data)
            terminalAction = nil
        }
        lock.unlock()

        if let terminalAction {
            dataTask.cancel()
            terminalAction.complete()
        }
    }

    func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        let terminalAction: BoundedHTTPTerminalAction?

        lock.lock()
        if finished {
            terminalAction = nil
        } else if let error {
            terminalAction = finishLocked(with: .failure(error))
        } else if let httpResponse {
            let response = BoundedHTTPResponse(
                statusCode: httpResponse.statusCode,
                etag: httpResponse.value(forHTTPHeaderField: "ETag"),
                body: body
            )
            terminalAction = finishLocked(with: .success(response))
        } else {
            terminalAction = finishLocked(with: .failure(BoundedHTTPStreamingError.invalidResponse))
        }
        lock.unlock()

        terminalAction?.complete()
    }

    private func isRedirectAllowedLocked(from originalURL: URL?, to targetURL: URL?) -> Bool {
        switch redirectPolicy {
        case .rejectAll:
            return false
        case let .sameHostHTTPS(maxRedirects):
            let limit = max(0, maxRedirects)
            guard URLSessionProviderStatusTransport.isAllowedRedirect(
                from: originalURL,
                to: targetURL
            ), redirectCount < limit else {
                return false
            }
            redirectCount += 1
            return true
        }
    }

    private func finishLocked(with result: Result<BoundedHTTPResponse, Error>) -> BoundedHTTPTerminalAction {
        finished = true
        task = nil
        switch completionMode {
        case .async:
            let activeContinuation = continuation
            continuation = nil
            return BoundedHTTPTerminalAction(continuation: activeContinuation, result: result, semaphore: nil)
        case let .sync(semaphore):
            syncResult = result
            return BoundedHTTPTerminalAction(continuation: nil, result: result, semaphore: semaphore)
        }
    }
}
