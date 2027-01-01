import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public extension LocalRuntimeCollector {
    static let maxResponseBytes = 2 * 1024 * 1024

    internal static let sharedLoopbackSession: URLSession = .init(
        configuration: makeHardenedSessionConfiguration(timeout: defaultProbeTimeout)
    )

    static func makeHardenedSessionConfiguration(timeout: TimeInterval) -> URLSessionConfiguration {
        BoundedHTTPTransport.makeHardenedSessionConfiguration(
            timeout: timeout,
            waitsForConnectivity: false,
            proxyPolicy: .directLoopback
        )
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

        let delegate = BoundedHTTPStreamingDelegate(
            maxResponseBytes: maxResponseBytes,
            redirectPolicy: .rejectAll
        )
        #if canImport(FoundationNetworking)
            let config = session?.configuration ?? makeHardenedSessionConfiguration(timeout: timeout)
            let activeSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            defer { activeSession.invalidateAndCancel() }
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

        do {
            let response = try await BoundedHTTPTransport.executeAsync(
                task: task,
                delegate: delegate,
                timeout: timeout
            )
            return (response.body, response.statusCode)
        } catch {
            return nil
        }
    }
}
