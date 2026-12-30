import Foundation
import ZMeterCore

@MainActor
extension Store {
    /// True when the given local runtime is installed locally according to `InstalledAgentDetector`.
    func isLocalRuntimeInstalled(_ kind: LocalRuntimeKind) -> Bool {
        installedAgentInventory?.isInstalled(kind.rawValue) ?? false
    }

    /// True when the runtime should be polled (either installed and not disabled, or explicitly enabled).
    func isLocalRuntimeMonitored(_ kind: LocalRuntimeKind) -> Bool {
        quotaSettings.localRuntimeSettings.isEnabled(
            for: kind,
            isInstalled: isLocalRuntimeInstalled(kind)
        )
    }

    /// True when the given client ID belongs to a monitored local LLM runtime.
    func isMonitoredLocalRuntimeID(_ clientID: String) -> Bool {
        guard let kind = LocalRuntimeKind(rawValue: clientID) else { return false }
        return isLocalRuntimeMonitored(kind)
    }

    /// Shows the Local Runtimes dashboard card only when at least one local runtime is installed or enabled.
    var shouldShowLocalRuntimesCard: Bool {
        LocalRuntimeKind.allCases.contains { isLocalRuntimeMonitored($0) }
    }

    func localRuntimeTargets() -> [LocalRuntimeTarget] {
        let runtimeSettings = quotaSettings.localRuntimeSettings
        return LocalRuntimeKind.allCases.map { kind in
            LocalRuntimeTarget(
                kind: kind,
                port: runtimeSettings.port(for: kind),
                isMonitored: isLocalRuntimeMonitored(kind)
            )
        }
    }

    func refreshLocalRuntimes(force: Bool = false) {
        let targets = localRuntimeTargets()
        let hasMonitored = targets.contains(where: \.isMonitored)
        if !hasMonitored {
            localRuntimePollGeneration &+= 1
            applyLocalRuntimeSnapshots([])
            return
        }

        localRuntimePollGeneration &+= 1
        let generation = localRuntimePollGeneration
        let collector = localRuntimeCollector
        Task { [weak self] in
            let snapshots = await collector.poll(targets: targets, force: force)
            await MainActor.run {
                guard let self, self.localRuntimePollGeneration == generation else { return }
                self.applyLocalRuntimeSnapshots(snapshots)
            }
        }
    }

    func applyLocalRuntimeSnapshots(_ snapshots: [LocalRuntimeSnapshot]) {
        guard snapshots != localRuntimes else { return }
        localRuntimes = snapshots
        recomputeWorking()
        if localAPIServer != nil {
            syncLocalAPIState()
        }
        onUpdate?()
    }

    func setLocalRuntimeEnabled(_ enabled: Bool, for kind: LocalRuntimeKind) {
        var next = quotaSettings
        next.localRuntimeSettings.setEnabled(enabled, for: kind)
        applyQuotaSettings(next)
        localRuntimeCollector.resetBackoff(for: kind)
        if !enabled {
            applyLocalRuntimeSnapshots(localRuntimes.filter { $0.kind != kind })
        }
        refreshLocalRuntimes(force: true)
    }

    @discardableResult
    func setLocalRuntimePort(_ port: Int?, for kind: LocalRuntimeKind) -> Bool {
        var next = quotaSettings
        guard next.localRuntimeSettings.setPort(port, for: kind) else {
            return false
        }
        applyQuotaSettings(next)
        localRuntimeCollector.resetBackoff(for: kind)
        refreshLocalRuntimes(force: true)
        return true
    }
}
