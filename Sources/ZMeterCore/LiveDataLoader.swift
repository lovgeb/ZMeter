import Foundation

/// Headless live-fetch orchestrator used by the `zmeter` CLI when `--fresh` is
/// passed or when the cache is missing/stale. Runs `TokscaleService` and all
/// six local readers without importing AppKit or SwiftUI.
public final class LiveDataLoader: @unchecked Sendable {
    public struct Readers: Sendable {
        public let autoclaw: @Sendable () -> AutoClawSummary
        public let omp: @Sendable () -> OmpSummary
        public let t3: @Sendable () -> T3Summary
        public let openchamber: @Sendable () -> OpenChamberSummary
        public let deveco: @Sendable () -> DevecoSummary
        public let antigravity: @Sendable () -> AntigravitySummary

        public init(
            autoclaw: @escaping @Sendable () -> AutoClawSummary = { AutoClawReader.shared.summarySync() },
            omp: @escaping @Sendable () -> OmpSummary = { OmpReader.shared.summarySync() },
            t3: @escaping @Sendable () -> T3Summary = { T3Reader.shared.summarySync() },
            openchamber: @escaping @Sendable () -> OpenChamberSummary = { OpenChamberReader.shared.summarySync() },
            deveco: @escaping @Sendable () -> DevecoSummary = { DevecoReader.shared.summarySync() },
            antigravity: @escaping @Sendable () -> AntigravitySummary = { AntigravityReader.shared.summarySync() }
        ) {
            self.autoclaw = autoclaw
            self.omp = omp
            self.t3 = t3
            self.openchamber = openchamber
            self.deveco = deveco
            self.antigravity = antigravity
        }

        public static let live = Readers()
    }

    private let service: TokscaleService
    private let cache: SnapshotCache
    private let defaults: UserDefaults
    private let readers: Readers

    public init(
        service: TokscaleService? = nil,
        cache: SnapshotCache = .shared,
        defaults: UserDefaults = ZMeterDefaults.shared,
        readers: Readers = .live
    ) {
        self.service = service ?? TokscaleService(userDefaults: defaults)
        self.cache = cache
        self.defaults = defaults
        self.readers = readers
    }

    /// Performs a full headless refresh across `tokscale`, all six local readers,
    /// and live provider quotas, persists the merged result atomically to cache,
    /// and returns the resulting `CachedSnapshot`.
    public func loadUsageAndQuota(now: Date = Date()) throws -> CachedSnapshot {
        let group = DispatchGroup()
        let concurrent = DispatchQueue.global(qos: .userInitiated)
        let lock = NSLock()

        var graphResult: Result<GraphJSON, Error> = .failure(TokscaleError.binaryNotFound)
        var quotaResult: Result<QuotaFetchResult, Error>?
        var hourlyEntries: [HourlyJSON.Entry] = []
        var autoclawSummary: AutoClawSummary?
        var ompSummary: OmpSummary?
        var t3Summary: T3Summary?
        var openchamberSummary: OpenChamberSummary?
        var devecoSummary: DevecoSummary?
        var antigravitySummary: AntigravitySummary?

        group.enter()
        service.fetchGraph { result in
            lock.lock()
            graphResult = result
            lock.unlock()
            group.leave()
        }

        let profiles = AccountProfilePersistence.load(from: defaults)
        group.enter()
        service.fetchQuota(profiles: profiles) { result in
            lock.lock()
            quotaResult = result
            lock.unlock()
            group.leave()
        }

        group.enter()
        service.fetchCurrentHour { [readers] entries in
            lock.lock()
            hourlyEntries = entries
            lock.unlock()
            if entries.contains(where: { $0.clients.contains(OmpReader.clientID) }) {
                group.enter()
                concurrent.async {
                    let summary = readers.omp()
                    lock.lock()
                    ompSummary = summary
                    lock.unlock()
                    group.leave()
                }
            }
            group.leave()
        }

        group.enter()
        concurrent.async { [readers] in
            let summary = readers.autoclaw()
            lock.lock()
            autoclawSummary = summary
            lock.unlock()
            group.leave()
        }

        group.enter()
        concurrent.async { [readers] in
            let summary = readers.t3()
            lock.lock()
            t3Summary = summary
            lock.unlock()
            group.leave()
        }

        group.enter()
        concurrent.async { [readers] in
            let summary = readers.openchamber()
            lock.lock()
            openchamberSummary = summary
            lock.unlock()
            group.leave()
        }

        group.enter()
        concurrent.async { [readers] in
            let summary = readers.deveco()
            lock.lock()
            devecoSummary = summary
            lock.unlock()
            group.leave()
        }

        group.enter()
        concurrent.async { [readers] in
            let summary = readers.antigravity()
            lock.lock()
            antigravitySummary = summary
            lock.unlock()
            group.leave()
        }

        group.wait()

        let baseJSON: GraphJSON
        switch graphResult {
        case let .success(json):
            baseJSON = json
        case let .failure(error):
            throw error
        }

        let effectiveDeveco = devecoSummary.flatMap { $0.daily.isEmpty ? nil : $0 }
        let effectiveAntigravity = antigravitySummary.flatMap {
            $0.daily.isEmpty && $0.lastWrite == nil ? nil : $0
        }

        let built = SnapshotBuilder.build(
            from: baseJSON,
            autoclaw: autoclawSummary,
            deveco: effectiveDeveco,
            t3: t3Summary,
            antigravity: effectiveAntigravity,
            now: now
        )

        let existing = cache.read()
        let quotas: [ProviderQuota]
        let quotaUpdatedAt: Date?
        let isQuotaStale: Bool
        switch quotaResult {
        case let .some(.success(payload)):
            let merged = DegradedQuotaMerger.merge(
                payload: payload,
                cachedQuotas: existing?.quotas ?? [],
                cachedUpdatedAt: existing?.quotaUpdatedAt,
                now: now
            )
            quotas = merged.quotas
            quotaUpdatedAt = merged.quotaUpdatedAt
            isQuotaStale = merged.isStale
        case .some(.failure), .none:
            quotas = existing?.quotas ?? []
            quotaUpdatedAt = existing?.quotaUpdatedAt
            isQuotaStale = true
        }

        let liveAgents = Self.buildLiveAgents(
            snapshot: built,
            hourlyEntries: hourlyEntries,
            autoclaw: autoclawSummary,
            omp: ompSummary,
            deveco: effectiveDeveco,
            antigravity: effectiveAntigravity,
            t3: t3Summary,
            openchamber: openchamberSummary,
            now: now
        )

        let statusBarKeys = Self.resolveStatusBarProviderKeys(
            quotas: quotas,
            snapshot: built,
            defaults: defaults
        )

        let cached = CachedSnapshot.from(
            snapshot: built,
            quotas: quotas,
            quotaUpdatedAt: quotaUpdatedAt,
            isQuotaStale: isQuotaStale,
            liveAgents: liveAgents,
            statusBarProviderKeys: statusBarKeys,
            generatedAt: now
        )
        try? cache.write(cached)
        return cached
    }

    /// Fetches live provider quotas only, updating the cached snapshot atomically.
    public func loadQuotaOnly(now: Date = Date()) throws -> CachedSnapshot {
        let profiles = AccountProfilePersistence.load(from: defaults)
        let semaphore = DispatchSemaphore(value: 0)
        var quotaResult: Result<QuotaFetchResult, Error> = .failure(TokscaleError.binaryNotFound)
        service.fetchQuota(profiles: profiles) { result in
            quotaResult = result
            semaphore.signal()
        }
        semaphore.wait()

        let payload: QuotaFetchResult
        switch quotaResult {
        case let .success(value):
            payload = value
        case let .failure(error):
            throw error
        }

        let existing = cache.read()
        let merged = DegradedQuotaMerger.merge(
            payload: payload,
            cachedQuotas: existing?.quotas ?? [],
            cachedUpdatedAt: existing?.quotaUpdatedAt,
            now: now
        )

        let settings = QuotaDisplayPersistence.load(from: defaults)
        let subscribedKeys = Set(
            SubscriptionPersistence.load(from: defaults).keys.map {
                SubscriptionAttribution.canonicalKey(for: $0)
            }
        )
        let context = QuotaDefaultContext(subscribedProviderKeys: subscribedKeys)
        let statusBarKeys = settings
            .resolvedStatusBarQuotas(from: merged.quotas, context: context)
            .map(\.accountKey)

        let cached = CachedSnapshot(
            schemaVersion: CachedSnapshot.currentSchemaVersion,
            generatedAt: now,
            quotaUpdatedAt: merged.quotaUpdatedAt,
            isQuotaStale: merged.isStale,
            activeDays: existing?.activeDays ?? 0,
            today: existing?.today ?? Bucket(),
            week: existing?.week ?? Bucket(),
            month: existing?.month ?? Bucket(),
            all: existing?.all ?? Bucket(),
            agents: existing?.agents ?? [],
            liveAgents: existing?.liveAgents ?? [],
            quotas: merged.quotas,
            statusBarProviderKeys: statusBarKeys
        )
        try? cache.write(cached)
        return cached
    }

    private static func resolveStatusBarProviderKeys(
        quotas: [ProviderQuota],
        snapshot: UsageSnapshot,
        defaults: UserDefaults
    ) -> [String] {
        let settings = QuotaDisplayPersistence.load(from: defaults)
        let subscriptions = SubscriptionPersistence.load(from: defaults)
        let subscribedKeys = Set(subscriptions.keys.map { SubscriptionAttribution.canonicalKey(for: $0) })
        let recentPeriod = snapshot.period(.month)
        var usageByProvider: [String: Int] = [:]
        for (providerKey, usage) in recentPeriod.subscriptionUsage where usage.bucket.tokens > 0 {
            usageByProvider[providerKey] = usage.bucket.tokens
        }
        let context = QuotaDefaultContext(
            subscribedProviderKeys: subscribedKeys,
            providerTokenUsage: usageByProvider
        )
        return settings
            .resolvedStatusBarQuotas(from: quotas, context: context)
            .map(\.accountKey)
    }

    static func buildLiveAgents(
        snapshot: UsageSnapshot,
        hourlyEntries: [HourlyJSON.Entry],
        autoclaw: AutoClawSummary?,
        omp: OmpSummary?,
        deveco: DevecoSummary?,
        antigravity: AntigravitySummary?,
        t3: T3Summary?,
        openchamber: OpenChamberSummary?,
        now: Date
    ) -> [LiveAgent] {
        LiveAgentResolver.resolve(
            snapshot: snapshot,
            currentHourByClient: LiveAgentResolver.currentHourByClient(from: hourlyEntries),
            readers: LiveAgentResolver.ReaderSummaries(
                autoclaw: autoclaw,
                omp: omp,
                deveco: deveco,
                antigravity: antigravity,
                t3Summary: t3,
                openchamber: openchamber
            ),
            now: now
        ).liveAgents
    }
}
