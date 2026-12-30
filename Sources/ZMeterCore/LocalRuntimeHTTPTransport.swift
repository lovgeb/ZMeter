import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

private final class LocalRuntimeStreamingDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maxResponseBytes: Int
    private let lock = NSLock()

    private var httpResponse: HTTPURLResponse?
    private var body = Data()
    private var finished = false
    private var cancelled = false
    private var task: URLSessionDataTask?
    private var continuation: CheckedContinuation<(Data, Int)?, Never>?

    init(maxResponseBytes: Int) {
        self.maxResponseBytes = max(0, maxResponseBytes)
    }

    func start(
        task: URLSessionDataTask,
        continuation: CheckedContinuation<(Data, Int)?, Never>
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
            continuation.resume(returning: nil)
        } else {
            task.resume()
        }
    }

    func cancel() {
        let continuationToResume: CheckedContinuation<(Data, Int)?, Never>?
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
        continuationToResume?.resume(returning: nil)
    }

    func urlSession(
        _: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest _: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let continuationToFail: CheckedContinuation<(Data, Int)?, Never>?
        lock.lock()
        continuationToFail = finished ? nil : finishLocked()
        lock.unlock()

        completionHandler(nil)
        task.cancel()
        continuationToFail?.resume(returning: nil)
    }

    func urlSession(
        _: URLSession,
        dataTask _: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let disposition: URLSession.ResponseDisposition
        let continuationToFail: CheckedContinuation<(Data, Int)?, Never>?

        lock.lock()
        if finished {
            disposition = .cancel
            continuationToFail = nil
        } else if let http = response as? HTTPURLResponse {
            if http.expectedContentLength > Int64(maxResponseBytes) {
                disposition = .cancel
                continuationToFail = finishLocked()
            } else {
                httpResponse = http
                body = Data()
                if http.expectedContentLength > 0 {
                    body.reserveCapacity(min(Int(http.expectedContentLength), maxResponseBytes))
                }
                disposition = .allow
                continuationToFail = nil
            }
        } else {
            disposition = .cancel
            continuationToFail = finishLocked()
        }
        lock.unlock()

        completionHandler(disposition)
        continuationToFail?.resume(returning: nil)
    }

    func urlSession(
        _: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
    ) {
        let continuationToFail: CheckedContinuation<(Data, Int)?, Never>?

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
            continuationToFail.resume(returning: nil)
        }
    }

    func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        let continuationToResume: CheckedContinuation<(Data, Int)?, Never>?
        let result: (Data, Int)?

        lock.lock()
        if finished {
            continuationToResume = nil
            result = nil
        } else {
            continuationToResume = finishLocked()
            if error != nil {
                result = nil
            } else if let httpResponse {
                result = (body, httpResponse.statusCode)
            } else {
                result = nil
            }
        }
        lock.unlock()

        continuationToResume?.resume(returning: result)
    }

    private func finishLocked() -> CheckedContinuation<(Data, Int)?, Never>? {
        finished = true
        let activeContinuation = continuation
        continuation = nil
        task = nil
        return activeContinuation
    }
}

public extension LocalRuntimeCollector {
    static let maxResponseBytes = 2 * 1024 * 1024

    static func makeHardenedSessionConfiguration(timeout: TimeInterval) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        #if !os(Linux)
            config.waitsForConnectivity = false
        #endif
        return config
    }

    static func fetchLoopbackHTTP(
        url: URL,
        timeout: TimeInterval,
        session: URLSession? = nil,
        maxResponseBytes: Int = LocalRuntimeCollector.maxResponseBytes,
        extraHeaders: [String: String] = [:]
    ) async -> (Data, Int)? {
        guard isLoopbackURL(url) else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (header, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: header)
        }

        let delegate = LocalRuntimeStreamingDelegate(maxResponseBytes: maxResponseBytes)
        #if canImport(FoundationNetworking)
            let config = session?.configuration ?? makeHardenedSessionConfiguration(timeout: timeout)
            let activeSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            defer { activeSession.finishTasksAndInvalidate() }
            let task = activeSession.dataTask(with: request)
        #else
            let ownedSession: URLSession?
            let activeSession: URLSession
            if let session {
                ownedSession = nil
                activeSession = session
            } else {
                let created = URLSession(configuration: makeHardenedSessionConfiguration(timeout: timeout))
                ownedSession = created
                activeSession = created
            }
            defer { ownedSession?.finishTasksAndInvalidate() }
            let task = activeSession.dataTask(with: request)
            task.delegate = delegate
        #endif

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                delegate.start(task: task, continuation: continuation)
            }
        } onCancel: {
            delegate.cancel()
        }
    }
}
