import AppKit
import Foundation
import ZMeterCore

struct ProviderStatusSummaryItem: Identifiable, Equatable, Sendable {
    var id: String { providerKey }
    let providerKey: String
    let displayName: String
    let status: ProviderServiceStatus?
    let statusPageURL: URL
    let supportsLivePolling: Bool
    var checkFailed: Bool = false
}

@MainActor
extension Store {
    var providerStatusInflight: Bool {
        get { quotaStore.providerStatusInflight }
        set { quotaStore.providerStatusInflight = newValue }
    }

    var lastProviderStatusFetch: Date? {
        get { quotaStore.lastProviderStatusFetch }
        set { quotaStore.lastProviderStatusFetch = newValue }
    }

    var providerStatusLastFailedKeys: Set<String> {
        get { quotaStore.providerStatusLastFailedKeys }
        set { quotaStore.providerStatusLastFailedKeys = newValue }
    }

    /// Consecutive failed polls required before expiring a previously cached provider status.
    static let providerStatusMaxConsecutiveFailures = 3

    /// Canonical provider keys eligible for dashboard outage banners, derived from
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

    /// Canonical provider keys eligible for upstream status polling, unioning active quotas,
    /// non-empty subscriptions, locally detected providers, and manually added providers.
    var polledProviderStatusKeys: [String] {
        var keys = Set(trackedProviderStatusKeys)
        for rawKey in Array(detectedCatalogProviderKeys()) + quotaSettings.addedProviderKeys {
            let normalized = ProviderCatalog.normalizeProviderKey(rawKey)
            if let endpoint = ProviderStatusEndpoint.endpoint(for: normalized) {
                keys.insert(endpoint.providerKey)
            }
        }
        return keys.sorted()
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
            pendingProviderStatusKeys.removeAll()
            pendingProviderStatusForceAll = false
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

    func providerStatus(forProvider rawKey: String) -> ProviderServiceStatus? {
        guard quotaSettings.providerStatusChecksEnabled else { return nil }
        let key = ProviderCatalog.normalizeProviderKey(rawKey)
        guard !key.isEmpty else { return nil }
        return providerStatuses[key]
    }

    func hasFailedProviderStatusCheck(forProvider rawKey: String) -> Bool {
        guard quotaSettings.providerStatusChecksEnabled else { return false }
        let key = ProviderCatalog.normalizeProviderKey(rawKey)
        guard !key.isEmpty else { return false }
        return providerStatusLastFailedKeys.contains(key) || (providerStatusFailureCounts[key] ?? 0) > 0
    }

    func statusPageURL(forProvider rawKey: String) -> URL? {
        let key = ProviderCatalog.normalizeProviderKey(rawKey)
        guard !key.isEmpty else { return nil }
        if quotaSettings.providerStatusChecksEnabled,
           let cached = providerStatuses[key],
           let resolved = Self.resolvedStatusPageURL(for: cached)
        {
            return resolved
        }
        return ProviderStatusEndpoint.statusPageURL(for: key)
    }

    func openProviderStatusPage(for status: ProviderServiceStatus) {
        guard let url = Self.resolvedStatusPageURL(for: status) else { return }
        NSWorkspace.shared.open(url)
    }

    func openProviderStatusPage(forProvider rawKey: String) {
        guard let url = statusPageURL(forProvider: rawKey) else { return }
        NSWorkspace.shared.open(url)
    }

    /// Active, subscribed, detected, or manually added providers with an official status page URL,
    /// falling back to built-in catalog links when none are active or detected.
    func providerStatusItems(chinese: Bool = prefersChinese) -> [ProviderStatusSummaryItem] {
        var resolvedKeys = collectedStatusProviderKeys().filter { statusPageURL(forProvider: $0) != nil }
        let isFallback = resolvedKeys.isEmpty
        if isFallback {
            resolvedKeys = Set(
                ProviderCatalog.builtInEntries
                    .map(\.key)
                    .filter { statusPageURL(forProvider: $0) != nil }
            )
        }

        return resolvedKeys.compactMap { key -> ProviderStatusSummaryItem? in
            guard let url = statusPageURL(forProvider: key) else { return nil }
            let displayName = ProviderCatalog.displayName(
                for: key,
                customProviders: quotaSettings.customProviders,
                chinese: chinese
            )
            let supportsLivePolling = !isFallback && ProviderStatusEndpoint.supportsStatusPolling(for: key)
            return ProviderStatusSummaryItem(
                providerKey: key,
                displayName: displayName,
                status: supportsLivePolling ? providerStatus(forProvider: key) : nil,
                statusPageURL: url,
                supportsLivePolling: supportsLivePolling,
                checkFailed: supportsLivePolling && hasFailedProviderStatusCheck(forProvider: key)
            )
        }
        .sorted { lhs, rhs in
            if lhs.supportsLivePolling != rhs.supportsLivePolling {
                return lhs.supportsLivePolling
            }
            let cmp = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
            return cmp != .orderedSame ? cmp == .orderedAscending : lhs.providerKey < rhs.providerKey
        }
    }

    private func collectedStatusProviderKeys() -> Set<String> {
        var keys = Set<String>()
        let rawSources: [String] = quotas.map(\.canonicalKey)
            + subscriptions.compactMap { $0.value.isEmpty ? nil : $0.key }
            + Array(detectedCatalogProviderKeys())
            + quotaSettings.addedProviderKeys
        for rawKey in rawSources {
            let key = ProviderCatalog.normalizeProviderKey(rawKey)
            if !key.isEmpty { keys.insert(key) }
        }
        return keys
    }

    func clearProviderStatusState() -> Bool {
        let didChange = !providerStatuses.isEmpty
            || !providerStatusFailureCounts.isEmpty
            || !providerStatusLastFailedKeys.isEmpty
            || !dismissedProviderIncidents.isEmpty
        if !providerStatuses.isEmpty {
            providerStatuses = [:]
        }
        if !providerStatusFailureCounts.isEmpty {
            providerStatusFailureCounts = [:]
        }
        if !providerStatusLastFailedKeys.isEmpty {
            providerStatusLastFailedKeys = []
        }
        if !dismissedProviderIncidents.isEmpty {
            dismissedProviderIncidents = [:]
        }
        DismissedProviderIncidentPersistence.clear(from: defaults)
        return didChange
    }
}
