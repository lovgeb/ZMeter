import Foundation
import ZMeterCore

@MainActor
extension Store {
    func makeLocalAPIStateSnapshot(at timestamp: Date? = nil) -> LocalAPIStateSnapshot {
        let capturedAt = timestamp ?? now()
        let cached = CachedSnapshot.from(
            snapshot: snapshot,
            quotas: quotas,
            quotaUpdatedAt: lastSuccessfulQuotaFetch,
            isQuotaStale: quotaHealth.isDegraded,
            liveAgents: liveAgents,
            statusBarProviderKeys: statusBarQuotas.map(\.accountKey),
            generatedAt: snapshot?.generatedAt ?? capturedAt
        )
        return LocalAPIStateSnapshot(
            cachedSnapshot: cached,
            quotaSettings: quotaSettings,
            quotaDefaultContext: quotaDefaultContext,
            quotaHealth: quotaHealth,
            providerStatuses: quotaSettings.providerStatusChecksEnabled ? providerStatuses : [:],
            quotaHistory: quotaHistory,
            capturedAt: capturedAt
        )
    }

    func syncLocalAPIState() {
        localAPIStateBox.update(makeLocalAPIStateSnapshot())
    }

    func startLocalAPIServerIfEnabled() {
        syncLocalAPIState()
        guard quotaSettings.localAPIEnabled else {
            stopLocalAPIServer()
            return
        }
        startLocalAPIServer(port: quotaSettings.localAPIPort)
    }

    func setLocalAPIEnabled(_ enabled: Bool) {
        var next = quotaSettings
        next.setLocalAPIEnabled(enabled)
        applyQuotaSettings(next)
        if enabled {
            startLocalAPIServer(port: quotaSettings.localAPIPort)
        } else {
            stopLocalAPIServer()
        }
    }

    @discardableResult
    func setLocalAPIPort(_ port: Int) -> Bool {
        guard (QuotaDisplaySettings.minLocalAPIPort ... QuotaDisplaySettings.maxLocalAPIPort).contains(port) else {
            return false
        }
        var next = quotaSettings
        next.setLocalAPIPort(port)
        applyQuotaSettings(next)
        if quotaSettings.localAPIEnabled {
            startLocalAPIServer(port: quotaSettings.localAPIPort)
        }
        return true
    }

    func stopLocalAPIServer() {
        localAPIServerStatusGeneration &+= 1
        localAPIServer?.stopSynchronously()
        localAPIServer = nil
        localAPIServerStatus = .stopped
    }

    private func startLocalAPIServer(port: Int) {
        syncLocalAPIState()
        localAPIServer?.stopSynchronously()
        localAPIServerStatusGeneration &+= 1
        let generation = localAPIServerStatusGeneration
        let server = LoopbackHTTPServer(stateBox: localAPIStateBox) { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self, self.localAPIServerStatusGeneration == generation else { return }
                self.localAPIServerStatus = status
            }
        }
        localAPIServer = server
        server.start(port: port)
    }
}
