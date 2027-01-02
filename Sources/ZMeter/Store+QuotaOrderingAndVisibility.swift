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
}
