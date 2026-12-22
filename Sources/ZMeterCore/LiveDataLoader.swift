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
        service.fetchCurrentHour { entries in
            lock.lock()
            hourlyEntries = entries
            lock.unlock()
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
            let summary = readers.omp()
            lock.lock()
            ompSummary = summary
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
            let hasFailures = payload.sourceHealth.contains { $0.status == .failed }
            if hasFailures, !payload.quotas.isEmpty, let existing {
                let liveKeys = Set(payload.quotas.map(\.accountKey))
                let retained = existing.quotas.filter { !liveKeys.contains($0.accountKey) }
                quotas = payload.quotas + retained
                quotaUpdatedAt = existing.quotaUpdatedAt
                isQuotaStale = true
            } else if hasFailures {
                quotas = existing?.quotas ?? payload.quotas
                quotaUpdatedAt = existing?.quotaUpdatedAt
                isQuotaStale = true
            } else {
                quotas = payload.quotas
                quotaUpdatedAt = now
                isQuotaStale = false
            }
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
        let hasFailures = payload.sourceHealth.contains { $0.status == .failed }
        let mergedQuotas: [ProviderQuota]
        if hasFailures, !payload.quotas.isEmpty, let existing {
            let liveKeys = Set(payload.quotas.map(\.accountKey))
            let retained = existing.quotas.filter { !liveKeys.contains($0.accountKey) }
            mergedQuotas = payload.quotas + retained
        } else {
            mergedQuotas = payload.quotas
        }

        let settings = QuotaDisplayPersistence.load(from: defaults)
        let subscribedKeys = Set(
            SubscriptionPersistence.load(from: defaults).keys.map {
                SubscriptionAttribution.canonicalKey(for: $0)
            }
        )
        let context = QuotaDefaultContext(subscribedProviderKeys: subscribedKeys)
        let statusBarKeys = settings
            .resolvedStatusBarQuotas(from: mergedQuotas, context: context)
            .map(\.accountKey)

        let cached = CachedSnapshot(
            schemaVersion: CachedSnapshot.currentSchemaVersion,
            generatedAt: now,
            quotaUpdatedAt: hasFailures ? existing?.quotaUpdatedAt : now,
            isQuotaStale: hasFailures,
            activeDays: existing?.activeDays ?? 0,
            today: existing?.today ?? Bucket(),
            week: existing?.week ?? Bucket(),
            month: existing?.month ?? Bucket(),
            all: existing?.all ?? Bucket(),
            agents: existing?.agents ?? [],
            liveAgents: existing?.liveAgents ?? [],
            quotas: mergedQuotas,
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
        let currentHourByClient = Dictionary(
            hourlyEntries.flatMap { entry in entry.clients.map { ($0, entry) } },
            uniquingKeysWith: { first, _ in first }
        )

        var working = Set(currentHourByClient.keys)
        if let ac = autoclaw {
            let last = [ac.lastActivity, ac.lastWrite].compactMap { $0 }.max()
            if let last, now.timeIntervalSince(last) < AutoClawReader.activeWindow {
                working.insert(AutoClawReader.clientID)
            }
        }
        if let last = deveco?.lastActivity, now.timeIntervalSince(last) < DevecoReader.activeWindow {
            working.insert(DevecoReader.clientID)
        }
        if let ag = antigravity {
            let last = [ag.lastActivity, ag.lastWrite].compactMap { $0 }.max()
            if let last, now.timeIntervalSince(last) < AntigravityReader.activeWindow {
                working.insert(AntigravityReader.clientID)
            }
        }
        for (id, last) in [(T3Reader.clientID, t3?.lastActivity),
                           (OpenChamberReader.clientID, openchamber?.lastActivity)]
        {
            if let last, now.timeIntervalSince(last) < T3Reader.activeWindow {
                working.insert(id)
            }
        }

        return working.map { id -> LiveAgent in
            let agent = snapshot.agentByID[id]
            let hourEntry = currentHourByClient[id].flatMap { $0.clients == [id] ? $0 : nil }
            var hour: LiveAgent.HourStat?
            if id == AntigravityReader.clientID {
                let agHour = antigravity?.currentHour
                let totalTokens = (hourEntry?.tokens ?? 0).addingSaturating(agHour?.tokens ?? 0)
                if totalTokens > 0 {
                    let entryMessages = hourEntry?.messageCount ?? 0
                    let totalMessages = entryMessages.addingSaturating(agHour?.messages ?? 0)
                    hour = LiveAgent.HourStat(tokens: totalTokens, messages: totalMessages)
                }
            } else if let entry = hourEntry {
                hour = LiveAgent.HourStat(tokens: entry.tokens, messages: entry.messageCount ?? 0)
            } else if id == AutoClawReader.clientID, let current = autoclaw?.currentHour, current.tokens > 0 {
                hour = LiveAgent.HourStat(tokens: current.tokens, messages: current.messages)
            }

            let last: Date? = switch id {
            case AutoClawReader.clientID:
                [autoclaw?.lastActivity, autoclaw?.lastWrite].compactMap { $0 }.max()
            case DevecoReader.clientID:
                deveco?.lastActivity
            case AntigravityReader.clientID:
                [antigravity?.lastActivity, antigravity?.lastWrite].compactMap { $0 }.max()
            case T3Reader.clientID:
                t3?.lastActivity
            case OpenChamberReader.clientID:
                openchamber?.lastActivity
            default:
                nil
            }

            let models = runningModels(
                id: id,
                agent: agent,
                hourModels: hourEntry?.models,
                omp: omp,
                antigravity: antigravity,
                t3: t3,
                openchamber: openchamber
            )

            return LiveAgent(
                id: id,
                hour: hour,
                lastActivity: last,
                today: agent?.today ?? Bucket(),
                models: models
            )
        }
        .sorted {
            if $0.today.tokens != $1.today.tokens { return $0.today.tokens > $1.today.tokens }
            return AgentNaming.displayName(for: $0.id) < AgentNaming.displayName(for: $1.id)
        }
    }

    private static func runningModels(
        id: String,
        agent: AgentUsage?,
        hourModels: [String]?,
        omp: OmpSummary?,
        antigravity: AntigravitySummary?,
        t3: T3Summary?,
        openchamber: OpenChamberSummary?
    ) -> [String] {
        switch id {
        case T3Reader.clientID:
            return (t3?.hosted ?? []).map(\.label)
        case OpenChamberReader.clientID:
            return (openchamber?.hosted ?? []).map(\.label)
        default:
            break
        }
        let ranked = (agent?.models ?? []).filter { $0.tokens > 0 }.map(\.model)
        var current: [String] = []
        if id == OmpReader.clientID, let live = omp?.liveModels, !live.isEmpty {
            let liveSet = Set(live.map(ModelName.canonical))
            current = ranked.filter(liveSet.contains) + liveSet.subtracting(ranked).sorted()
        } else if id == AntigravityReader.clientID, let live = antigravity?.liveModels, !live.isEmpty {
            let liveSet = Set(live.map(ModelName.canonical))
            current = ranked.filter(liveSet.contains) + liveSet.subtracting(ranked).sorted()
        } else if let hourModels {
            let inHour = Set(hourModels.map(ModelName.canonical))
            current = ranked.filter(inHour.contains)
        }
        return Array((current.isEmpty ? ranked : current).prefix(2))
    }
}
