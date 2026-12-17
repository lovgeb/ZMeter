import Foundation

public extension QuotaDisplaySettings {
    var defaultProviderStyle: StatusBarProviderStyle {
        StatusBarProviderStyle(quotaStyle: statusBarStyle, ringStyle: ringStyle)
    }

    func customStyle(forProvider rawKey: String) -> StatusBarProviderStyle? {
        let key = QuotaProviderKey.canonicalKey(for: rawKey)
        guard !key.isEmpty else { return nil }
        return providerStyles[key]
    }

    func resolvedStyle(forProvider rawKey: String) -> StatusBarProviderStyle {
        customStyle(forProvider: rawKey) ?? defaultProviderStyle
    }

    func hasCustomStyles(for keys: [String]) -> Bool {
        keys.contains { customStyle(forProvider: $0) != nil }
    }

    /// Resolves the ordered list (up to 3) of window-quota providers shown in the menu bar and widgets.
    func resolvedStatusBarQuotas(
        from detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) -> [ProviderQuota] {
        let windowDetected = detected.filter(\.hasWindowQuota)
        var uniqueWindow: [ProviderQuota] = []
        var byKey: [String: ProviderQuota] = [:]
        for quota in windowDetected where byKey[quota.canonicalKey] == nil {
            byKey[quota.canonicalKey] = quota
            uniqueWindow.append(quota)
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

    mutating func setStyle(_ style: StatusBarQuotaStyle) {
        statusBarStyle = style
    }

    mutating func setRingStyle(_ style: StatusBarRingStyle) {
        ringStyle = style
    }

    mutating func setProviderStyle(_ style: StatusBarProviderStyle?, forProvider rawKey: String) {
        let key = QuotaProviderKey.canonicalKey(for: rawKey)
        guard !key.isEmpty else { return }
        if let style {
            providerStyles[key] = style
        } else {
            providerStyles.removeValue(forKey: key)
        }
    }

    mutating func clearProviderStyles() {
        providerStyles.removeAll()
    }

    mutating func toggleStatusBarProvider(
        _ rawKey: String,
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) {
        materializeDefaultsIfNeeded(from: detected, context: context)
        let key = QuotaProviderKey.canonicalKey(for: rawKey)
        guard !key.isEmpty else { return }

        let activeWindowKeys = Set(detected.filter(\.hasWindowQuota).map(\.canonicalKey))

        if let index = statusBarProviderKeys.firstIndex(of: key) {
            var remaining = statusBarProviderKeys
            remaining.remove(at: index)
            let activeBefore = statusBarProviderKeys.filter { activeWindowKeys.contains($0) }.count
            let activeAfter = remaining.filter { activeWindowKeys.contains($0) }.count
            if statusBarProviderKeys.count <= Self.minStatusBarProviders {
                return
            }
            if activeBefore > 0, activeAfter == 0 {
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
        let key = QuotaProviderKey.canonicalKey(for: rawKey)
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
        let key = QuotaProviderKey.canonicalKey(for: rawKey)
        guard !key.isEmpty else { return }
        let statusBarKeys = Set(resolvedStatusBarQuotas(from: detected, context: context).map(\.canonicalKey))
        guard !statusBarKeys.contains(key) else { return }

        if let index = todayCardProviderKeys.firstIndex(of: key) {
            todayCardProviderKeys.remove(at: index)
        } else {
            todayCardProviderKeys.append(key)
        }
    }

    mutating func setAlertsEnabled(_ enabled: Bool) {
        alertsEnabled = enabled
    }

    mutating func setLowThresholdPercent(_ percent: Int) {
        lowThresholdPercent = Self.sanitizeThreshold(percent)
    }

    mutating func setNotifyOnReset(_ enabled: Bool) {
        notifyOnReset = enabled
    }
}

public enum QuotaDisplayPersistence {
    public static let defaultsKey = "quotaDisplaySettings.v1"

    public static func load(from defaults: UserDefaults = .standard) -> QuotaDisplaySettings {
        guard let data = defaults.data(forKey: defaultsKey), let decoded = try? JSONDecoder().decode(
            QuotaDisplaySettings.self,
            from: data
        ) else { return .default }
        return decoded.sanitized
    }

    public static func save(_ settings: QuotaDisplaySettings, to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(settings.sanitized) else { return }
        defaults.set(data, forKey: defaultsKey)
    }
}
