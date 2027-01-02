import Foundation

extension QuotaPollingSupport {
    enum ResolvedPollTarget<Target: Sendable>: Sendable {
        case poll(Target)
        case rateLimited(provider: String, retryAfter: TimeInterval)
    }

    static let credentialResolutionQueueKey = DispatchSpecificKey<Bool>()
    static let credentialResolutionQueue: DispatchQueue = {
        let queue = DispatchQueue(
            label: "zmeter.quota.credential-resolution",
            qos: .utility,
            attributes: .concurrent
        )
        queue.setSpecific(key: credentialResolutionQueueKey, value: true)
        return queue
    }()

    /// Offloads synchronous work (such as cold-cache credential probes) onto a non-cooperative
    /// background `DispatchQueue` so Swift concurrency cooperative threads are never blocked.
    static func runOnDispatchQueue<T>(
        _ queue: DispatchQueue = credentialResolutionQueue,
        _ work: @escaping () -> T
    ) async -> T {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: work())
            }
        }
    }

    /// Polls pre-resolved entries concurrently while emitting `.rateLimited(retryAfter:)` directly
    /// for providers that were short-circuited by backoff before credential resolution, preserving
    /// exact input order.
    static func pollResolvedTargetsAsync<Target: Sendable>(
        entries: [ResolvedPollTarget<Target>],
        maxConcurrency: Int,
        backoff: QuotaBackoffContext = QuotaBackoffContext(),
        source: (Target) -> QuotaSource,
        fetch: @escaping @Sendable (Target) async throws -> ProviderQuota
    ) async -> [PollResult] {
        guard !entries.isEmpty else { return [] }

        var slots: [PollResult?] = Array(repeating: nil, count: entries.count)
        var activeTargets: [Target] = []
        var activeIndices: [Int] = []

        for (index, entry) in entries.enumerated() {
            switch entry {
            case let .poll(target):
                activeTargets.append(target)
                activeIndices.append(index)
            case let .rateLimited(provider, retryAfter):
                slots[index] = (
                    provider: provider,
                    result: .failure(DirectAPIBalanceError.rateLimited(retryAfter: retryAfter))
                )
            }
        }

        if !activeTargets.isEmpty {
            let activeResults = await pollConcurrentlyAsync(
                targets: activeTargets,
                maxConcurrency: maxConcurrency,
                backoff: backoff,
                source: source,
                fetch: fetch
            )
            for (resultIndex, pollResult) in activeResults.enumerated() where resultIndex < activeIndices.count {
                slots[activeIndices[resultIndex]] = pollResult
            }
        }

        return slots.compactMap { $0 }
    }
}
