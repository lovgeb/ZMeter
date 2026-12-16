import Foundation

/// Visual presentation style for the 5h/weekly quota gauges in the macOS menu bar.
enum StatusBarQuotaStyle: String, Codable, CaseIterable, Identifiable, Equatable {
    case rings
    case bars

    var id: String { rawValue }
}

/// Visual style for the inner (weekly) ring in the dual-ring status bar gauge.
enum StatusBarRingStyle: String, Codable, CaseIterable, Identifiable, Equatable {
    case rainbowSegments
    case progressiveRainbow
    case monochrome

    var id: String { rawValue }
}

/// Context used to rank default menu bar quota providers when the user
/// has not customized their selection (`hasCustomized == false`).
struct QuotaDefaultContext: Equatable {
    /// Canonical provider keys that have a configured subscription.
    let subscribedProviderKeys: Set<String>
    /// Recent period attributed token usage keyed by canonical provider key.
    let providerTokenUsage: [String: Int]

    static let empty = QuotaDefaultContext(subscribedProviderKeys: [], providerTokenUsage: [:])

    init(
        subscribedProviderKeys: Set<String> = [],
        providerTokenUsage: [String: Int] = [:]
    ) {
        self.subscribedProviderKeys = Set(
            subscribedProviderKeys
                .map { SubscriptionAttribution.canonicalKey(for: $0) }
                .filter { !$0.isEmpty }
        )
        var normalizedUsage: [String: Int] = [:]
        for (rawKey, tokens) in providerTokenUsage where tokens > 0 {
            let key = SubscriptionAttribution.canonicalKey(for: rawKey)
            guard !key.isEmpty else { continue }
            normalizedUsage[key, default: 0] += tokens
        }
        self.providerTokenUsage = normalizedUsage
    }
}

/// User-configured quota display preferences for both the macOS menu bar and
/// the Today card's supplementary quota section.
struct QuotaDisplaySettings: Codable, Equatable {
    static let maxStatusBarProviders = 3
    static let minStatusBarProviders = 1
    static let defaultActiveQuotaCount = 2

    var statusBarStyle: StatusBarQuotaStyle = .rings
    var ringStyle: StatusBarRingStyle = .rainbowSegments
    var statusBarProviderKeys: [String] = []
    var todayCardProviderKeys: [String] = []
    var hasCustomized: Bool = false

    static let `default` = QuotaDisplaySettings()

    init(
        statusBarStyle: StatusBarQuotaStyle = .rings,
        ringStyle: StatusBarRingStyle = .rainbowSegments,
        statusBarProviderKeys: [String] = [],
        todayCardProviderKeys: [String] = [],
        hasCustomized: Bool = false
    ) {
        self.statusBarStyle = statusBarStyle
        self.ringStyle = ringStyle
        self.statusBarProviderKeys = Self.sanitizeKeys(
            statusBarProviderKeys,
            limit: Self.maxStatusBarProviders
        )
        self.todayCardProviderKeys = Self.sanitizeKeys(todayCardProviderKeys, limit: nil)
        self.hasCustomized = hasCustomized
    }

    private enum CodingKeys: String, CodingKey {
        case statusBarStyle
        case ringStyle
        case statusBarProviderKeys
        case todayCardProviderKeys
        case hasCustomized
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        statusBarStyle = try container.decodeIfPresent(StatusBarQuotaStyle.self, forKey: .statusBarStyle) ?? .rings
        ringStyle = try container.decodeIfPresent(StatusBarRingStyle.self, forKey: .ringStyle) ?? .rainbowSegments
        let rawBar = try container.decodeIfPresent([String].self, forKey: .statusBarProviderKeys) ?? []
        let rawToday = try container.decodeIfPresent([String].self, forKey: .todayCardProviderKeys) ?? []
        statusBarProviderKeys = Self.sanitizeKeys(rawBar, limit: Self.maxStatusBarProviders)
        todayCardProviderKeys = Self.sanitizeKeys(rawToday, limit: nil)
        hasCustomized = try container.decodeIfPresent(Bool.self, forKey: .hasCustomized) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(statusBarStyle, forKey: .statusBarStyle)
        try container.encode(ringStyle, forKey: .ringStyle)
        try container.encode(Self.sanitizeKeys(statusBarProviderKeys, limit: Self.maxStatusBarProviders), forKey: .statusBarProviderKeys)
        try container.encode(Self.sanitizeKeys(todayCardProviderKeys, limit: nil), forKey: .todayCardProviderKeys)
        try container.encode(hasCustomized, forKey: .hasCustomized)
    }

    /// Resolves the ordered list (up to 3) of window-quota providers shown in the menu bar.
    /// When `hasCustomized == false`, prioritizes detected window-quota providers matching
    /// configured subscriptions, then highest recent period token usage, then alphabetical order.
    func resolvedStatusBarQuotas(
        from detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) -> [ProviderQuota] {
        let windowDetected = detected.filter(\.hasWindowQuota)
        var uniqueWindow: [ProviderQuota] = []
        var byKey: [String: ProviderQuota] = [:]
        for quota in windowDetected {
            if byKey[quota.canonicalKey] == nil {
                byKey[quota.canonicalKey] = quota
                uniqueWindow.append(quota)
            }
        }

        if !hasCustomized {
            let ranked = uniqueWindow.sorted { lhs, rhs in
                let lSub = context.subscribedProviderKeys.contains(lhs.canonicalKey)
                let rSub = context.subscribedProviderKeys.contains(rhs.canonicalKey)
                if lSub != rSub { return lSub }

                let lTok = context.providerTokenUsage[lhs.canonicalKey] ?? 0
                let rTok = context.providerTokenUsage[rhs.canonicalKey] ?? 0
                if lTok != rTok { return lTok > rTok }

                return lhs.canonicalKey < rhs.canonicalKey
            }

            let matchedSubscribed = ranked.filter { context.subscribedProviderKeys.contains($0.canonicalKey) }
            if !matchedSubscribed.isEmpty {
                return Array(matchedSubscribed.prefix(Self.maxStatusBarProviders))
            }

            let activeUsed = ranked.filter { (context.providerTokenUsage[$0.canonicalKey] ?? 0) > 0 }
            if !activeUsed.isEmpty {
                return Array(activeUsed.prefix(Self.defaultActiveQuotaCount))
            }

            return Array(ranked.prefix(1))
        }

        return Array(
            statusBarProviderKeys
                .compactMap { byKey[$0] }
                .prefix(Self.maxStatusBarProviders)
        )
    }

    /// Resolves supplementary quotas for the Today card: opt-in only, and strictly
    /// excludes any provider currently shown in the menu bar.
    func resolvedTodayCardQuotas(
        from detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) -> [ProviderQuota] {
        guard hasCustomized else { return [] }
        let statusBarKeys = Set(resolvedStatusBarQuotas(from: detected, context: context).map(\.canonicalKey))
        let byKey = Dictionary(
            detected.filter { !$0.metrics.isEmpty }.map { ($0.canonicalKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return todayCardProviderKeys.compactMap { key in
            guard !statusBarKeys.contains(key) else { return nil }
            return byKey[key]
        }
    }

    /// Combined active tracked quotas (menu bar + Today card) for tooltips.
    func activeTrackedQuotas(
        from detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) -> [ProviderQuota] {
        resolvedStatusBarQuotas(from: detected, context: context)
            + resolvedTodayCardQuotas(from: detected, context: context)
    }

    mutating func materializeDefaultsIfNeeded(
        from detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) {
        guard !hasCustomized else { return }
        statusBarProviderKeys = resolvedStatusBarQuotas(from: detected, context: context).map(\.canonicalKey)
        todayCardProviderKeys = []
        hasCustomized = true
    }

    mutating func setStyle(_ style: StatusBarQuotaStyle, detected: [ProviderQuota]) {
        statusBarStyle = style
    }

    mutating func setRingStyle(_ style: StatusBarRingStyle) {
        ringStyle = style
    }

    mutating func toggleStatusBarProvider(
        _ rawKey: String,
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) {
        materializeDefaultsIfNeeded(from: detected, context: context)
        let key = QuotaParser.canonicalKey(for: rawKey)
        guard !key.isEmpty else { return }

        let activeWindowKeys = Set(detected.filter(\.hasWindowQuota).map(\.canonicalKey))

        if let index = statusBarProviderKeys.firstIndex(of: key) {
            var remaining = statusBarProviderKeys
            remaining.remove(at: index)
            // Keep at least 1 active provider when any window provider is available
            let activeBefore = statusBarProviderKeys.filter { activeWindowKeys.contains($0) }.count
            let activeAfter = remaining.filter { activeWindowKeys.contains($0) }.count
            if statusBarProviderKeys.count <= Self.minStatusBarProviders {
                return
            }
            if activeBefore > 0 && activeAfter == 0 {
                return
            }
            statusBarProviderKeys = remaining
        } else {
            guard statusBarProviderKeys.count < Self.maxStatusBarProviders else { return }
            statusBarProviderKeys.append(key)
        }
    }

    mutating func moveStatusBarProvider(
        _ rawKey: String,
        offset: Int,
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) {
        materializeDefaultsIfNeeded(from: detected, context: context)
        let key = QuotaParser.canonicalKey(for: rawKey)
        guard let index = statusBarProviderKeys.firstIndex(of: key) else { return }
        let target = index + offset
        guard statusBarProviderKeys.indices.contains(target), target != index else { return }
        statusBarProviderKeys.swapAt(index, target)
    }

    mutating func toggleTodayCardProvider(
        _ rawKey: String,
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) {
        materializeDefaultsIfNeeded(from: detected, context: context)
        let key = QuotaParser.canonicalKey(for: rawKey)
        guard !key.isEmpty else { return }
        let statusBarKeys = Set(resolvedStatusBarQuotas(from: detected, context: context).map(\.canonicalKey))
        guard !statusBarKeys.contains(key) else { return }

        if let index = todayCardProviderKeys.firstIndex(of: key) {
            todayCardProviderKeys.remove(at: index)
        } else {
            todayCardProviderKeys.append(key)
        }
    }

    var sanitized: QuotaDisplaySettings {
        QuotaDisplaySettings(
            statusBarStyle: statusBarStyle,
            ringStyle: ringStyle,
            statusBarProviderKeys: statusBarProviderKeys,
            todayCardProviderKeys: todayCardProviderKeys,
            hasCustomized: hasCustomized
        )
    }

    private static func sanitizeKeys(_ raw: [String], limit: Int?) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            let key = QuotaParser.canonicalKey(for: item)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            result.append(key)
            if let limit, result.count >= limit { break }
        }
        return result
    }
}

enum QuotaDisplayPersistence {
    static let defaultsKey = "quotaDisplaySettings.v1"

    static func load(from defaults: UserDefaults = .standard) -> QuotaDisplaySettings {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(QuotaDisplaySettings.self, from: data) else {
            return .default
        }
        return decoded.sanitized
    }

    static func save(_ settings: QuotaDisplaySettings, to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(settings.sanitized) else { return }
        defaults.set(data, forKey: defaultsKey)
    }
}
