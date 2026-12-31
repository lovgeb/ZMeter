import Foundation

/// Read-only HTTP/1.1 router for ZMeter's loopback API (`/v1/*`) and MCP endpoint (`/mcp`).
public enum LocalAPIRouter {
    public static func handle(
        _ request: LocalHTTPRequest,
        stateBox: LocalAPIStateBox,
        cache: LocalAPIResponseCache? = nil,
        expectedPort: Int? = nil,
        now: Date = Date()
    ) -> LocalHTTPResponse {
        let (snapshot, revision) = stateBox.readWithRevision()
        return handle(
            request,
            state: snapshot,
            revision: revision,
            cache: cache,
            expectedPort: expectedPort,
            now: now
        )
    }

    public static func handle(
        _ request: LocalHTTPRequest,
        state: LocalAPIStateSnapshot,
        revision: Int? = nil,
        cache: LocalAPIResponseCache? = nil,
        expectedPort: Int? = nil,
        now: Date = Date()
    ) -> LocalHTTPResponse {
        guard let rawHost = request.header("host") else {
            return LocalHTTPResponse.error(
                statusCode: 400,
                reasonPhrase: "Bad Request",
                message: "Missing required Host header."
            )
        }
        guard LocalHTTPHostValidator.isAllowedHost(rawHost, expectedPort: expectedPort) else {
            return LocalHTTPResponse.error(
                statusCode: 403,
                reasonPhrase: "Forbidden",
                message: "Non-loopback Host header rejected."
            )
        }
        guard LocalHTTPHostValidator.isAllowedOrigin(request.header("origin")) else {
            return LocalHTTPResponse.error(
                statusCode: 403,
                reasonPhrase: "Forbidden",
                message: "Cross-origin request rejected."
            )
        }
        return route(request, state: state, revision: revision, cache: cache, now: now)
    }

    private static func route(
        _ request: LocalHTTPRequest,
        state: LocalAPIStateSnapshot,
        revision: Int?,
        cache: LocalAPIResponseCache?,
        now: Date
    ) -> LocalHTTPResponse {
        if request.routePath == "/mcp" {
            guard request.method == "POST" else { return .methodNotAllowed(allow: "POST") }
            return LocalAPIMCPHandler.handle(
                body: request.body,
                state: state,
                revision: revision,
                cache: cache,
                now: now
            )
        }
        return routeReadOnlyV1(request, state: state, revision: revision, cache: cache, now: now)
    }

    private static func routeReadOnlyV1(
        _ request: LocalHTTPRequest,
        state: LocalAPIStateSnapshot,
        revision: Int?,
        cache: LocalAPIResponseCache?,
        now: Date
    ) -> LocalHTTPResponse {
        let supportedGetPaths: Set = ["/v1/health", "/v1/quota", "/v1/usage", "/v1/history", "/v1/sessions"]
        guard supportedGetPaths.contains(request.routePath) else {
            return LocalHTTPResponse.error(
                statusCode: 404,
                reasonPhrase: "Not Found",
                message: "Unknown endpoint '\(request.routePath)'."
            )
        }
        guard request.method == "GET" else { return .methodNotAllowed(allow: "GET") }
        let cacheKey = makeCacheKey(
            routePath: request.routePath,
            queryItems: request.queryItems,
            state: state,
            revision: revision,
            now: now
        )
        if let cache, let cacheKey, let cachedData = cache.data(for: cacheKey) {
            return LocalHTTPResponse.json(body: cachedData)
        }
        switch request.routePath {
        case "/v1/health":
            return encodeJSONResponse(buildHealthPayload(state: state, now: now), cache: cache, cacheKey: cacheKey)
        case "/v1/quota":
            return encodeJSONResponse(
                buildQuotaPayload(state: state, provider: request.queryItems["provider"], now: now),
                cache: cache,
                cacheKey: cacheKey
            )
        case "/v1/usage":
            return encodeJSONResponse(buildUsagePayload(state: state, now: now), cache: cache, cacheKey: cacheKey)
        case "/v1/sessions":
            return encodeJSONResponse(
                buildSessionsPayload(state: state, queryItems: request.queryItems, now: now),
                cache: cache,
                cacheKey: cacheKey
            )
        default:
            return encodeJSONResponse(
                buildHistoryPayload(state: state, provider: request.queryItems["provider"]),
                cache: cache,
                cacheKey: cacheKey
            )
        }
    }

    static func makeCacheKey(
        routePath: String,
        queryItems: [String: String] = [:],
        state: LocalAPIStateSnapshot,
        revision: Int?,
        now: Date
    ) -> LocalAPIResponseCacheKey? {
        guard let revision else { return nil }
        switch routePath {
        case "/v1/quota":
            let snapshot = state.cachedSnapshot
            return LocalAPIResponseCacheKey(
                revision: revision,
                routePath: routePath,
                normalizedQuery: normalizedProviderQuery(queryItems["provider"]),
                ageSeconds: max(0, Int(snapshot.ageSeconds(relativeTo: now))),
                isStale: snapshot.isStale(maxAge: ZMeterAppInfo.defaultQueryMaxAge, now: now)
            )
        case "/v1/usage":
            let snapshot = state.cachedSnapshot
            return LocalAPIResponseCacheKey(
                revision: revision,
                routePath: routePath,
                ageSeconds: max(0, Int(snapshot.ageSeconds(relativeTo: now))),
                isStale: snapshot.isStale(maxAge: ZMeterAppInfo.defaultQueryMaxAge, now: now)
            )
        case "/v1/history":
            return LocalAPIResponseCacheKey(
                revision: revision,
                routePath: routePath,
                normalizedQuery: normalizedProviderQuery(queryItems["provider"])
            )
        case "/v1/health":
            return LocalAPIResponseCacheKey(revision: revision, routePath: routePath)
        case "/v1/sessions":
            return LocalAPIResponseCacheKey(
                revision: revision,
                routePath: routePath,
                normalizedQuery: LocalAPIResponseCacheKey.normalizeQueryItems(queryItems)
            )
        default:
            return nil
        }
    }

    private static func normalizedProviderQuery(_ provider: String?) -> String {
        guard let provider else { return "" }
        let trimmed = provider.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return "provider=\(QuotaParser.canonicalKey(for: trimmed))"
    }
}

public extension LocalAPIRouter {
    static func buildHealthPayload(
        state: LocalAPIStateSnapshot,
        now _: Date = Date()
    ) -> LocalAPIHealthPayload {
        let statuses: [ProviderServiceStatus] = state.quotaSettings.providerStatusChecksEnabled
            ? state.providerStatuses.values.sorted { $0.providerKey < $1.providerKey }
            : []
        let sources = state.quotaHealth.sources.map(LocalAPISourceHealth.init(from:))
        let status = state.quotaHealth.isDegraded ? "degraded" : "ok"
        return LocalAPIHealthPayload(
            status: status,
            version: ZMeterAppInfo.version,
            generatedAt: state.cachedSnapshot.generatedAt,
            quotaUpdatedAt: state.cachedSnapshot.quotaUpdatedAt,
            isQuotaStale: state.quotaHealth.isStale || state.cachedSnapshot.isQuotaStale,
            hasFailure: state.quotaHealth.hasFailure,
            sources: sources,
            providerStatuses: statuses
        )
    }

    static func buildQuotaPayload(
        state: LocalAPIStateSnapshot,
        provider: String? = nil,
        now: Date = Date()
    ) -> LocalAPIQuotaPayload {
        buildQuotaPayload(
            state: state,
            provider: provider,
            now: now,
            activeQuotasProvider: orderedActiveQuotas(from:settings:context:)
        )
    }

    internal static func buildQuotaPayload(
        state: LocalAPIStateSnapshot,
        provider: String? = nil,
        now: Date = Date(),
        activeQuotasProvider: (CachedSnapshot, QuotaDisplaySettings, QuotaDefaultContext) -> [ProviderQuota]
    ) -> LocalAPIQuotaPayload {
        let snapshot = state.cachedSnapshot
        let settings = state.quotaSettings
        let context = state.quotaDefaultContext
        let active = activeQuotasProvider(snapshot, settings, context)
        let ordered = prioritizedQuotas(from: snapshot, settings: settings, active: active)
        let activeKeys = active.map(\.accountKey)

        let filteredQuotas: [ProviderQuota]
        if let provider, !provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let targetKey = QuotaParser.canonicalKey(for: provider)
            filteredQuotas = ordered.filter {
                $0.canonicalKey == targetKey || $0.accountKey == targetKey
            }
        } else {
            filteredQuotas = ordered
        }

        let age = max(0, Int(snapshot.ageSeconds(relativeTo: now)))
        let isStale = snapshot.isStale(maxAge: ZMeterAppInfo.defaultQueryMaxAge, now: now)
        return LocalAPIQuotaPayload(
            schemaVersion: snapshot.schemaVersion,
            generatedAt: snapshot.generatedAt,
            quotaUpdatedAt: snapshot.quotaUpdatedAt,
            stale: isStale,
            isQuotaStale: snapshot.isQuotaStale || state.quotaHealth.isDegraded,
            ageSeconds: age,
            statusBarProviderKeys: activeKeys,
            quotas: filteredQuotas
        )
    }

    static func buildUsagePayload(
        state: LocalAPIStateSnapshot,
        now: Date = Date()
    ) -> LocalAPIUsagePayload {
        buildUsagePayload(
            state: state,
            now: now,
            activeQuotasProvider: orderedActiveQuotas(from:settings:context:)
        )
    }

    internal static func buildUsagePayload(
        state: LocalAPIStateSnapshot,
        now: Date = Date(),
        activeQuotasProvider: (CachedSnapshot, QuotaDisplaySettings, QuotaDefaultContext) -> [ProviderQuota]
    ) -> LocalAPIUsagePayload {
        let snapshot = state.cachedSnapshot
        let settings = state.quotaSettings
        let context = state.quotaDefaultContext
        let active = activeQuotasProvider(snapshot, settings, context)
        let visibleQuotas = prioritizedQuotas(from: snapshot, settings: settings, active: active)
        let activeKeys = active.map(\.canonicalKey)
        let age = max(0, Int(snapshot.ageSeconds(relativeTo: now)))
        let isStale = snapshot.isStale(maxAge: ZMeterAppInfo.defaultQueryMaxAge, now: now)
        return LocalAPIUsagePayload(
            schemaVersion: snapshot.schemaVersion,
            generatedAt: snapshot.generatedAt,
            quotaUpdatedAt: snapshot.quotaUpdatedAt,
            stale: isStale,
            isQuotaStale: snapshot.isQuotaStale || state.quotaHealth.isDegraded,
            ageSeconds: age,
            activeDays: snapshot.activeDays,
            today: snapshot.today,
            week: snapshot.week,
            month: snapshot.month,
            all: snapshot.all,
            agents: snapshot.agents,
            liveAgents: snapshot.liveAgents,
            localRuntimes: snapshot.localRuntimes,
            quotas: visibleQuotas,
            statusBarProviderKeys: activeKeys
        )
    }

    static func buildHistoryPayload(
        state: LocalAPIStateSnapshot,
        provider: String? = nil
    ) -> QuotaHistorySnapshot {
        let history = state.quotaHistory
        guard let provider, !provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return history
        }
        let targetKey = QuotaParser.canonicalKey(for: provider)
        let filtered = history.series.filter { key, _ in
            key == targetKey || key.hasPrefix("\(targetKey):")
        }
        return QuotaHistorySnapshot(
            schemaVersion: history.schemaVersion,
            updatedAt: history.updatedAt,
            series: filtered
        )
    }

    static func encodeISO8601JSON(_ value: some Encodable) throws -> Data {
        let encoder = SnapshotCache.makeEncoder()
        return try encoder.encode(value)
    }

    private static func encodeJSONResponse(
        _ value: some Encodable,
        cache: LocalAPIResponseCache?,
        cacheKey: LocalAPIResponseCacheKey?
    ) -> LocalHTTPResponse {
        do {
            let data = try encodeISO8601JSON(value)
            if let cache, let cacheKey {
                cache.store(data, for: cacheKey)
            }
            return LocalHTTPResponse.json(body: data)
        } catch {
            return LocalHTTPResponse.error(
                statusCode: 500,
                reasonPhrase: "Internal Server Error",
                message: "Failed to encode JSON response."
            )
        }
    }

    private static func prioritizedQuotas(
        from snapshot: CachedSnapshot,
        settings: QuotaDisplaySettings,
        active: [ProviderQuota]
    ) -> [ProviderQuota] {
        let activeKeys = Set(active.map(\.accountKey))
        let remaining = snapshot.quotas.filter {
            !activeKeys.contains($0.accountKey) && !settings.isProviderHidden($0.accountKey)
        }
        return active + remaining
    }

    internal static func orderedActiveQuotas(
        from snapshot: CachedSnapshot,
        settings: QuotaDisplaySettings,
        context: QuotaDefaultContext
    ) -> [ProviderQuota] {
        let resolved = settings.resolvedStatusBarQuotas(from: snapshot.quotas, context: context)
        if settings.hasCustomized || snapshot.statusBarProviderKeys.isEmpty {
            return resolved
        }
        let byKey = Dictionary(
            snapshot.quotas
                .filter { $0.hasWindowQuota && !settings.isProviderHidden($0.accountKey) }
                .map { ($0.accountKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let cachedOrder = snapshot.statusBarProviderKeys.compactMap { byKey[$0] }
        return cachedOrder.isEmpty ? resolved : cachedOrder
    }
}
