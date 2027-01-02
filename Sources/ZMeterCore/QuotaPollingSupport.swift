import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Shared rate-limit backoff configuration passed to concurrent quota pollers.
struct QuotaBackoffContext: Sendable {
    let store: QuotaBackoffStore?
    let ignore: Bool
    let now: Date

    init(
        store: QuotaBackoffStore? = nil,
        ignore: Bool = false,
        now: Date = Date()
    ) {
        self.store = store
        self.ignore = ignore
        self.now = now
    }
}

/// Shared dispatch configuration for bounded GCD worker-pool polling.
struct QuotaWorkerDispatch: @unchecked Sendable {
    let maxConcurrency: Int
    let queue: DispatchQueue
    let group: DispatchGroup
    let backoff: QuotaBackoffContext

    init(
        maxConcurrency: Int,
        queue: DispatchQueue,
        group: DispatchGroup,
        backoff: QuotaBackoffContext = QuotaBackoffContext()
    ) {
        self.maxConcurrency = maxConcurrency
        self.queue = queue
        self.group = group
        self.backoff = backoff
    }
}

/// Lock-guarded work queue and ordered result collector shared by GCD worker-pool pollers.
final class PollWorkerCollector<Element>: @unchecked Sendable {
    private let lock = NSLock()
    private let targetCount: Int
    private var nextIndex = 0
    private var remainingWorkers: Int
    private var slots: [Element?]

    init(count: Int, workerCount: Int) {
        targetCount = count
        remainingWorkers = workerCount
        slots = Array(repeating: nil, count: count)
    }

    func nextTargetIndex() -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard nextIndex < targetCount else { return nil }
        let index = nextIndex
        nextIndex += 1
        return index
    }

    func set(index: Int, value: Element) {
        lock.lock()
        slots[index] = value
        lock.unlock()
    }

    func completeWorker() -> [Element]? {
        lock.lock()
        defer { lock.unlock() }
        remainingWorkers -= 1
        guard remainingWorkers == 0 else { return nil }
        return slots.compactMap { $0 }
    }
}

/// Shared internal helpers for bounded concurrent quota polling, GET JSON request setup,
/// and transport error mapping across direct-API and web-session pollers.
enum QuotaPollingSupport {
    typealias PollResult = (provider: String, result: Result<[ProviderQuota], Error>)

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

    /// Executes `request` asynchronously via `runner`, rethrowing `CancellationError` and mapping
    /// any other thrown transport error through `DirectAPIHTTPTransport.mapTransportError`.
    static func executeMappedRequestAsync(
        _ request: URLRequest,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> DirectAPIHTTPResponse {
        do {
            return try await runner(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw DirectAPIHTTPTransport.mapTransportError(error)
        }
    }

    /// Polls `targets` concurrently using a bounded `TaskGroup` sliding window of size
    /// `max(1, maxConcurrency)`, short-circuiting backed-off sources before spawning child tasks
    /// and returning results in the exact input order.
    static func pollConcurrentlyAsync<Target: Sendable>(
        targets: [Target],
        maxConcurrency: Int,
        backoff: QuotaBackoffContext = QuotaBackoffContext(),
        source: (Target) -> QuotaSource,
        fetch: @escaping @Sendable (Target) async throws -> ProviderQuota
    ) async -> [PollResult] {
        guard !targets.isEmpty else { return [] }

        let limit = max(1, maxConcurrency)
        var slots: [PollResult?] = Array(repeating: nil, count: targets.count)

        await withTaskGroup(of: (Int, String, Result<[ProviderQuota], Error>).self) { group in
            var nextIndex = 0

            func enqueueNext() {
                while nextIndex < targets.count, !Task.isCancelled {
                    let index = nextIndex
                    let target = targets[index]
                    nextIndex += 1
                    let targetSource = source(target)
                    let targetProvider = providerKey(for: targetSource)
                    if !backoff.ignore, let remaining = backoff.store?.remainingBackoff(
                        for: targetSource,
                        at: backoff.now
                    ) {
                        let skippedError = DirectAPIBalanceError.rateLimited(retryAfter: remaining)
                        slots[index] = (provider: targetProvider, result: .failure(skippedError))
                        continue
                    }
                    group.addTask {
                        let outcome = await pollSingleTargetAsync(
                            target: target,
                            source: targetSource,
                            backoff: backoff,
                            fetch: fetch
                        )
                        return (index, targetProvider, outcome)
                    }
                    return
                }
            }

            for _ in 0 ..< min(limit, targets.count) {
                enqueueNext()
            }

            for await (index, targetProvider, outcome) in group {
                slots[index] = (provider: targetProvider, result: outcome)
                enqueueNext()
            }
        }

        return slots.compactMap { $0 }
    }

    /// Polls `targets` concurrently on `dispatch.queue` using a bounded worker pool of size
    /// `min(max(1, dispatch.maxConcurrency), targets.count)` tied to `dispatch.group`,
    /// short-circuiting backed-off sources and invoking `completion` once all workers finish.
    static func enqueuePollConcurrently<Target>(
        targets: [Target],
        dispatch: QuotaWorkerDispatch,
        source: @escaping (Target) -> QuotaSource,
        fetch: @escaping (Target) throws -> ProviderQuota,
        completion: @escaping ([PollResult]) -> Void
    ) {
        guard !targets.isEmpty else {
            completion([])
            return
        }

        let workerCount = min(max(1, dispatch.maxConcurrency), targets.count)
        let collector = PollWorkerCollector<PollResult>(count: targets.count, workerCount: workerCount)

        for _ in 0 ..< workerCount {
            dispatch.group.enter()
            dispatch.queue.async {
                defer { dispatch.group.leave() }
                while let index = collector.nextTargetIndex() {
                    let target = targets[index]
                    let targetSource = source(target)
                    let targetProvider = providerKey(for: targetSource)
                    let outcome = pollSingleTargetSync(
                        target: target,
                        source: targetSource,
                        backoff: dispatch.backoff,
                        fetch: fetch
                    )
                    collector.set(index: index, value: (provider: targetProvider, result: outcome))
                }
                if let snapshot = collector.completeWorker() {
                    completion(snapshot)
                }
            }
        }
    }

    private static func providerKey(for source: QuotaSource) -> String {
        switch source {
        case let .directAPI(provider), let .webSession(provider), let .localIDE(provider):
            provider
        case let .localExtension(id):
            id
        case .tokscale, .omp, .agy, .amp:
            source.rawValue
        }
    }

    private static func pollSingleTargetAsync<Target: Sendable>(
        target: Target,
        source: QuotaSource,
        backoff: QuotaBackoffContext,
        fetch: @escaping @Sendable (Target) async throws -> ProviderQuota
    ) async -> Result<[ProviderQuota], Error> {
        do {
            try Task.checkCancellation()
            let quota = try await fetch(target)
            backoff.store?.recordSuccess(for: source)
            return .success([quota])
        } catch {
            let mapped = DirectAPIHTTPTransport.mapTransportError(error)
            if case let .rateLimited(retryAfter) = mapped {
                backoff.store?.recordRateLimit(for: source, retryAfter: retryAfter, at: backoff.now)
            }
            return .failure(mapped)
        }
    }

    private static func pollSingleTargetSync<Target>(
        target: Target,
        source: QuotaSource,
        backoff: QuotaBackoffContext,
        fetch: (Target) throws -> ProviderQuota
    ) -> Result<[ProviderQuota], Error> {
        if !backoff.ignore, let remaining = backoff.store?.remainingBackoff(for: source, at: backoff.now) {
            return .failure(DirectAPIBalanceError.rateLimited(retryAfter: remaining))
        }
        do {
            let quota = try fetch(target)
            backoff.store?.recordSuccess(for: source)
            return .success([quota])
        } catch {
            let mapped = DirectAPIHTTPTransport.mapTransportError(error)
            if case let .rateLimited(retryAfter) = mapped {
                backoff.store?.recordRateLimit(for: source, retryAfter: retryAfter, at: backoff.now)
            }
            return .failure(mapped)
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
