import Foundation
import ZMeterCore

struct ProviderOrderUndoSnapshot: Equatable, Sendable {
    let id: UUID
    let statusBarSourceMode: StatusBarQuotaSourceMode
    let statusBarProviderKeys: [String]
    let todayCardProviderKeys: [String]
    let hasCustomized: Bool
    let message: String
}

extension Store {
    var providerOrderUndoSnapshot: ProviderOrderUndoSnapshot? {
        get { quotaStore.providerOrderUndoSnapshot }
        set { quotaStore.providerOrderUndoSnapshot = newValue }
    }

    @discardableResult
    func performProviderOrderMutation(
        undoMessage: String,
        _ mutate: (inout QuotaDisplaySettings) -> Void
    ) -> Bool {
        let previous = quotaSettings
        var next = previous
        mutate(&next)
        let sanitized = next.sanitized
        let changed = sanitized.statusBarSourceMode != previous.statusBarSourceMode
            || sanitized.statusBarProviderKeys != previous.statusBarProviderKeys
            || sanitized.todayCardProviderKeys != previous.todayCardProviderKeys
            || sanitized.hasCustomized != previous.hasCustomized
        guard changed else { return false }
        providerOrderUndoSnapshot = ProviderOrderUndoSnapshot(
            id: UUID(),
            statusBarSourceMode: previous.statusBarSourceMode,
            statusBarProviderKeys: previous.statusBarProviderKeys,
            todayCardProviderKeys: previous.todayCardProviderKeys,
            hasCustomized: previous.hasCustomized,
            message: undoMessage
        )
        applyQuotaSettings(sanitized)
        return true
    }

    func moveStatusBarProvider(_ canonicalKey: String, toIndex destinationIndex: Int) {
        performProviderOrderMutation(undoMessage: L("Provider order updated")) { next in
            next.moveStatusBarProvider(
                canonicalKey,
                toIndex: destinationIndex,
                detected: quotas,
                context: quotaDefaultContext
            )
        }
    }

    func moveStatusBarProvider(_ canonicalKey: String, toPositionOf targetKey: String) {
        performProviderOrderMutation(undoMessage: L("Provider order updated")) { next in
            next.moveStatusBarProvider(
                canonicalKey,
                toPositionOf: targetKey,
                detected: quotas,
                context: quotaDefaultContext
            )
        }
    }

    func moveTodayCardProvider(_ canonicalKey: String, offset: Int) {
        performProviderOrderMutation(undoMessage: L("Provider order updated")) { next in
            next.moveTodayCardProvider(
                canonicalKey,
                offset: offset,
                detected: quotas,
                context: quotaDefaultContext
            )
        }
    }

    func moveTodayCardProvider(_ canonicalKey: String, toIndex destinationIndex: Int) {
        performProviderOrderMutation(undoMessage: L("Provider order updated")) { next in
            next.moveTodayCardProvider(
                canonicalKey,
                toIndex: destinationIndex,
                detected: quotas,
                context: quotaDefaultContext
            )
        }
    }

    func moveTodayCardProvider(_ canonicalKey: String, toPositionOf targetKey: String) {
        performProviderOrderMutation(undoMessage: L("Provider order updated")) { next in
            next.moveTodayCardProvider(
                canonicalKey,
                toPositionOf: targetKey,
                detected: quotas,
                context: quotaDefaultContext
            )
        }
    }

    func restoreDefaultProviderOrder() {
        performProviderOrderMutation(undoMessage: L("Provider order restored")) { next in
            next.restoreDefaultProviderOrder(detected: quotas, context: quotaDefaultContext)
        }
    }

    func undoLastProviderReorder() {
        guard let snapshot = providerOrderUndoSnapshot else { return }
        providerOrderUndoSnapshot = nil
        var next = quotaSettings
        next.statusBarSourceMode = snapshot.statusBarSourceMode
        next.statusBarProviderKeys = snapshot.statusBarProviderKeys
        next.todayCardProviderKeys = snapshot.todayCardProviderKeys
        next.hasCustomized = snapshot.hasCustomized
        applyQuotaSettings(next)
    }

    func dismissProviderOrderUndoBanner(matchingID id: UUID? = nil) {
        guard let current = providerOrderUndoSnapshot else { return }
        if let id, current.id != id {
            return
        }
        providerOrderUndoSnapshot = nil
    }

    func setQuotaMetricHidden(_ hidden: Bool, label: String, forProvider canonicalKey: String) {
        var next = quotaSettings
        next.setMetricHidden(hidden, label: label, forProvider: canonicalKey)
        applyQuotaSettings(next)
    }

    func restoreVisibleQuotaMetrics(forProvider canonicalKey: String) {
        var next = quotaSettings
        next.restoreVisibleMetrics(forProvider: canonicalKey)
        applyQuotaSettings(next)
    }

    /// All non-hidden quota providers with visible metrics, including menu bar providers,
    /// ordered according to `quotaSettings.providerSortMode`.
    var allOverviewQuotas: [ProviderQuota] {
        quotaSettings.resolvedAllOverviewQuotas(from: quotas, context: quotaDefaultContext)
    }

    func setPopoverOverviewEnabled(_ enabled: Bool) {
        guard quotaSettings.popoverOverviewEnabled != enabled else { return }
        var next = quotaSettings
        next.setPopoverOverviewEnabled(enabled)
        applyQuotaSettings(next)
    }

    func togglePopoverOverview() {
        setPopoverOverviewEnabled(!quotaSettings.popoverOverviewEnabled)
    }

    func setPopoverOverviewStyle(_ style: PopoverQuotaOverviewStyle) {
        guard quotaSettings.popoverOverviewStyle != style else { return }
        var next = quotaSettings
        next.setPopoverOverviewStyle(style)
        applyQuotaSettings(next)
    }

    func setProviderSortMode(_ mode: QuotaProviderSortMode) {
        guard quotaSettings.providerSortMode != mode else { return }
        var next = quotaSettings
        next.setProviderSortMode(mode)
        applyQuotaSettings(next)
    }

    func toggleProviderSortMode() {
        let nextMode: QuotaProviderSortMode = quotaSettings.providerSortMode == .nextReset
            ? .defaultOrder
            : .nextReset
        setProviderSortMode(nextMode)
    }

    func setRestWhenEmpty(_ enabled: Bool, forProvider accountKey: String) {
        var next = quotaSettings
        next.setRestWhenEmpty(enabled, forProvider: accountKey)
        guard next.restWhenEmptyProviderKeys != quotaSettings.restWhenEmptyProviderKeys else { return }
        applyQuotaSettings(next)
    }

    func toggleRestWhenEmpty(forProvider accountKey: String) {
        var next = quotaSettings
        next.toggleRestWhenEmpty(forProvider: accountKey)
        applyQuotaSettings(next)
    }
}
