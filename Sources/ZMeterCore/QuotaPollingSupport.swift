import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Shared internal helpers for bounded concurrent quota polling, GET JSON request setup,
/// and transport error mapping across direct-API and web-session pollers.
enum QuotaPollingSupport {
    /// Executes `transform` over `items` concurrently on `queue` with at most `max(1, maxConcurrency)`
    /// in-flight operations at a time, returning results in the exact input order.
    static func mapConcurrently<Input, Output>(
        _ items: [Input],
        maxConcurrency: Int,
        queue: DispatchQueue,
        transform: @escaping (Input) -> Output
    ) -> [Output] {
        guard !items.isEmpty else { return [] }

        let semaphore = DispatchSemaphore(value: max(1, maxConcurrency))
        let group = DispatchGroup()
        let collector = OrderedResultCollector<Output>(count: items.count)

        for (index, item) in items.enumerated() {
            group.enter()
            queue.async {
                semaphore.wait()
                defer {
                    semaphore.signal()
                    group.leave()
                }
                collector.set(index: index, value: transform(item))
            }
        }

        group.wait()
        return collector.snapshot()
    }

    /// Builds a cache-bypassing HTTP `GET` request expecting JSON with optional explicit cookie
    /// handling and caller-supplied headers.
    static func makeJSONGetRequest(
        url: URL,
        timeout: TimeInterval = DirectAPIHTTPTransport.defaultTimeout,
        httpShouldHandleCookies: Bool? = nil,
        headers: [String: String] = [:],
        additionalHeaders: [String: String] = [:]
    ) -> URLRequest {
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: timeout
        )
        request.httpMethod = "GET"
        if let httpShouldHandleCookies {
            request.httpShouldHandleCookies = httpShouldHandleCookies
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        for (name, value) in additionalHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    /// Executes `request` via `runner` and maps any thrown transport error through
    /// `DirectAPIHTTPTransport.mapTransportError`.
    static func executeMappedRequest(
        _ request: URLRequest,
        runner: DirectAPIHTTPTransport.ResponseRunner
    ) throws -> DirectAPIHTTPResponse {
        do {
            return try runner(request)
        } catch {
            throw DirectAPIHTTPTransport.mapTransportError(error)
        }
    }

    private final class OrderedResultCollector<Element>: @unchecked Sendable {
        private let lock = NSLock()
        private var slots: [Element?]

        init(count: Int) {
            slots = Array(repeating: nil, count: count)
        }

        func set(index: Int, value: Element) {
            lock.lock()
            slots[index] = value
            lock.unlock()
        }

        func snapshot() -> [Element] {
            lock.lock()
            let values = slots.compactMap { $0 }
            lock.unlock()
            return values
        }
    }
}
