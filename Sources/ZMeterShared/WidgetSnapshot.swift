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

    public func statusBarQuotaMode(now: Date) -> StatusBarQuotaMode {
        StatusBarQuotaMode.resolve(
            from: quotas,
            settings: displaySettings,
            context: quotaDefaultContext,
            now: now
        )
    }

    public var statusBarQuotaMode: StatusBarQuotaMode {
        statusBarQuotaMode(now: Date())
    }

    public var renderFingerprint: RenderFingerprint {
        let resolvedMode = statusBarQuotaMode(now: generatedAt)
        let normalizedMode = StatusBarQuotaMode(
            items: resolvedMode.items,
            placeholderStyle: resolvedMode.placeholderStyle,
            quotaOrientation: resolvedMode.quotaOrientation,
            paceSchedule: resolvedMode.paceSchedule,
            limitingSelection: nil
        )
        return RenderFingerprint(
            statusBarSourceMode: displaySettings.statusBarSourceMode,
            statusBarQuotaMode: normalizedMode,
            quotas: quotas,
            hiddenProviderKeys: displaySettings.hiddenProviderKeys,
            providerStyles: displaySettings.providerStyles,
            quotaOrientation: displaySettings.quotaOrientation,
            resetTimeDisplayStyle: displaySettings.resetTimeDisplayStyle,
            appLanguage: displaySettings.appLanguage,
            paceSchedule: displaySettings.paceSchedule,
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
    /// Hidden and absent pinned providers return an empty list rather than silently
    /// substituting unrelated providers; use `resolveProvider(forProviderKey:uncapped:)` to
    /// distinguish Follow Menu Bar from hidden or absent pinned states.
    public func resolvedQuotaItems(
        forProviderKey rawKey: String?,
        uncapped: Bool = false
    ) -> [StatusBarQuotaItem] {
        resolveProvider(forProviderKey: rawKey, uncapped: uncapped).items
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

public extension WidgetSnapshot {
    /// Equatable fingerprint covering all fields read and rendered by ZMeterWidget
    /// across small, medium, large, and provider-pinned configurations.
    struct RenderFingerprint: Equatable, Sendable {
        public let statusBarSourceMode: StatusBarQuotaSourceMode
        public let statusBarQuotaMode: StatusBarQuotaMode
        public let quotas: [ProviderQuota]
        public let hiddenProviderKeys: [String]
        public let providerStyles: [String: StatusBarProviderStyle]
        public let quotaOrientation: StatusBarQuotaOrientation
        public let resetTimeDisplayStyle: ResetTimeDisplayStyle
        public let appLanguage: AppLanguagePreference
        public let paceSchedule: QuotaPaceSchedule
        public let isQuotaStale: Bool
        public let tokenTotals: WidgetTokenTotals?

        public init(
            statusBarSourceMode: StatusBarQuotaSourceMode = .pinned,
            statusBarQuotaMode: StatusBarQuotaMode,
            quotas: [ProviderQuota],
            hiddenProviderKeys: [String],
            providerStyles: [String: StatusBarProviderStyle],
            quotaOrientation: StatusBarQuotaOrientation = .remaining,
            resetTimeDisplayStyle: ResetTimeDisplayStyle = .countdown,
            appLanguage: AppLanguagePreference = .system,
            paceSchedule: QuotaPaceSchedule = .default,
            isQuotaStale: Bool,
            tokenTotals: WidgetTokenTotals?
        ) {
            self.statusBarSourceMode = statusBarSourceMode
            self.statusBarQuotaMode = statusBarQuotaMode
            self.quotas = quotas
            self.hiddenProviderKeys = hiddenProviderKeys
            self.providerStyles = providerStyles
            self.quotaOrientation = quotaOrientation
            self.resetTimeDisplayStyle = resetTimeDisplayStyle
            self.appLanguage = appLanguage
            self.paceSchedule = paceSchedule.sanitized
            self.isQuotaStale = isQuotaStale
            self.tokenTotals = tokenTotals
        }
    }
}

/// Reason why a widget's pinned provider is currently unavailable for display.
public enum WidgetPinnedUnavailableReason: Equatable, Sendable {
    case hidden
    case absent
}

/// Explicit resolution state for a widget's configured provider selection.
public enum WidgetProviderResolution: Equatable, Sendable {
    /// No provider is pinned ("Follow Menu Bar").
    case followMenuBar([StatusBarQuotaItem])
    /// Pinned provider resolved to an active window-quota item.
    case pinned(StatusBarQuotaItem)
    /// Pinned provider is hidden in ZMeter display settings.
    case pinnedHidden(canonicalKey: String, displayName: String)
    /// Pinned provider is absent from the latest snapshot or lacks window quota metrics.
    case pinnedAbsent(canonicalKey: String, displayName: String)

    public var items: [StatusBarQuotaItem] {
        switch self {
        case let .followMenuBar(items):
            items
        case let .pinned(item):
            [item]
        case .pinnedHidden, .pinnedAbsent:
            []
        }
    }

    public var isPinnedUnavailable: Bool {
        switch self {
        case .pinnedHidden, .pinnedAbsent:
            true
        case .followMenuBar, .pinned:
            false
        }
    }

    public var unavailableProviderName: String? {
        switch self {
        case let .pinnedHidden(_, displayName), let .pinnedAbsent(_, displayName):
            displayName
        case .followMenuBar, .pinned:
            nil
        }
    }

    public var unavailableReason: WidgetPinnedUnavailableReason? {
        switch self {
        case .pinnedHidden:
            .hidden
        case .pinnedAbsent:
            .absent
        case .followMenuBar, .pinned:
            nil
        }
    }
}
