import Foundation
import ZMeterCore

@MainActor
extension Store {
    func maybePollProviderStatusOnAddition(for rawKey: String) {
        let normalized = ProviderCatalog.normalizeProviderKey(rawKey)
        guard let endpoint = ProviderStatusEndpoint.endpoint(for: normalized) else { return }
        maybeFetchProviderStatuses(for: [endpoint.providerKey], force: true)
    }

    func syncProviderStatusesForDetectedInventory() {
        pruneUnpolledProviderStatuses()
        guard quotaSettings.providerStatusChecksEnabled else { return }
        let missingKeys = detectedCatalogProviderKeys().compactMap { rawKey -> String? in
            let normalized = ProviderCatalog.normalizeProviderKey(rawKey)
            guard let endpoint = ProviderStatusEndpoint.endpoint(for: normalized),
                  providerStatuses[endpoint.providerKey] == nil else { return nil }
            return endpoint.providerKey
        }
        if !missingKeys.isEmpty {
            maybeFetchProviderStatuses(for: missingKeys, force: true)
        }
    }

    func pruneUnpolledProviderStatuses() {
        let polled = Set(polledProviderStatusKeys)
        let filteredStatuses = providerStatuses.filter { polled.contains($0.key) }
        let filteredFailures = providerStatusFailureCounts.filter { polled.contains($0.key) }
        let filteredLastFailed = providerStatusLastFailedKeys.intersection(polled)
        let changed = filteredStatuses != providerStatuses
            || filteredFailures != providerStatusFailureCounts
            || filteredLastFailed != providerStatusLastFailedKeys
        if filteredStatuses != providerStatuses {
            providerStatuses = filteredStatuses
        }
        if filteredFailures != providerStatusFailureCounts {
            providerStatusFailureCounts = filteredFailures
        }
        if filteredLastFailed != providerStatusLastFailedKeys {
            providerStatusLastFailedKeys = filteredLastFailed
        }
        if changed {
            onUpdate?()
        }
    }

    /// Polls upstream provider status feeds on an independent TTL without blocking
    /// or modifying local quota health.
    func maybeFetchProviderStatuses(force: Bool = false) {
        maybeFetchProviderStatuses(for: nil, force: force)
    }

    func maybeFetchProviderStatuses(for targetKeys: [String]?, force: Bool) {
        guard quotaSettings.providerStatusChecksEnabled else {
            _ = clearProviderStatusState()
            return
        }
        let allPolled = polledProviderStatusKeys
        guard !allPolled.isEmpty else {
            _ = clearProviderStatusState()
            return
        }
        let keys = resolvedPollKeys(targetKeys: targetKeys, allPolled: allPolled)
        guard !keys.isEmpty else { return }

        if providerStatusInflight {
            if force {
                if targetKeys == nil {
                    pendingProviderStatusForceAll = true
                    pendingProviderStatusKeys.removeAll()
                } else if !pendingProviderStatusForceAll {
                    pendingProviderStatusKeys.formUnion(keys)
                }
            }
            return
        }
        if !force, let last = lastProviderStatusFetch, now().timeIntervalSince(last) < providerStatusTTL {
            return
        }

        providerStatusInflight = true
        onUpdate?()
        let statusService = providerStatusService
        providerStatusTask?.cancel()
        providerStatusTask = Task { [weak self] in
            let fetched = await statusService.pollStatuses(for: keys)
            guard !Task.isCancelled else { return }
            self?.finishProviderStatusPoll(fetched, polledKeys: keys)
        }
    }

    private func resolvedPollKeys(targetKeys: [String]?, allPolled: [String]) -> [String] {
        guard let targetKeys else { return allPolled }
        let allowed = Set(allPolled)
        let requested = Set(targetKeys.compactMap { rawKey -> String? in
            let normalized = ProviderCatalog.normalizeProviderKey(rawKey)
            return ProviderStatusEndpoint.endpoint(for: normalized)?.providerKey
        })
        return requested.intersection(allowed).sorted()
    }

    private func finishProviderStatusPoll(
        _ fetched: [String: ProviderServiceStatus],
        polledKeys: [String]
    ) {
        providerStatusInflight = false
        providerStatusTask = nil
        guard quotaSettings.providerStatusChecksEnabled else {
            pendingProviderStatusKeys.removeAll()
            pendingProviderStatusForceAll = false
            _ = clearProviderStatusState()
            onUpdate?()
            return
        }
        let polled = Set(polledProviderStatusKeys)
        if Set(polledKeys).isSuperset(of: polled) {
            lastProviderStatusFetch = now()
        }
        let expired = updateFailureCounts(fetched: fetched, polledKeys: polledKeys, allowedKeys: polled)
        _ = applyProviderStatuses(fetched, expiredKeys: expired)
        onUpdate?()
        dispatchPendingProviderStatusPollIfNeeded()
    }

    private func updateFailureCounts(
        fetched: [String: ProviderServiceStatus],
        polledKeys: [String],
        allowedKeys: Set<String>
    ) -> Set<String> {
        var nextCounts = providerStatusFailureCounts.filter { allowedKeys.contains($0.key) }
        var nextLastFailed = providerStatusLastFailedKeys.intersection(allowedKeys)
        var expired = Set<String>()
        for key in polledKeys where allowedKeys.contains(key) {
            if fetched[key] != nil {
                nextCounts.removeValue(forKey: key)
                nextLastFailed.remove(key)
            } else {
                let count = (nextCounts[key] ?? 0) + 1
                nextCounts[key] = count
                nextLastFailed.insert(key)
                if count >= Self.providerStatusMaxConsecutiveFailures {
                    expired.insert(key)
                }
            }
        }
        if nextCounts != providerStatusFailureCounts {
            providerStatusFailureCounts = nextCounts
        }
        if nextLastFailed != providerStatusLastFailedKeys {
            providerStatusLastFailedKeys = nextLastFailed
        }
        return expired
    }

    private func dispatchPendingProviderStatusPollIfNeeded() {
        if pendingProviderStatusForceAll {
            pendingProviderStatusForceAll = false
            pendingProviderStatusKeys.removeAll()
            maybeFetchProviderStatuses(for: nil, force: true)
        } else if !pendingProviderStatusKeys.isEmpty {
            let nextKeys = pendingProviderStatusKeys.sorted()
            pendingProviderStatusKeys.removeAll()
            maybeFetchProviderStatuses(for: nextKeys, force: true)
        }
    }

    /// Applies upstream status results independently of `applyQuotaFetchResult`.
    /// Never modifies `quotas`, `quotaHealth`, or `lastSuccessfulQuotaFetch`.
    /// Returns `true` when `providerStatuses` or `dismissedProviderIncidents` changed.
    @discardableResult
    func applyProviderStatuses(_ statuses: [String: ProviderServiceStatus]) -> Bool {
        applyProviderStatuses(statuses, expiredKeys: [])
    }

    @discardableResult
    private func applyProviderStatuses(
        _ statuses: [String: ProviderServiceStatus],
        expiredKeys: Set<String>
    ) -> Bool {
        guard quotaSettings.providerStatusChecksEnabled else {
            return clearProviderStatusState()
        }
        let polled = Set(polledProviderStatusKeys)
        let tracked = Set(trackedProviderStatusKeys)
        var merged = providerStatuses.filter { polled.contains($0.key) && !expiredKeys.contains($0.key) }
        var nextFailureCounts = providerStatusFailureCounts.filter { polled.contains($0.key) }
        var nextLastFailed = providerStatusLastFailedKeys.intersection(polled)
        for (rawKey, status) in statuses {
            let key = QuotaParser.canonicalKey(for: rawKey)
            guard polled.contains(key) else { continue }
            nextFailureCounts.removeValue(forKey: key)
            nextLastFailed.remove(key)
            if let existing = merged[key], existing.isSemanticallyEqual(to: status) {
                merged[key] = existing
            } else {
                merged[key] = status
            }
        }
        if nextFailureCounts != providerStatusFailureCounts {
            providerStatusFailureCounts = nextFailureCounts
        }
        if nextLastFailed != providerStatusLastFailedKeys {
            providerStatusLastFailedKeys = nextLastFailed
        }

        let dismissedChanged = reconcileDismissedIncidents(tracked: tracked, merged: merged)
        let statusesChanged = merged != providerStatuses
        if statusesChanged {
            providerStatuses = merged
        }
        return statusesChanged || dismissedChanged
    }

    private func reconcileDismissedIncidents(
        tracked: Set<String>,
        merged: [String: ProviderServiceStatus]
    ) -> Bool {
        var updatedDismissed = dismissedProviderIncidents
        for (key, dismissed) in dismissedProviderIncidents {
            guard tracked.contains(key) else {
                updatedDismissed.removeValue(forKey: key)
                continue
            }
            if let current = merged[key], dismissed.shouldAutoClear(for: current) {
                updatedDismissed.removeValue(forKey: key)
            }
        }
        let dismissedChanged = updatedDismissed != dismissedProviderIncidents
        if dismissedChanged {
            dismissedProviderIncidents = updatedDismissed
            DismissedProviderIncidentPersistence.save(updatedDismissed, to: defaults)
        }
        return dismissedChanged
    }
}
