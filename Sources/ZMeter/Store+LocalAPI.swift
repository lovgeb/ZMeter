import Foundation
import ZMeterCore

@MainActor
extension Store {
    func makeLocalAPIStateSnapshot(
        at timestamp: Date? = nil,
        context: QuotaDefaultContext? = nil,
        statusBarProviderKeys: [String]? = nil
    ) -> LocalAPIStateSnapshot {
        localAPISnapshotBuildCount += 1
        cachedSnapshotBuildCount += 1
        let capturedAt = timestamp ?? now()
        let resolvedContext = context ?? quotaDefaultContext
        let resolvedProviderKeys = statusBarProviderKeys ?? statusBarQuotas(using: resolvedContext).map(\.accountKey)
        let cached = CachedSnapshot.from(
            snapshot: snapshot,
            quotas: quotas,
            quotaUpdatedAt: lastSuccessfulQuotaFetch,
            isQuotaStale: quotaHealth.isDegraded,
            liveAgents: liveAgents,
            statusBarProviderKeys: resolvedProviderKeys,
            localRuntimes: localRuntimes,
            generatedAt: snapshot?.generatedAt ?? capturedAt
        )
        return LocalAPIStateSnapshot(
            cachedSnapshot: cached,
            quotaSettings: quotaSettings,
            quotaDefaultContext: resolvedContext,
            quotaHealth: quotaHealth,
            providerStatuses: quotaSettings.providerStatusChecksEnabled ? providerStatuses : [:],
            quotaHistory: quotaHistory,
            sessions: indexedSessions,
            capturedAt: capturedAt
        )
    }

    func syncLocalAPIState(
        context: QuotaDefaultContext? = nil,
        statusBarProviderKeys: [String]? = nil
    ) {
        localAPISyncCount += 1
        localAPIStateBox.update(
            makeLocalAPIStateSnapshot(
                context: context,
                statusBarProviderKeys: statusBarProviderKeys
            )
        )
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
        if quotaSettings.localAPIPort == port {
            if !quotaSettings.localAPIEnabled || localAPIServerStatus == .listening(port: port) {
                return true
            }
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
        refreshSessionIndexIfNeeded()
        localAPIServer?.stopSynchronously()
        localAPIServerStatusGeneration &+= 1
        let generation = localAPIServerStatusGeneration
        let server = LoopbackHTTPServer(stateBox: localAPIStateBox) { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self, localAPIServerStatusGeneration == generation else { return }
                localAPIServerStatus = status
            }
        }
        localAPIServer = server
        server.start(port: port)
    }
}
