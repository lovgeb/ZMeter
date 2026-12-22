import Foundation

/// Aggregate token totals persisted for WidgetKit rendering.
/// Contains only non-sensitive aggregate counts (no prompts, credentials, or user PII).
public struct WidgetTokenTotals: Codable, Equatable, Sendable {
    public let todayTokens: Int
    public let weekTokens: Int
    public let todayInputTokens: Int
    public let todayOutputTokens: Int
    public let todayCacheTokens: Int

    public init(
        todayTokens: Int,
        weekTokens: Int,
        todayInputTokens: Int = 0,
        todayOutputTokens: Int = 0,
        todayCacheTokens: Int = 0
    ) {
        self.todayTokens = max(0, todayTokens)
        self.weekTokens = max(0, weekTokens)
        self.todayInputTokens = max(0, todayInputTokens)
        self.todayOutputTokens = max(0, todayOutputTokens)
        self.todayCacheTokens = max(0, todayCacheTokens)
    }
}

/// Versioned JSON snapshot written by the host ZMeter app to the shared App Group
/// container and read exclusively by the WidgetKit extension.
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public static let defaultMaxAge: TimeInterval = 30 * 60

    public let schemaVersion: Int
    public let generatedAt: Date
    public let tokenTotals: WidgetTokenTotals?
    public let quotas: [ProviderQuota]
    public let displaySettings: QuotaDisplaySettings
    public let isQuotaStale: Bool
    public let lastSuccessfulQuotaFetch: Date?
    public let subscribedProviderKeys: [String]
    public let providerTokenUsage: [String: Int]

    public init(
        schemaVersion: Int = WidgetSnapshot.currentSchemaVersion,
        generatedAt: Date = Date(),
        tokenTotals: WidgetTokenTotals?,
        quotas: [ProviderQuota],
        displaySettings: QuotaDisplaySettings,
        isQuotaStale: Bool = false,
        lastSuccessfulQuotaFetch: Date? = nil,
        subscribedProviderKeys: [String] = [],
        providerTokenUsage: [String: Int] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.tokenTotals = tokenTotals
        self.quotas = quotas
        self.displaySettings = displaySettings.sanitized
        self.isQuotaStale = isQuotaStale
        self.lastSuccessfulQuotaFetch = lastSuccessfulQuotaFetch
        self.subscribedProviderKeys = Array(
            Set(
                subscribedProviderKeys
                    .map { SubscriptionAttribution.canonicalKey(for: $0) }
                    .filter { !$0.isEmpty }
            )
        ).sorted()
        var normalizedUsage: [String: Int] = [:]
        for (rawKey, tokens) in providerTokenUsage where tokens > 0 {
            let key = SubscriptionAttribution.canonicalKey(for: rawKey)
            guard !key.isEmpty else { continue }
            normalizedUsage[key] = (normalizedUsage[key] ?? 0).addingSaturating(tokens)
        }
        self.providerTokenUsage = normalizedUsage
    }

    public var quotaDefaultContext: QuotaDefaultContext {
        QuotaDefaultContext(
            subscribedProviderKeys: Set(subscribedProviderKeys),
            providerTokenUsage: providerTokenUsage
        )
    }

    public var statusBarQuotaMode: StatusBarQuotaMode {
        StatusBarQuotaMode.resolve(
            from: quotas,
            settings: displaySettings,
            context: quotaDefaultContext
        )
    }

    public var primaryQuota: ProviderQuota? {
        statusBarQuotaMode.displayedQuotas.first
    }

    public var freshnessReferenceDate: Date {
        if let lastSuccessfulQuotaFetch, lastSuccessfulQuotaFetch < generatedAt {
            return lastSuccessfulQuotaFetch
        }
        return generatedAt
    }

    public func ageSeconds(relativeTo now: Date = Date()) -> TimeInterval {
        max(0, now.timeIntervalSince(generatedAt))
    }

    public func hasCrossedLocalMidnight(
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        let generatedDay = calendar.startOfDay(for: generatedAt)
        let currentDay = calendar.startOfDay(for: now)
        return currentDay > generatedDay
    }

    public func isStale(
        maxAge: TimeInterval = WidgetSnapshot.defaultMaxAge,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        isQuotaStale
            || ageSeconds(relativeTo: now) >= max(0, maxAge)
            || hasCrossedLocalMidnight(now: now, calendar: calendar)
    }

    /// Returns the earliest future date when this snapshot transitions to stale
    /// due to max-age expiry or local-midnight rollover, or `nil` if already stale.
    public func stalenessBoundaryDate(
        maxAge: TimeInterval = WidgetSnapshot.defaultMaxAge,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Date? {
        guard !isStale(maxAge: maxAge, now: now, calendar: calendar) else {
            return nil
        }
        let ageExpiry = generatedAt.addingTimeInterval(max(0, maxAge))
        let generatedDay = calendar.startOfDay(for: generatedAt)
        let nextMidnight = calendar.date(byAdding: .day, value: 1, to: generatedDay)
        let boundary = nextMidnight.map { min(ageExpiry, $0) } ?? ageExpiry
        return boundary > now ? boundary : nil
    }

    /// Sample snapshot used for Widget Gallery previews and placeholders.
    public static func placeholder(now: Date = Date()) -> WidgetSnapshot {
        let specs = [
            PlaceholderQuotaSpec(
                provider: "Z.ai",
                canonicalKey: "z.ai",
                plan: "GLM Coding Plan",
                session: 76,
                sessionOffset: 2 * 3600 + 25 * 60,
                weekly: 54,
                weeklyOffset: 3 * 86400
            ),
            PlaceholderQuotaSpec(
                provider: "Google One",
                canonicalKey: "google-one",
                plan: "AI Pro",
                session: 88,
                sessionOffset: 3 * 3600,
                weekly: 68,
                weeklyOffset: 5 * 86400
            )
        ]
        return WidgetSnapshot(
            generatedAt: now,
            tokenTotals: WidgetTokenTotals(
                todayTokens: 42_800_000,
                weekTokens: 312_400_000,
                todayInputTokens: 9_200_000,
                todayOutputTokens: 2_600_000,
                todayCacheTokens: 31_000_000
            ),
            quotas: specs.map { makePlaceholderQuota($0, now: now) },
            displaySettings: QuotaDisplaySettings(
                statusBarStyle: .rings,
                ringStyle: .rainbowSegments,
                statusBarProviderKeys: ["z.ai", "google-one"],
                hasCustomized: true
            ),
            isQuotaStale: false,
            lastSuccessfulQuotaFetch: now
        )
    }

    private struct PlaceholderQuotaSpec {
        let provider: String
        let canonicalKey: String
        let plan: String
        let session: Double
        let sessionOffset: TimeInterval
        let weekly: Double
        let weeklyOffset: TimeInterval
    }

    private static func makePlaceholderQuota(_ spec: PlaceholderQuotaSpec, now: Date) -> ProviderQuota {
        let sessionReset = now.addingTimeInterval(spec.sessionOffset)
        let weeklyReset = now.addingTimeInterval(spec.weeklyOffset)
        return ProviderQuota(
            provider: spec.provider,
            canonicalKey: spec.canonicalKey,
            plan: spec.plan,
            sessionRemainingPercent: spec.session,
            sessionResetsAt: sessionReset,
            sessionWindowDuration: QuotaWindowDuration.session,
            weeklyRemainingPercent: spec.weekly,
            weeklyResetsAt: weeklyReset,
            weeklyWindowDuration: QuotaWindowDuration.weekly,
            metrics: [
                QuotaMetricItem(
                    label: "5h",
                    remainingPercent: spec.session,
                    remainingLabel: nil,
                    resetsAt: sessionReset,
                    windowDuration: QuotaWindowDuration.session
                ),
                QuotaMetricItem(
                    label: "Weekly",
                    remainingPercent: spec.weekly,
                    remainingLabel: nil,
                    resetsAt: weeklyReset,
                    windowDuration: QuotaWindowDuration.weekly
                )
            ]
        )
    }
}

/// Deep-link routes handled by the host ZMeter app when tapped from a widget.
public enum WidgetDeepLink: Equatable, Sendable {
    case dashboard
    case refresh

    public static let scheme = "zmeter"

    public var url: URL? {
        var components = URLComponents()
        components.scheme = Self.scheme
        switch self {
        case .dashboard:
            components.host = "dashboard"
        case .refresh:
            components.host = "refresh"
        }
        return components.url
    }

    public static var dashboardURL: URL? { WidgetDeepLink.dashboard.url }
    public static var refreshURL: URL? { WidgetDeepLink.refresh.url }

    public static func parse(_ url: URL) -> WidgetDeepLink? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let host = (url.host ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let path = url.path(percentEncoded: false).trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let target = host.isEmpty ? path : host
        switch target {
        case "", "dashboard", "open":
            return .dashboard
        case "refresh", "reload":
            return .refresh
        default:
            return nil
        }
    }
}

/// Computes WidgetKit timeline entry dates and refresh policies from a `WidgetSnapshot`.
public enum WidgetTimelinePlanner {
    public static let defaultRefreshInterval: TimeInterval = 15 * 60

    public static func entryDates(
        for snapshot: WidgetSnapshot?,
        now: Date = Date(),
        maxAge: TimeInterval = WidgetSnapshot.defaultMaxAge,
        calendar: Calendar = .current
    ) -> [Date] {
        guard let boundary = snapshot?.stalenessBoundaryDate(
            maxAge: maxAge,
            now: now,
            calendar: calendar
        ) else {
            return [now]
        }
        return [now, boundary]
    }

    public static func nextRefreshDate(
        for snapshot: WidgetSnapshot?,
        now: Date = Date()
    ) -> Date {
        let defaultNext = now.addingTimeInterval(defaultRefreshInterval)
        guard let snapshot else { return defaultNext }
        let displayed = snapshot.statusBarQuotaMode.displayedQuotas
        guard let nextReset = WidgetResetFormatter.nextResetDate(in: displayed, after: now) else {
            return defaultNext
        }
        let resetRefresh = nextReset.addingTimeInterval(5)
        return min(defaultNext, max(now.addingTimeInterval(60), resetRefresh))
    }
}
