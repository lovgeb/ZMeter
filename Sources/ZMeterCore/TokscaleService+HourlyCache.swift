import Foundation

struct HourlyCombinedSignature: Equatable, Hashable, Sendable {
    let hourKey: String
    let clients: [String]
    let input: Int
    let output: Int
    let cacheRead: Int
    let cacheWrite: Int
    let messageCount: Int?

    init(hourKey: String, entry: HourlyJSON.Entry) {
        self.hourKey = hourKey
        clients = entry.clients
        input = entry.input
        output = entry.output
        cacheRead = entry.cacheRead
        cacheWrite = entry.cacheWrite
        messageCount = entry.messageCount
    }
}

struct HourlyBreakdownKey: Equatable, Hashable, Sendable {
    let hourKey: String
    let clients: [String]
}

final class HourlyBreakdownCache: @unchecked Sendable {
    private struct CachedEntry {
        let combinedSignature: HourlyCombinedSignature?
        let entries: [HourlyJSON.Entry]
    }

    private final class InFlightRequest {
        let generation: UInt64
        let combinedSignature: HourlyCombinedSignature?
        var waiters: [([HourlyJSON.Entry]) -> Void]

        init(
            generation: UInt64,
            combinedSignature: HourlyCombinedSignature?,
            completion: @escaping ([HourlyJSON.Entry]) -> Void
        ) {
            self.generation = generation
            self.combinedSignature = combinedSignature
            waiters = [completion]
        }
    }

    enum Acquisition {
        case hit([HourlyJSON.Entry])
        case joined
        case run(UInt64)
    }

    private let lock = NSLock()
    private var entriesByKey: [HourlyBreakdownKey: CachedEntry] = [:]
    private var inFlightByKey: [HourlyBreakdownKey: [InFlightRequest]] = [:]
    private var latestGenerationByKey: [HourlyBreakdownKey: UInt64] = [:]

    func acquire(
        key: HourlyBreakdownKey,
        combinedSignature: HourlyCombinedSignature?,
        completion: @escaping ([HourlyJSON.Entry]) -> Void
    ) -> Acquisition {
        lock.lock()
        defer { lock.unlock() }

        pruneStaleHoursLocked(keeping: key.hourKey)

        if let cached = entriesByKey[key] {
            if let combinedSignature {
                if cached.combinedSignature == combinedSignature {
                    return .hit(cached.entries)
                }
                entriesByKey.removeValue(forKey: key)
            } else {
                return .hit(cached.entries)
            }
        }

        if let existing = inFlightByKey[key]?.last(where: {
            combinedSignature == nil || $0.combinedSignature == combinedSignature
        }) {
            existing.waiters.append(completion)
            return .joined
        }

        let nextGeneration = latestGenerationByKey[key, default: 0] &+ 1
        latestGenerationByKey[key] = nextGeneration
        let request = InFlightRequest(
            generation: nextGeneration,
            combinedSignature: combinedSignature,
            completion: completion
        )
        inFlightByKey[key, default: []].append(request)
        return .run(nextGeneration)
    }

    func finish(
        key: HourlyBreakdownKey,
        generation: UInt64,
        combinedSignature: HourlyCombinedSignature?,
        entries: [HourlyJSON.Entry]
    ) -> [([HourlyJSON.Entry]) -> Void] {
        lock.lock()
        var waiters: [([HourlyJSON.Entry]) -> Void] = []
        if var activeList = inFlightByKey[key],
           let idx = activeList.firstIndex(where: { $0.generation == generation })
        {
            waiters = activeList.remove(at: idx).waiters
            if activeList.isEmpty {
                inFlightByKey.removeValue(forKey: key)
            } else {
                inFlightByKey[key] = activeList
            }
        }

        if latestGenerationByKey[key] == generation {
            pruneStaleHoursLocked(keeping: key.hourKey)
            if !entries.isEmpty {
                entriesByKey[key] = CachedEntry(
                    combinedSignature: combinedSignature,
                    entries: entries
                )
            } else {
                entriesByKey.removeValue(forKey: key)
            }
        }
        lock.unlock()
        return waiters
    }

    func invalidateIfSignatureChanged(
        key: HourlyBreakdownKey,
        combinedSignature: HourlyCombinedSignature
    ) {
        lock.lock()
        defer { lock.unlock() }
        pruneStaleHoursLocked(keeping: key.hourKey)
        if let cached = entriesByKey[key],
           let existingSignature = cached.combinedSignature,
           existingSignature != combinedSignature
        {
            entriesByKey.removeValue(forKey: key)
        }
    }

    func invalidateHour(_ hourKey: String) {
        lock.lock()
        defer { lock.unlock() }
        entriesByKey = entriesByKey.filter { $0.key.hourKey != hourKey }
    }

    private func pruneStaleHoursLocked(keeping hourKey: String) {
        guard entriesByKey.keys.contains(where: { $0.hourKey != hourKey }) else { return }
        entriesByKey = entriesByKey.filter { $0.key.hourKey == hourKey }
    }
}

extension TokscaleService {
    private final class HourlyBatchState: @unchecked Sendable {
        private let lock = NSLock()
        private let clientCount: Int
        private var nextIndex = 0
        private var remainingWorkers: Int
        private var slots: [HourlyJSON.Entry?]

        init(clientCount: Int, workerCount: Int) {
            self.clientCount = clientCount
            remainingWorkers = workerCount
            slots = [HourlyJSON.Entry?](repeating: nil, count: clientCount)
        }

        func nextClientIndex() -> Int? {
            lock.lock()
            defer { lock.unlock() }
            guard nextIndex < clientCount else { return nil }
            let index = nextIndex
            nextIndex += 1
            return index
        }

        func store(_ entry: HourlyJSON.Entry?, at index: Int) {
            lock.lock()
            slots[index] = entry
            lock.unlock()
        }

        func completeWorker() -> [HourlyJSON.Entry]? {
            lock.lock()
            defer { lock.unlock() }
            remainingWorkers -= 1
            guard remainingWorkers == 0 else { return nil }
            return slots.compactMap { $0 }
        }
    }

    func fetchPerClientEntriesCoalesced(
        hourKey: String,
        clients: [String],
        combinedSignature: HourlyCombinedSignature?,
        completion: @escaping ([HourlyJSON.Entry]) -> Void
    ) {
        guard !clients.isEmpty else {
            completion([])
            return
        }
        let key = HourlyBreakdownKey(hourKey: hourKey, clients: clients)
        switch hourlyBreakdownCache.acquire(
            key: key,
            combinedSignature: combinedSignature,
            completion: completion
        ) {
        case let .hit(cached):
            completion(cached)
        case .joined:
            return
        case let .run(generation):
            dispatchBoundedHourlyWorkers(
                hourKey: hourKey,
                clients: clients
            ) { [self] entries in
                let waiters = hourlyBreakdownCache.finish(
                    key: key,
                    generation: generation,
                    combinedSignature: combinedSignature,
                    entries: entries
                )
                for waiter in waiters {
                    waiter(entries)
                }
            }
        }
    }

    private func dispatchBoundedHourlyWorkers(
        hourKey: String,
        clients: [String],
        completion: @escaping ([HourlyJSON.Entry]) -> Void
    ) {
        let workerCount = min(Self.maxHourlyConcurrency, clients.count)
        let batchState = HourlyBatchState(clientCount: clients.count, workerCount: workerCount)

        for _ in 0 ..< workerCount {
            hourlyWorkerQueue.async { [self] in
                while let index = batchState.nextClientIndex() {
                    let entry = currentHourEntry(hourKey, clientFilter: clients[index])
                    batchState.store(entry, at: index)
                }
                if let entries = batchState.completeWorker() {
                    completion(entries)
                }
            }
        }
    }
}
