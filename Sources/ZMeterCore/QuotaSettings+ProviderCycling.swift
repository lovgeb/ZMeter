import Foundation

extension QuotaDisplaySettings {
    static func decodeHotkeys(
        from container: KeyedDecodingContainer<CodingKeys>
    ) throws -> (toggle: GlobalHotkey?, cycle: GlobalHotkey?) {
        let toggle: GlobalHotkey? = if container.contains(.globalHotkey) {
            try container.decodeIfPresent(GlobalHotkey.self, forKey: .globalHotkey)?.sanitized
        } else {
            .defaultToggle
        }
        let cycle = try container.decodeIfPresent(GlobalHotkey.self, forKey: .cycleProviderHotkey)?.sanitized
        return (toggle, cycle)
    }

    func encodeHotkeys(to container: inout KeyedEncodingContainer<CodingKeys>) throws {
        try container.encode(globalHotkey?.sanitized, forKey: .globalHotkey)
        try container.encodeIfPresent(cycleProviderHotkey?.sanitized, forKey: .cycleProviderHotkey)
    }
}

public extension QuotaDisplaySettings {
    mutating func setCycleProviderHotkey(_ hotkey: GlobalHotkey?) {
        cycleProviderHotkey = hotkey?.sanitized
    }

    /// Returns the ordered account keys available for keyboard provider cycling/selection.
    /// When 2 or more tracked menu bar providers are visible, cycles among those tracked
    /// providers; when only 1 menu bar slot is shown, cycles across all visible window-quota
    /// providers so single-slot menu bar users can still switch providers.
    func cyclableProviderKeys(
        from detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) -> [String] {
        let visibleTracked = resolvedStatusBarQuotas(from: detected, context: context).map(\.accountKey)
        if visibleTracked.count >= 2 {
            return visibleTracked
        }
        let hiddenSet = Set(hiddenProviderKeys)
        var seen = Set<String>()
        var visibleWindowKeys: [String] = []
        for quota in detected where quota.hasWindowQuota && !hiddenSet.contains(quota.accountKey) {
            if seen.insert(quota.accountKey).inserted {
                visibleWindowKeys.append(quota.accountKey)
            }
        }
        return visibleWindowKeys
    }

    /// Advances (`step > 0`) or rewinds (`step < 0`) the primary tracked provider.
    /// Returns `true` when the primary provider changed, or `false` as a safe no-op.
    @discardableResult
    mutating func cyclePrimaryTrackedProvider(
        step: Int,
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) -> Bool {
        guard step != 0 else { return false }
        let visibleTracked = resolvedStatusBarQuotas(from: detected, context: context).map(\.accountKey)
        if visibleTracked.count >= 2 {
            let count = visibleTracked.count
            let normalizedShift = ((step % count) + count) % count
            guard normalizedShift != 0 else { return false }
            let rotated = Array(visibleTracked[normalizedShift...]) + Array(visibleTracked[..<normalizedShift])
            applyTrackedProviderOrder(rotated, detected: detected, context: context)
            return true
        }

        let visibleWindowKeys = cyclableProviderKeys(from: detected, context: context)
        guard visibleWindowKeys.count >= 2 else { return false }
        let currentKey = visibleTracked.first ?? visibleWindowKeys[0]
        let currentIndex = visibleWindowKeys.firstIndex(of: currentKey) ?? 0
        let count = visibleWindowKeys.count
        let targetIndex = ((currentIndex + step) % count + count) % count
        guard targetIndex != currentIndex else { return false }
        applySingleSlotSelection(visibleWindowKeys[targetIndex], detected: detected, context: context)
        return true
    }

    /// Selects the tracked provider at the 0-based `index` (`⌘1` → `0`, `⌘2` → `1`, …)
    /// as the primary menu bar provider. Returns `true` when the active provider changed.
    @discardableResult
    mutating func selectTrackedProvider(
        at index: Int,
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) -> Bool {
        guard index >= 0 else { return false }
        let visibleTracked = resolvedStatusBarQuotas(from: detected, context: context).map(\.accountKey)
        if visibleTracked.count >= 2 {
            guard visibleTracked.indices.contains(index), index != 0 else { return false }
            var reordered = visibleTracked
            let selected = reordered.remove(at: index)
            reordered.insert(selected, at: 0)
            applyTrackedProviderOrder(reordered, detected: detected, context: context)
            return true
        }

        let visibleWindowKeys = cyclableProviderKeys(from: detected, context: context)
        guard visibleWindowKeys.count >= 2, visibleWindowKeys.indices.contains(index) else {
            return false
        }
        let targetKey = visibleWindowKeys[index]
        guard visibleTracked.first != targetKey else { return false }
        applySingleSlotSelection(targetKey, detected: detected, context: context)
        return true
    }

    private mutating func applyTrackedProviderOrder(
        _ visibleOrder: [String],
        detected: [ProviderQuota],
        context: QuotaDefaultContext
    ) {
        materializeDefaultsIfNeeded(from: detected, context: context)
        statusBarSourceMode = .pinned
        let visibleSet = Set(visibleOrder)
        let trailingOffline = statusBarProviderKeys.filter { !visibleSet.contains($0) }
        statusBarProviderKeys = Array((visibleOrder + trailingOffline).prefix(Self.maxStatusBarProviders))
        let statusBarSet = Set(statusBarProviderKeys)
        todayCardProviderKeys.removeAll { statusBarSet.contains($0) }
    }

    private mutating func applySingleSlotSelection(
        _ targetKey: String,
        detected: [ProviderQuota],
        context: QuotaDefaultContext
    ) {
        materializeDefaultsIfNeeded(from: detected, context: context)
        statusBarSourceMode = .pinned
        let visibleSet = Set(resolvedStatusBarQuotas(from: detected, context: context).map(\.accountKey))
        let trailingOffline = statusBarProviderKeys.filter { !visibleSet.contains($0) && $0 != targetKey }
        statusBarProviderKeys = Array(([targetKey] + trailingOffline).prefix(Self.maxStatusBarProviders))
        todayCardProviderKeys.removeAll { $0 == targetKey }
    }
}
