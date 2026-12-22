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

    /// Equatable fingerprint covering all fields read and rendered by ZMeterWidget
    /// across small, medium, large, and provider-pinned configurations.
    public struct RenderFingerprint: Equatable, Sendable {
        public let statusBarQuotaMode: StatusBarQuotaMode
        public let quotas: [ProviderQuota]
        public let hiddenProviderKeys: [String]
        public let providerStyles: [String: StatusBarProviderStyle]
        public let quotaOrientation: StatusBarQuotaOrientation
        public let isQuotaStale: Bool
        public let tokenTotals: WidgetTokenTotals?

        public init(
            statusBarQuotaMode: StatusBarQuotaMode,
            quotas: [ProviderQuota],
            hiddenProviderKeys: [String],
            providerStyles: [String: StatusBarProviderStyle],
            quotaOrientation: StatusBarQuotaOrientation = .remaining,
            isQuotaStale: Bool,
            tokenTotals: WidgetTokenTotals?
        ) {
            self.statusBarQuotaMode = statusBarQuotaMode
            self.quotas = quotas
            self.hiddenProviderKeys = hiddenProviderKeys
            self.providerStyles = providerStyles
            self.quotaOrientation = quotaOrientation
            self.isQuotaStale = isQuotaStale
            self.tokenTotals = tokenTotals
        }
    }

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

    public var renderFingerprint: RenderFingerprint {
        RenderFingerprint(
            statusBarQuotaMode: statusBarQuotaMode,
            quotas: quotas,
            hiddenProviderKeys: displaySettings.hiddenProviderKeys,
            providerStyles: displaySettings.providerStyles,
            quotaOrientation: displaySettings.quotaOrientation,
            isQuotaStale: isQuotaStale,
            tokenTotals: tokenTotals
        )
    }

    /// Maximum number of provider rows displayed in `.systemLarge` before collapsing into `+N more`.
    public static let maxLargeWidgetProviders = 6

    /// Returns all unique non-hidden provider quotas with window metrics as styled items
    /// without applying `QuotaDisplaySettings.maxStatusBarProviders`, ordering menu bar selections first.
    public var allQuotaItems: [StatusBarQuotaItem] {
        let hiddenSet = Set(displaySettings.hiddenProviderKeys)
        var ordered: [ProviderQuota] = []
        var seen: Set<String> = []

        for quota in statusBarQuotaMode.displayedQuotas {
            let isVisibleWindow = quota.hasWindowQuota && !hiddenSet.contains(quota.canonicalKey)
            if isVisibleWindow, seen.insert(quota.canonicalKey).inserted {
                ordered.append(quota)
            }
        }
        for quota in quotas {
            let isVisibleWindow = quota.hasWindowQuota && !hiddenSet.contains(quota.canonicalKey)
            if isVisibleWindow, seen.insert(quota.canonicalKey).inserted {
                ordered.append(quota)
            }
        }

        return ordered.map { quota in
            StatusBarQuotaItem(
                quota: quota,
                style: displaySettings.resolvedStyle(forProvider: quota.canonicalKey)
            )
        }
    }

    /// Resolves widget quota items for either a pinned canonical provider key or
    /// the default menu bar selection ("Follow Menu Bar"). When `uncapped` is `true`,
    /// Follow Menu Bar returns `allQuotaItems` beyond `QuotaDisplaySettings.maxStatusBarProviders`.
    /// Hidden and non-window providers are excluded, falling back cleanly to the default selection.
    public func resolvedQuotaItems(
        forProviderKey rawKey: String?,
        uncapped: Bool = false
    ) -> [StatusBarQuotaItem] {
        if let rawKey {
            let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let normalized = QuotaParser.canonicalKey(for: trimmed)
                let lookupKey = normalized.isEmpty ? trimmed.lowercased() : normalized
                if let matched = allQuotaItems.first(where: { $0.quota.canonicalKey == lookupKey }) {
                    return [matched]
                }
            }
        }
        return uncapped ? allQuotaItems : statusBarQuotaMode.items
    }

    public func resolvedQuotas(
        forProviderKey rawKey: String?,
        uncapped: Bool = false
    ) -> [ProviderQuota] {
        resolvedQuotaItems(forProviderKey: rawKey, uncapped: uncapped).map(\.quota)
    }

    public func primaryQuotaItem(forProviderKey rawKey: String?) -> StatusBarQuotaItem? {
        resolvedQuotaItems(forProviderKey: rawKey, uncapped: false).first
    }

    /// Returns the bounded visible rows and overflow count for `.systemLarge` widgets.
    public func largeWidgetDisplaySlice(
        forProviderKey rawKey: String?,
        maxVisible: Int = WidgetSnapshot.maxLargeWidgetProviders
    ) -> WidgetLargeDisplaySlice {
        let allResolved = resolvedQuotaItems(forProviderKey: rawKey, uncapped: true)
        let limit = max(1, maxVisible)
        let visible = Array(allResolved.prefix(limit))
        return WidgetLargeDisplaySlice(
            items: visible,
            overflowCount: max(0, allResolved.count - visible.count)
        )
    }

    /// Sample snapshot used for Widget Gallery previews and placeholders.
    public static func placeholder(now: Date = Date()) -> WidgetSnapshot {
        WidgetSnapshot(
            generatedAt: now,
            tokenTotals: WidgetTokenTotals(
                todayTokens: 42_800_000,
                weekTokens: 312_400_000,
                todayInputTokens: 9_200_000,
                todayOutputTokens: 2_600_000,
                todayCacheTokens: 31_000_000
            ),
            quotas: placeholderSpecs.map { makePlaceholderQuota($0, now: now) },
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

    private static let placeholderSpecs: [PlaceholderQuotaSpec] = [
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
        ),
        PlaceholderQuotaSpec(
            provider: "Claude",
            canonicalKey: "claude",
            plan: "Max",
            session: 82,
            sessionOffset: 3 * 3600 + 15 * 60,
            weekly: 61,
            weeklyOffset: 4 * 86400
        ),
        PlaceholderQuotaSpec(
            provider: "Codex",
            canonicalKey: "codex",
            plan: "Pro",
            session: 45,
            sessionOffset: 4 * 3600,
            weekly: 39,
            weeklyOffset: 6 * 86400
        )
    ]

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

/// Deep-link routes handled by the host ZMeter app from widgets and external automation.
public enum WidgetDeepLink: Equatable, Sendable {
    case dashboard
    case refresh(silent: Bool = true)
    case settings
    case subscriptions(year: Int? = nil)

    public static let scheme = "zmeter"
    public static let validSubscriptionYearRange = 2000 ... 2100

    public var url: URL? {
        var components = URLComponents()
        components.scheme = Self.scheme
        switch self {
        case .dashboard:
            components.host = "dashboard"
        case let .refresh(silent):
            components.host = "refresh"
            if !silent {
                components.queryItems = [URLQueryItem(name: "silent", value: "0")]
            }
        case .settings:
            components.host = "settings"
        case let .subscriptions(year):
            components.host = "subscriptions"
            if let year, Self.validSubscriptionYearRange.contains(year) {
                components.queryItems = [URLQueryItem(name: "year", value: String(year))]
            }
        }
        return components.url
    }

    public static var dashboardURL: URL? { WidgetDeepLink.dashboard.url }
    public static var refreshURL: URL? { WidgetDeepLink.refresh().url }
    public static var silentRefreshURL: URL? { URL(string: "\(scheme)://refresh?silent=1") }
    public static var settingsURL: URL? { WidgetDeepLink.settings.url }

    public static func subscriptionsURL(year: Int? = nil) -> URL? {
        WidgetDeepLink.subscriptions(year: year).url
    }

    public static func parse(_ url: URL) -> WidgetDeepLink? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let host = (url.host ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let path = url.path(percentEncoded: false).trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let target = host.isEmpty ? path : host
        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []

        switch target {
        case "", "dashboard", "open":
            return .dashboard
        case "refresh", "reload":
            return .refresh(silent: parseSilentFlag(from: queryItems))
        case "settings", "preferences":
            return .settings
        case "subscriptions", "ledger":
            return .subscriptions(year: parseSubscriptionYear(from: queryItems))
        default:
            return nil
        }
    }

    private static func parseSilentFlag(from queryItems: [URLQueryItem]) -> Bool {
        for item in queryItems {
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard name == "silent" || name == "background" else { continue }
            guard let rawValue = item.value else { return true }
            let normalized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalized == "0" || normalized == "false" || normalized == "no" || normalized == "off" {
                return false
            }
            if normalized == "1" || normalized == "true" || normalized == "yes" || normalized == "on" {
                return true
            }
        }
        return true
    }

    private static func parseSubscriptionYear(from queryItems: [URLQueryItem]) -> Int? {
        let item = queryItems.first { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "year" }
        let trimmed = item?.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let year = Int(trimmed), validSubscriptionYearRange.contains(year) else { return nil }
        return year
    }
}
