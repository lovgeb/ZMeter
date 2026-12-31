import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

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
        delegate: BoundedHTTPStreamingDelegate,
        timeout: TimeInterval? = nil
    ) async throws -> BoundedHTTPResponse {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(task: task, continuation: continuation, timeout: timeout)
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
        configuration: URLSessionConfiguration,
        session: URLSession? = nil
    ) throws -> BoundedHTTPResponse {
        let semaphore = DispatchSemaphore(value: 0)
        let delegate = BoundedHTTPStreamingDelegate(
            maxResponseBytes: maxResponseBytes,
            redirectPolicy: redirectPolicy,
            semaphore: semaphore
        )
        #if canImport(FoundationNetworking)
            _ = session
            let activeSession = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
            defer { activeSession.invalidateAndCancel() }
            let task = activeSession.dataTask(with: request)
        #else
            let ownedSession: URLSession?
            let activeSession: URLSession
            if let session {
                ownedSession = nil
                activeSession = session
            } else {
                let created = URLSession(configuration: configuration)
                ownedSession = created
                activeSession = created
            }
            defer { ownedSession?.invalidateAndCancel() }
            let task = activeSession.dataTask(with: request)
            task.delegate = delegate
        #endif

        task.resume()

        if semaphore.wait(timeout: .now() + timeout + 1) == .timedOut {
            task.cancel()
            delegate.recordTimeout()
            throw BoundedHTTPStreamingError.timedOut
        }
        return try delegate.takeResult()
    }
}
