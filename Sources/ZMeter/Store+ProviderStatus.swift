import AppKit
import Foundation
import ZMeterCore

@MainActor
extension Store {
    /// Canonical provider keys eligible for upstream status polling, derived from
    /// active tracked quotas and configured subscriptions.
    var trackedProviderStatusKeys: [String] {
        var keys = Set<String>()
        for quota in quotas {
            let key = QuotaParser.canonicalKey(for: quota.canonicalKey)
            if !key.isEmpty { keys.insert(key) }
        }
        for (rawKey, entries) in subscriptions where !entries.isEmpty {
            let key = QuotaParser.canonicalKey(for: rawKey)
            if !key.isEmpty { keys.insert(key) }
        }
        return keys
            .filter { ProviderStatusEndpoint.endpoint(for: $0) != nil }
            .sorted()
    }

    /// Active non-operational upstream incidents for currently tracked providers.
    var activeProviderIncidents: [ProviderServiceStatus] {
        guard quotaSettings.providerStatusChecksEnabled else { return [] }
        return ProviderServiceStatus.sortedIncidents(
            from: providerStatuses,
            allowedProviderKeys: Set(trackedProviderStatusKeys)
        )
    }

    /// Active upstream incidents that have not been dismissed by the user.
    var visibleProviderIncidents: [ProviderServiceStatus] {
        activeProviderIncidents.filter { status in
            guard let dismissed = dismissedProviderIncidents[status.providerKey] else {
                return true
            }
            return dismissed.shouldAutoClear(for: status)
        }
    }

    func setProviderStatusChecksEnabled(_ enabled: Bool) {
        var next = quotaSettings
        next.setProviderStatusChecksEnabled(enabled)
        applyQuotaSettings(next)
        if enabled {
            maybeFetchProviderStatuses(force: true)
        } else {
            providerStatusTask?.cancel()
            providerStatusTask = nil
            providerStatusInflight = false
            lastProviderStatusFetch = nil
            _ = clearProviderStatusState()
            onUpdate?()
        }
    }

    func dismissProviderIncident(for providerKey: String) {
        let key = QuotaParser.canonicalKey(for: providerKey)
        guard let status = providerStatuses[key], status.isIncident else { return }
        let dismissed = DismissedProviderIncident(
            severity: status.severity,
            incidentID: status.incidentID
        )
        guard dismissedProviderIncidents[key] != dismissed else { return }
        dismissedProviderIncidents[key] = dismissed
        DismissedProviderIncidentPersistence.save(dismissedProviderIncidents, to: defaults)
    }

    static func resolvedStatusPageURL(for status: ProviderServiceStatus) -> URL? {
        guard let endpoint = ProviderStatusEndpoint.endpoint(for: status.providerKey) else { return nil }
        return endpoint.validatedStatusPageURL(status.statusPageURL)
    }

    func openProviderStatusPage(for status: ProviderServiceStatus) {
        guard let url = Self.resolvedStatusPageURL(for: status) else { return }
        NSWorkspace.shared.open(url)
    }

    /// Polls upstream provider status feeds on an independent TTL without blocking
    /// or modifying local quota health.
    func maybeFetchProviderStatuses(force: Bool = false) {
        guard quotaSettings.providerStatusChecksEnabled else {
            _ = clearProviderStatusState()
            return
        }
        guard !providerStatusInflight else { return }
        if !force, let last = lastProviderStatusFetch, now().timeIntervalSince(last) < providerStatusTTL {
            return
        }
        let keys = trackedProviderStatusKeys
        guard !keys.isEmpty else {
            if !providerStatuses.isEmpty {
                providerStatuses = [:]
            }
            return
        }

        providerStatusInflight = true
        let statusService = providerStatusService
        providerStatusTask?.cancel()
        providerStatusTask = Task { [weak self] in
            let fetched = await statusService.pollStatuses(for: keys)
            guard !Task.isCancelled else { return }
            self?.finishProviderStatusPoll(fetched)
        }
    }

    private func clearProviderStatusState() -> Bool {
        let didChange = !providerStatuses.isEmpty || !dismissedProviderIncidents.isEmpty
        if !providerStatuses.isEmpty {
            providerStatuses = [:]
        }
        if !dismissedProviderIncidents.isEmpty {
            dismissedProviderIncidents = [:]
        }
        DismissedProviderIncidentPersistence.clear(from: defaults)
        return didChange
    }

    private func finishProviderStatusPoll(_ fetched: [String: ProviderServiceStatus]) {
        providerStatusInflight = false
        providerStatusTask = nil
        guard quotaSettings.providerStatusChecksEnabled else {
            _ = clearProviderStatusState()
            return
        }
        if !fetched.isEmpty {
            lastProviderStatusFetch = now()
        }
        if applyProviderStatuses(fetched) {
            onUpdate?()
        }
    }

    /// Applies upstream status results independently of `applyQuotaFetchResult`.
    /// Never modifies `quotas`, `quotaHealth`, or `lastSuccessfulQuotaFetch`.
    /// Returns `true` when `providerStatuses` or `dismissedProviderIncidents` changed.
    @discardableResult
    func applyProviderStatuses(_ statuses: [String: ProviderServiceStatus]) -> Bool {
        guard quotaSettings.providerStatusChecksEnabled else {
            return clearProviderStatusState()
        }
        let tracked = Set(trackedProviderStatusKeys)
        var merged = providerStatuses.filter { tracked.contains($0.key) }
        for (rawKey, status) in statuses {
            let key = QuotaParser.canonicalKey(for: rawKey)
            guard tracked.contains(key) else { continue }
            if let existing = merged[key], existing.isSemanticallyEqual(to: status) {
                merged[key] = existing
            } else {
                merged[key] = status
            }
        }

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
        let statusesChanged = merged != providerStatuses
        if statusesChanged {
            providerStatuses = merged
        }
        return statusesChanged || dismissedChanged
    }
}
