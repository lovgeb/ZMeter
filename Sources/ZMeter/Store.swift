import Foundation
import Combine
import ServiceManagement

/// Main-thread state shared between the menu bar item and the dashboard UI.
@MainActor
final class Store: ObservableObject {
    @Published var snapshot: UsageSnapshot?
    @Published var quota: ProviderQuota?
    @Published var workingAgents: [String] = []
    @Published var loading = false
    @Published var errorMessage: String?
    @Published var lastRefresh: Date?
    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled

    var onUpdate: (() -> Void)?

    private let service = TokscaleService()
    private var inflight = false
    private var quotaInflight = false
    private var hourlyInflight = false
    private var lastQuotaFetch: Date?
    private var lastHourlyFetch: Date?
    private var lastAntigravitySync: Date?
    private var baseJSON: GraphJSON?
    private var autoclaw: AutoClawSummary?
    private var antigravity: OmpAntigravitySummary?
    private var deveco: DevecoSummary?
    private var hourlyClients: [String] = []
    /// Quota comes from a network call; don't hit the provider every token refresh.
    private let quotaTTL: TimeInterval = 300

    // MARK: - Energy-aware scheduling

    private var refreshTimer: Timer?
    /// While agents were active recently, refresh at the fast cadence;
    /// once the panel has been idle a while, back off 3×.
    private var lastActiveSeen = Date()

    /// Starts the self-rescheduling refresh loop. Battery machines refresh
    /// 3× slower than AC, and idle stretches back off another 3×; timers
    /// carry tolerance so the system can coalesce wakeups.
    func startScheduler() {
        lastActiveSeen = Date()
        scheduleNextRefresh()
        refresh(force: true)
        // seed a second sample quickly so live rates appear without waiting
        // a full (possibly 180s battery) cycle
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            self?.refresh(force: true)
        }
    }

    private func scheduleNextRefresh() {
        refreshTimer?.invalidate()
        var interval: TimeInterval = PowerSource.onBattery() ? 180 : 60
        if Date().timeIntervalSince(lastActiveSeen) > 600 {
            interval *= 3
        }
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refresh()
                self.scheduleNextRefresh()
            }
        }
        timer.tolerance = interval * 0.25
        refreshTimer = timer
    }

    func refresh(force: Bool = false) {
        if inflight { return }
        if !force, let lastRefresh, Date().timeIntervalSince(lastRefresh) < 15 { return }
        inflight = true
        loading = true
        // Antigravity IDE capture: sync (throttled) is queued before the
        // graph call on the same serial queue, so fresh IDE usage lands in
        // the very same refresh
        if let last = lastAntigravitySync, Date().timeIntervalSince(last) < quotaTTL {
            // recently synced — skip
        } else {
            lastAntigravitySync = Date()
            service.syncAntigravity()
        }
        service.fetchGraph { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                self.inflight = false
                self.loading = false
                switch result {
                case .success(let json):
                    self.baseJSON = json
                    self.rebuildSnapshot()
                    self.errorMessage = nil
                    self.lastRefresh = Date()
                    if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                        let agentSummary = (self.snapshot?.agents ?? [])
                            .map { "\($0.id)=\($0.today.tokens)" }
                            .joined(separator: " ")
                        print("[ZMeter] today total=\(self.snapshot?.today.tokens ?? 0)/$\(self.snapshot?.today.cost ?? 0) "
                            + "week=\(self.snapshot?.week.tokens ?? 0) month=\(self.snapshot?.month.tokens ?? 0) "
                            + "all=\(self.snapshot?.all.tokens ?? 0) agents: \(agentSummary)")
                    }
                case .failure(let error):
                    self.errorMessage = error.localizedDescription
                    self.lastRefresh = Date()
                    if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                        print("[ZMeter] error: \(error)")
                    }
                }
                self.onUpdate?()
            }
        }
        maybeFetchQuota(force: force)
        fetchWorkingAgents()
    }

    /// Re-applies the AutoClaw / DevEco merges over the last tokscale
    /// payload; called when either input changes so the panel updates as
    /// soon as any side is ready.
    private func rebuildSnapshot() {
        guard let baseJSON else { return }
        snapshot = SnapshotBuilder.build(from: baseJSON, autoclaw: autoclaw, antigravity: antigravity,
                                         deveco: deveco)
        recomputeWorking()
    }

    private func fetchWorkingAgents() {
        // "working now" doesn't need minute precision: refresh it at most
        // every 2 minutes, on top of the (already adaptive) graph cadence
        AutoClawReader.shared.summary { [weak self] summary in
            DispatchQueue.main.async {
                guard let self else { return }
                self.autoclaw = summary
                self.rebuildSnapshot()
                self.recomputeWorking()
                self.onUpdate?()
            }
        }
        OmpReader.shared.summary { [weak self] summary in
            DispatchQueue.main.async {
                guard let self else { return }
                if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                    print("[ZMeter] omp antigravity days: \(summary.daily.count) "
                        + "models: \(Set(summary.daily.values.flatMap { $0.keys }).sorted()) "
                        + "daily: \(summary.daily)")
                }
                self.antigravity = summary
                self.rebuildSnapshot()
                self.onUpdate?()
            }
        }
        DevecoReader.shared.summary { [weak self] summary in
            DispatchQueue.main.async {
                guard let self else { return }
                if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                    let models = Set(summary.daily.values.flatMap { $0.keys }).sorted()
                    print("[ZMeter] deveco days: \(summary.daily.count) models: \(models) "
                        + "today: \(summary.daily.values.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.tokens } })")
                }
                self.deveco = summary.daily.isEmpty ? nil : summary
                self.rebuildSnapshot()
                self.recomputeWorking()
                self.onUpdate?()
            }
        }
        guard !hourlyInflight else { return }
        if let lastHourlyFetch, Date().timeIntervalSince(lastHourlyFetch) < 120 { return }
        hourlyInflight = true
        service.fetchCurrentHourClients { [weak self] clients in
            DispatchQueue.main.async {
                guard let self else { return }
                self.hourlyInflight = false
                self.lastHourlyFetch = Date()
                self.hourlyClients = clients
                self.recomputeWorking()
            }
        }
    }

    /// Working now = token activity in the current hour (hourly), OR an
    /// AutoClaw run / DevEco activity within the active window. The set also
    /// drives the energy backoff (lastActiveSeen).
    private func recomputeWorking() {
        var working = Set(hourlyClients)
        if let last = autoclaw?.lastActivity,
           Date().timeIntervalSince(last) < AutoClawReader.activeWindow {
            working.insert(AutoClawReader.clientID)
        }
        if let last = deveco?.lastActivity,
           Date().timeIntervalSince(last) < DevecoReader.activeWindow {
            working.insert(DevecoReader.clientID)
        }
        if !working.isEmpty {
            lastActiveSeen = Date()
        }
        let sorted = working.sorted { AgentStyle.displayName(for: $0) < AgentStyle.displayName(for: $1) }
        if sorted != workingAgents {
            workingAgents = sorted
        }
    }

    private func maybeFetchQuota(force: Bool) {
        if quotaInflight { return }
        if !force, let lastQuotaFetch, Date().timeIntervalSince(lastQuotaFetch) < quotaTTL { return }
        quotaInflight = true
        service.fetchQuota { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                self.quotaInflight = false
                self.lastQuotaFetch = Date()
                if case .success(let quota) = result {
                    self.quota = quota
                    if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                        if let quota {
                            print("[ZMeter] quota \(quota.provider): session=\(quota.sessionRemainingPercent.map { Int($0) } ?? -1)% "
                                + "weekly=\(quota.weeklyRemainingPercent.map { Int($0) } ?? -1)%")
                        } else {
                            print("[ZMeter] quota: no Z.ai entry (no API key?)")
                        }
                    }
                } else if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                    print("[ZMeter] quota fetch failed: \(result)")
                }
                self.onUpdate?()
            }
        }
    }

    func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
            launchAtLogin = service.status == .enabled
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
