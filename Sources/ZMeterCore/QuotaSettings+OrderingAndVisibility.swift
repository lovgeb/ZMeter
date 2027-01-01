import Foundation

extension QuotaDisplaySettings {
    func encodeHiddenMetricsAndRuntime(to container: inout KeyedEncodingContainer<CodingKeys>) throws {
        let sanitizedHiddenMetrics = Self.sanitizeHiddenMetricLabels(hiddenMetricLabels)
        if !sanitizedHiddenMetrics.isEmpty {
            try container.encode(sanitizedHiddenMetrics, forKey: .hiddenMetricLabels)
        }
        let sanitizedLocalRuntimes = localRuntimeSettings.sanitized
        if sanitizedLocalRuntimes != .default {
            try container.encode(sanitizedLocalRuntimes, forKey: .localRuntimeSettings)
        }
        let sanitizedCustomEnvVars = Self.sanitizeCustomProviderEnvVars(
            customProviderEnvVars,
            customProviders: customProviders
        )
        if !sanitizedCustomEnvVars.isEmpty {
            try container.encode(sanitizedCustomEnvVars, forKey: .customProviderEnvVars)
        }
    }
}

public extension QuotaDisplaySettings {
    /// Returns the provider's metrics after filtering out any metric rows hidden by the user.
    func visibleMetrics(for quota: ProviderQuota) -> [QuotaMetricItem] {
        Self.visibleMetrics(for: quota, hiddenMetricLabels: hiddenMetricLabels)
    }

    /// Static helper for filtering a provider's metrics against a `hiddenMetricLabels` map.
    static func visibleMetrics(
        for quota: ProviderQuota,
        hiddenMetricLabels: [String: [String]]
    ) -> [QuotaMetricItem] {
        guard !hiddenMetricLabels.isEmpty else { return quota.metrics }
        let key = QuotaParser.accountKey(for: quota.accountKey)
        guard !key.isEmpty, let hidden = hiddenMetricLabels[key], !hidden.isEmpty else {
            return quota.metrics
        }
        let hiddenSet = Set(hidden.map { normalizeMetricLabel($0).lowercased() })
        return quota.metrics.filter { metric in
            let normalized = normalizeMetricLabel(metric.label).lowercased()
            return !hiddenSet.contains(normalized)
        }
    }

    /// Returns whether a specific metric label is hidden for the given provider account key.
    func isMetricHidden(_ rawLabel: String, forProvider rawKey: String) -> Bool {
        let key = QuotaParser.accountKey(for: rawKey)
        let normalized = Self.normalizeMetricLabel(rawLabel).lowercased()
        guard !key.isEmpty, !normalized.isEmpty, let hidden = hiddenMetricLabels[key] else {
            return false
        }
        return hidden.contains { Self.normalizeMetricLabel($0).lowercased() == normalized }
    }

    /// Returns the number of hidden metric rows configured for the given provider account key.
    func hiddenMetricCount(forProvider rawKey: String) -> Int {
        let key = QuotaParser.accountKey(for: rawKey)
        guard !key.isEmpty else { return 0 }
        return hiddenMetricLabels[key]?.count ?? 0
    }

    /// Hides or shows an individual quota metric row for a provider without changing
    /// background polling, alerts, or whole-provider visibility.
    mutating func setMetricHidden(
        _ hidden: Bool,
        label rawLabel: String,
        forProvider rawKey: String
    ) {
        let key = QuotaParser.accountKey(for: rawKey)
        let trimmed = Self.normalizeMetricLabel(rawLabel)
        guard !key.isEmpty, !trimmed.isEmpty else { return }
        let folded = trimmed.lowercased()
        var labels = hiddenMetricLabels[key] ?? []
        if hidden {
            if !labels.contains(where: { Self.normalizeMetricLabel($0).lowercased() == folded }) {
                labels.append(trimmed)
            }
            hiddenMetricLabels[key] = labels
        } else {
            labels.removeAll { Self.normalizeMetricLabel($0).lowercased() == folded }
            if labels.isEmpty {
                hiddenMetricLabels.removeValue(forKey: key)
            } else {
                hiddenMetricLabels[key] = labels
            }
        }
    }

    /// Restores all metric rows to visible for the given provider account key.
    mutating func restoreVisibleMetrics(forProvider rawKey: String) {
        let key = QuotaParser.accountKey(for: rawKey)
        guard !key.isEmpty else { return }
        hiddenMetricLabels.removeValue(forKey: key)
    }

    /// Moves a pinned menu bar provider to an arbitrary index within `statusBarProviderKeys`.
    mutating func moveStatusBarProvider(
        _ rawKey: String,
        toIndex destinationIndex: Int,
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) {
        materializeDefaultsIfNeeded(from: detected, context: context)
        let key = QuotaParser.accountKey(for: rawKey)
        guard let sourceIndex = statusBarProviderKeys.firstIndex(of: key),
              statusBarProviderKeys.indices.contains(destinationIndex),
              sourceIndex != destinationIndex else { return }
        let moved = statusBarProviderKeys.remove(at: sourceIndex)
        statusBarProviderKeys.insert(moved, at: destinationIndex)
    }

    /// Moves a pinned menu bar provider to the position currently occupied by `targetRawKey`.
    mutating func moveStatusBarProvider(
        _ rawKey: String,
        toPositionOf targetRawKey: String,
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) {
        materializeDefaultsIfNeeded(from: detected, context: context)
        let targetKey = QuotaParser.accountKey(for: targetRawKey)
        guard let targetIndex = statusBarProviderKeys.firstIndex(of: targetKey) else { return }
        moveStatusBarProvider(rawKey, toIndex: targetIndex, detected: detected, context: context)
    }

    /// Moves an opted-in Today card provider by a relative offset within `todayCardProviderKeys`.
    mutating func moveTodayCardProvider(
        _ rawKey: String,
        offset: Int,
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) {
        materializeDefaultsIfNeeded(from: detected, context: context)
        let key = QuotaParser.accountKey(for: rawKey)
        guard let sourceIndex = todayCardProviderKeys.firstIndex(of: key) else { return }
        let targetIndex = sourceIndex + offset
        guard todayCardProviderKeys.indices.contains(targetIndex), targetIndex != sourceIndex else { return }
        moveTodayCardProvider(rawKey, toIndex: targetIndex, detected: detected, context: context)
    }

    /// Moves an opted-in Today card provider to an arbitrary index within `todayCardProviderKeys`.
    mutating func moveTodayCardProvider(
        _ rawKey: String,
        toIndex destinationIndex: Int,
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) {
        materializeDefaultsIfNeeded(from: detected, context: context)
        let key = QuotaParser.accountKey(for: rawKey)
        guard let sourceIndex = todayCardProviderKeys.firstIndex(of: key),
              todayCardProviderKeys.indices.contains(destinationIndex),
              sourceIndex != destinationIndex else { return }
        let moved = todayCardProviderKeys.remove(at: sourceIndex)
        todayCardProviderKeys.insert(moved, at: destinationIndex)
    }

    /// Moves an opted-in Today card provider to the position currently occupied by `targetRawKey`.
    mutating func moveTodayCardProvider(
        _ rawKey: String,
        toPositionOf targetRawKey: String,
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) {
        materializeDefaultsIfNeeded(from: detected, context: context)
        let targetKey = QuotaParser.accountKey(for: targetRawKey)
        guard let targetIndex = todayCardProviderKeys.firstIndex(of: targetKey) else { return }
        moveTodayCardProvider(rawKey, toIndex: targetIndex, detected: detected, context: context)
    }

    /// Restores default ordering for both pinned menu bar providers and opted-in Today card
    /// providers without altering styles, hidden providers, or hidden metric rows.
    mutating func restoreDefaultProviderOrder(
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) {
        guard hasCustomized else { return }
        statusBarProviderKeys = Self.defaultOrderedKeys(
            statusBarProviderKeys,
            detected: detected,
            context: context
        )
        todayCardProviderKeys = Self.defaultOrderedKeys(
            todayCardProviderKeys,
            detected: detected,
            context: context
        )
    }

    /// Returns true if pinned menu bar providers are currently in a non-default order.
    func isStatusBarOrderCustomized(
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) -> Bool {
        guard hasCustomized, statusBarProviderKeys.count > 1 else { return false }
        let defaultOrder = Self.defaultOrderedKeys(
            statusBarProviderKeys,
            detected: detected,
            context: context
        )
        return statusBarProviderKeys != defaultOrder
    }

    /// Returns true if opted-in Today card providers are currently in a non-default order.
    func isTodayCardOrderCustomized(
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) -> Bool {
        guard hasCustomized, todayCardProviderKeys.count > 1 else { return false }
        let defaultOrder = Self.defaultOrderedKeys(
            todayCardProviderKeys,
            detected: detected,
            context: context
        )
        return todayCardProviderKeys != defaultOrder
    }

    /// Returns true if either menu bar or Today card provider ordering differs from default order.
    func isProviderOrderCustomized(
        detected: [ProviderQuota],
        context: QuotaDefaultContext = .empty
    ) -> Bool {
        isStatusBarOrderCustomized(detected: detected, context: context)
            || isTodayCardOrderCustomized(detected: detected, context: context)
    }

    static func sanitizeHiddenMetricLabels(_ raw: [String: [String]]) -> [String: [String]] {
        var result: [String: [String]] = [:]
        let orderedKeys = raw.keys.sorted { lhs, rhs in
            let lhsCanonical = QuotaParser.accountKey(for: lhs) == lhs
            let rhsCanonical = QuotaParser.accountKey(for: rhs) == rhs
            if lhsCanonical != rhsCanonical {
                return lhsCanonical
            }
            return lhs < rhs
        }
        for rawKey in orderedKeys {
            let key = QuotaParser.accountKey(for: rawKey)
            guard !key.isEmpty, let rawLabels = raw[rawKey] else { continue }
            var merged = result[key] ?? []
            var seen = Set(merged.map { normalizeMetricLabel($0).lowercased() })
            for rawLabel in rawLabels {
                let trimmed = normalizeMetricLabel(rawLabel)
                guard !trimmed.isEmpty else { continue }
                let folded = trimmed.lowercased()
                if seen.insert(folded).inserted {
                    merged.append(trimmed)
                }
            }
            if !merged.isEmpty {
                result[key] = merged
            }
        }
        return result
    }

    static func normalizeMetricLabel(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func defaultOrderedKeys(
        _ keys: [String],
        detected: [ProviderQuota],
        context: QuotaDefaultContext
    ) -> [String] {
        guard keys.count > 1 else { return keys }
        let byKey = Dictionary(
            detected.map { ($0.accountKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let matched = keys.compactMap { byKey[$0] }
        let rankedMatched = rankWindowQuotas(matched, context: context).map(\.accountKey)
        let rankedSet = Set(rankedMatched)
        let unmatched = keys.filter { !rankedSet.contains($0) }.sorted()
        return rankedMatched + unmatched
    }
}
