import Foundation
import ZMeterCore

@MainActor
extension Store {
    /// Opens the detached Session Explorer window, optionally pre-filtered to a spike day (`yyyy-MM-dd`)
    /// or a specific sanitized project (`projectKey` / `projectName`).
    func openSessionExplorer(
        dayKey: String? = nil,
        projectKey: String? = nil,
        projectName: String? = nil
    ) {
        onOpenSessionExplorer?(dayKey, projectKey, projectName)
    }

    /// Opens the detached Session Explorer window directly in Compare mode.
    func openSessionExplorerCompare() {
        onOpenSessionExplorerCompare?()
    }

    /// Triggers an incremental background session scan if the cached index is older than `ttl`.
    /// Runs on `SessionIndexScanner`'s `.utility` queue and never blocks popover rendering or `fetchGraph`.
    func refreshSessionIndexIfNeeded(ttl: TimeInterval = 30) {
        if let last = sessionIndexLastRefreshedAt, now().timeIntervalSince(last) < ttl {
            return
        }
        refreshSessionIndex(forceFullScan: false)
    }

    /// Runs an incremental (or forced full) local session index scan on a background `.utility` queue.
    /// If a scan is already running, queues a single follow-up scan so pricing updates are never dropped.
    func refreshSessionIndex(forceFullScan: Bool = false) {
        if isRefreshingSessionIndex {
            pendingSessionIndexRefresh = true
            if forceFullScan {
                pendingSessionIndexForceFullScan = true
            }
            return
        }
        isRefreshingSessionIndex = true
        let pricingResolver = localPricingResolver
        sessionIndexScanner.scan(
            pricingResolver: pricingResolver,
            forceFullScan: forceFullScan
        ) { [weak self] sessions in
            DispatchQueue.main.async {
                guard let self else { return }
                self.indexedSessions = sessions
                self.sessionIndexLastRefreshedAt = self.now()
                self.isRefreshingSessionIndex = false
                if self.quotaSettings.localAPIEnabled {
                    self.syncLocalAPIState()
                }
                if self.pendingSessionIndexRefresh {
                    let shouldForce = self.pendingSessionIndexForceFullScan
                    self.pendingSessionIndexRefresh = false
                    self.pendingSessionIndexForceFullScan = false
                    self.refreshSessionIndex(forceFullScan: shouldForce)
                }
            }
        }
    }
}
