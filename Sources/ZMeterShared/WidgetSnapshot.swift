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
    public let dailyUsageHistory: [WidgetDailyUsageBar]?
    public let spendBudget: WidgetSpendBudgetSummary?
    public let currencyContext: WidgetCurrencyContext?
    public let quotaBurndown: [WidgetQuotaBurndownSeries]?

    public init(
        schemaVersion: Int = WidgetSnapshot.currentSchemaVersion,
        generatedAt: Date = Date(),
        tokenTotals: WidgetTokenTotals?,
        quotas: [ProviderQuota],
        displaySettings: QuotaDisplaySettings,
        isQuotaStale: Bool = false,
        lastSuccessfulQuotaFetch: Date? = nil,
        subscribedProviderKeys: [String] = [],
        providerTokenUsage: [String: Int] = [:],
        dailyUsageHistory: [WidgetDailyUsageBar]? = nil,
        spendBudget: WidgetSpendBudgetSummary? = nil,
        currencyContext: WidgetCurrencyContext? = nil,
        quotaBurndown: [WidgetQuotaBurndownSeries]? = nil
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
        self.dailyUsageHistory = Self.sanitizedDailyUsageHistory(dailyUsageHistory)
        self.spendBudget = spendBudget
        self.currencyContext = currencyContext
        self.quotaBurndown = Self.sanitizedQuotaBurndown(quotaBurndown)
    }

    /// Resolved currency display context falling back to USD for legacy snapshots.
    public var resolvedCurrencyDisplayContext: CurrencyDisplayContext {
        currencyContext?.displayContext ?? .usdFallback
    }

    /// Resolved `.lproj` locale code for widget rendering derived from `displaySettings.appLanguage`.
    public var resolvedLanguageCode: AppLanguageCode {
        AppLanguage.activeLanguage(preference: displaySettings.appLanguage)
    }

    /// Resolved Foundation locale identifier propagated alongside `displaySettings.appLanguage`.
    public var resolvedLocaleIdentifier: String {
        resolvedLanguageCode.defaultLocaleIdentifier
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
            hidePersonalInfo: displaySettings.hidePersonalInfo,
            paceSchedule: displaySettings.paceSchedule,
            highContrastStatusColors: displaySettings.highContrastStatusColors,
            statusColorOverrides: displaySettings.statusColorOverrides,
            isQuotaStale: isQuotaStale,
            tokenTotals: tokenTotals,
            dailyUsageHistory: dailyUsageHistory,
            spendBudget: spendBudget,
            currencyContext: currencyContext ?? .usdFallback,
            quotaBurndown: quotaBurndown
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
            let isVisibleWindow = quota.hasWindowQuota && !hiddenSet.contains(quota.accountKey)
            if isVisibleWindow, seen.insert(quota.accountKey).inserted {
                ordered.append(quota)
            }
        }
        for quota in quotas {
            let isVisibleWindow = quota.hasWindowQuota && !hiddenSet.contains(quota.accountKey)
            if isVisibleWindow, seen.insert(quota.accountKey).inserted {
                ordered.append(quota)
            }
        }

        return ordered.map { quota in
            StatusBarQuotaItem(
                quota: quota,
                style: displaySettings.resolvedStyle(forProvider: quota.accountKey)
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
        public let hidePersonalInfo: Bool
        public let paceSchedule: QuotaPaceSchedule
        public let highContrastStatusColors: Bool
        public let statusColorOverrides: StatusColorOverrides
        public let isQuotaStale: Bool
        public let tokenTotals: WidgetTokenTotals?
        public let dailyUsageHistory: [WidgetDailyUsageBar]?
        public let spendBudget: WidgetSpendBudgetSummary?
        public let currencyContext: WidgetCurrencyContext
        public let quotaBurndown: [WidgetQuotaBurndownSeries]?

        public init(
            statusBarSourceMode: StatusBarQuotaSourceMode = .pinned,
            statusBarQuotaMode: StatusBarQuotaMode,
            quotas: [ProviderQuota],
            hiddenProviderKeys: [String],
            providerStyles: [String: StatusBarProviderStyle],
            quotaOrientation: StatusBarQuotaOrientation = .remaining,
            resetTimeDisplayStyle: ResetTimeDisplayStyle = .countdown,
            appLanguage: AppLanguagePreference = .system,
            hidePersonalInfo: Bool = false,
            paceSchedule: QuotaPaceSchedule = .default,
            highContrastStatusColors: Bool = false,
            statusColorOverrides: StatusColorOverrides = .empty,
            isQuotaStale: Bool,
            tokenTotals: WidgetTokenTotals?,
            dailyUsageHistory: [WidgetDailyUsageBar]? = nil,
            spendBudget: WidgetSpendBudgetSummary? = nil,
            currencyContext: WidgetCurrencyContext = .usdFallback,
            quotaBurndown: [WidgetQuotaBurndownSeries]? = nil
        ) {
            self.statusBarSourceMode = statusBarSourceMode
            self.statusBarQuotaMode = statusBarQuotaMode
            self.quotas = quotas
            self.hiddenProviderKeys = hiddenProviderKeys
            self.providerStyles = providerStyles
            self.quotaOrientation = quotaOrientation
            self.resetTimeDisplayStyle = resetTimeDisplayStyle
            self.appLanguage = appLanguage
            self.hidePersonalInfo = hidePersonalInfo
            self.paceSchedule = paceSchedule.sanitized
            self.highContrastStatusColors = highContrastStatusColors
            self.statusColorOverrides = statusColorOverrides.sanitized
            self.isQuotaStale = isQuotaStale
            self.tokenTotals = tokenTotals
            self.dailyUsageHistory = dailyUsageHistory
            self.spendBudget = spendBudget
            self.currencyContext = currencyContext
            self.quotaBurndown = quotaBurndown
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
