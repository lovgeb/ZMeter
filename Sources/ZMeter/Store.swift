import Foundation
import Combine
import ServiceManagement

/// One row of the "working now" card: an agent with recent activity plus
/// the details the card can honestly show for it.
struct LiveAgent: Identifiable, Equatable {
    struct HourStat: Equatable {
        let tokens: Int
        let messages: Int
    }

    let id: String
    /// current-hour stats from tokscale hourly — only set when the hour's
    /// single active client is this agent (a shared hour can't be split)
    let hour: HourStat?
    /// precise last-activity stamp where a reader knows it (AutoClaw/DevEco)
    let lastActivity: Date?
    let today: Bucket
    /// the models it runs now, top two (see Store.runningModels)
    let models: [String]

    static func == (lhs: LiveAgent, rhs: LiveAgent) -> Bool {
        lhs.id == rhs.id && lhs.hour == rhs.hour && lhs.lastActivity == rhs.lastActivity
            && lhs.today.tokens == rhs.today.tokens && lhs.today.cost == rhs.today.cost
            && lhs.models == rhs.models
    }
}

/// Main-thread state shared between the menu bar item and the dashboard UI.
@MainActor
final class Store: ObservableObject {
    @Published var snapshot: UsageSnapshot?
    @Published var quota: ProviderQuota?
    @Published var liveAgents: [LiveAgent] = []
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
    private var omp: OmpSummary?
    private var deveco: DevecoSummary?
    /// readers deliver concurrently; the debug export gate wants to know
    /// Deveco's callback ran even when its data is empty (deveco stays nil)
    private var devecoArrived = false
    private var currentHourByClient: [String: HourlyJSON.Entry] = [:]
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
        snapshot = SnapshotBuilder.build(from: baseJSON, autoclaw: autoclaw, deveco: deveco)
        // all three readers deliver concurrently — hold the debug export
        // until each has landed at least once so no client is missing
        let readersSettled = autoclaw != nil && omp != nil && devecoArrived
        ReportExporter.debugExportIfRequested(snapshot: readersSettled ? snapshot : nil)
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
                    print("[ZMeter] omp live models: \(summary.liveModels)")
                }
                self.omp = summary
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
                self.devecoArrived = true
                self.rebuildSnapshot()
                self.recomputeWorking()
                self.onUpdate?()
            }
        }
        guard !hourlyInflight else { return }
        if let lastHourlyFetch, Date().timeIntervalSince(lastHourlyFetch) < 120 { return }
        hourlyInflight = true
        service.fetchCurrentHour { [weak self] entries in
            DispatchQueue.main.async {
                guard let self else { return }
                self.hourlyInflight = false
                self.lastHourlyFetch = Date()
                self.currentHourByClient = Dictionary(
                    entries.flatMap { entry in entry.clients.map { ($0, entry) } },
                    uniquingKeysWith: { first, _ in first }
                )
                self.recomputeWorking()
            }
        }
    }

    /// Working now = token activity in the current hour (hourly), OR an
    /// AutoClaw run / DevEco activity within the active window. The set
    /// feeds both the working-now card and the energy backoff
    /// (lastActiveSeen).
    private func recomputeWorking() {
        var working = Set(currentHourByClient.keys)
        if let ac = autoclaw {
            // a run can outlast the window between model calls (long tool
            // executions) while still appending transcript entries, so the
            // newest of model-activity and transcript-write counts as its signal
            let last = [ac.lastActivity, ac.lastWrite].compactMap { $0 }.max()
            if let last, Date().timeIntervalSince(last) < AutoClawReader.activeWindow {
                working.insert(AutoClawReader.clientID)
            }
        }
        if let last = deveco?.lastActivity,
           Date().timeIntervalSince(last) < DevecoReader.activeWindow {
            working.insert(DevecoReader.clientID)
        }
        if !working.isEmpty {
            lastActiveSeen = Date()
        }

        let live = working.map { id -> LiveAgent in
            let agent = snapshot?.agents.first { $0.id == id }
            // the hour stats only feed the row when the entry names this
            // one client (per-client splits do; a shared-hour fallback
            // from a failed split query must not double count)
            let hourEntry = currentHourByClient[id].flatMap { $0.clients == [id] ? $0 : nil }
            var hour: LiveAgent.HourStat?
            if let entry = hourEntry {
                hour = LiveAgent.HourStat(
                    tokens: entry.tokens,
                    messages: entry.messageCount ?? 0
                )
            } else if id == AutoClawReader.clientID,
                      let current = autoclaw?.currentHour, current.tokens > 0 {
                // tokscale hourly cannot see this client; the reader counts
                // the current local hour from transcripts itself
                hour = LiveAgent.HourStat(
                    tokens: current.tokens,
                    messages: current.messages
                )
            }
            var last: Date?
            if id == AutoClawReader.clientID {
                last = [autoclaw?.lastActivity, autoclaw?.lastWrite].compactMap { $0 }.max()
            } else if id == DevecoReader.clientID {
                last = deveco?.lastActivity
            }
            return LiveAgent(
                id: id,
                hour: hour,
                lastActivity: last,
                today: agent?.today ?? Bucket(),
                models: runningModels(id: id, agent: agent, hourModels: hourEntry?.models)
            )
        }
        .sorted {
            if $0.today.tokens != $1.today.tokens { return $0.today.tokens > $1.today.tokens }
            return AgentStyle.displayName(for: $0.id) < AgentStyle.displayName(for: $1.id)
        }
        if live != liveAgents {
            liveAgents = live
        }
    }

    /// The working card names what an agent runs now, not today's token
    /// leaders — omp swaps models mid-session, and the morning's model
    /// would outrank the one in use. Best signal first: omp's live
    /// sessions, then this hour's models, then today's leaders; today's
    /// tokens order each set. Zero-token rows drop out: tokscale lists
    /// omp's web-search engines ("brave", "exa", …) as models.
    private func runningModels(id: String, agent: AgentUsage?, hourModels: [String]?) -> [String] {
        let ranked = (agent?.models ?? []).filter { $0.tokens > 0 }.map(\.model)
        var current: [String] = []
        if id == OmpReader.clientID, let live = omp?.liveModels, !live.isEmpty {
            // a main session and its advisor reply in turns, so recency
            // order would flip between refreshes; a live model the graph
            // hasn't caught up on yet still shows, after the ranked ones
            let liveSet = Set(live.map(ModelName.canonical))
            current = ranked.filter(liveSet.contains) + liveSet.subtracting(ranked).sorted()
        } else if let hourModels {
            let inHour = Set(hourModels.map(ModelName.canonical))
            current = ranked.filter(inHour.contains)
        }
        return Array((current.isEmpty ? ranked : current).prefix(2))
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
