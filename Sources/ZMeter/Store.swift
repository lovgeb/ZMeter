import AppKit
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
            && lhs.today.tokens == rhs.today.tokens
            && lhs.models == rhs.models
    }
}

/// Main-thread state shared between the menu bar item and the dashboard UI.
@MainActor
final class Store: ObservableObject {
    struct ExportNotice: Equatable {
        let id = UUID()
        let url: URL
    }

    @Published var snapshot: UsageSnapshot?
    @Published var quotas: [ProviderQuota] = []
    @Published var unavailableQuotaProviders: [String] = []
    @Published var quotaHealth: QuotaHealthState = QuotaHealthState()
    @Published var lastSuccessfulQuotaFetch: Date?
    @Published var quotaSettings: QuotaDisplaySettings = QuotaDisplayPersistence.load()
    @Published var showQuotaSettings: Bool = ProcessInfo.processInfo.environment["ZMETER_SETTINGS"] == "1"
    @Published var liveAgents: [LiveAgent] = []
    @Published var installedAgentInventory: InstalledAgentInventory?
    @Published var subscriptions: [String: [AgentSubscription]] = SubscriptionPersistence.load()
    @Published var isPopoverOpen = false
    @Published var loading = false
    @Published var errorMessage: String?
    @Published var exportNotice: ExportNotice?
    @Published var lastRefresh: Date?
    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled

    /// Providers carrying 5h/weekly remaining quota gauges in the menu bar.
    var statusBarQuotas: [ProviderQuota] {
        quotaSettings.resolvedStatusBarQuotas(from: quotas)
    }

    /// Supplementary providers opted into the Today card (strictly excludes status bar providers).
    var todayCardQuotas: [ProviderQuota] {
        quotaSettings.resolvedTodayCardQuotas(from: quotas)
    }

    /// All tracked quota providers across status bar and Today card.
    var activeQuotas: [ProviderQuota] {
        quotaSettings.activeTrackedQuotas(from: quotas)
    }

    /// Primary provider shown on the menu bar when displaying a single ring pair.
    var quota: ProviderQuota? {
        statusBarQuotas.first
    }

    func isAgentInstalled(_ clientID: String) -> Bool {
        installedAgentInventory?.isInstalled(clientID) ?? true
    }

    var onUpdate: (() -> Void)?

    private let service = TokscaleService()
    private var inflight = false
    private var quotaInflight = false
    private var hourlyInflight = false
    private var installedScanInflight = false
    private var lastQuotaFetch: Date?
    private var lastHourlyFetch: Date?
    private var lastInstalledScan: Date?
    private var baseJSON: GraphJSON?
    private var autoclaw: AutoClawSummary?
    private var omp: OmpSummary?
    private var deveco: DevecoSummary?
    private var antigravity: AntigravitySummary?
    /// host tools that attach agents; they surface on the working card, and
    /// T3 additionally merges usage for the providers tokscale cannot see
    private var t3: T3Summary?
    private var openchamber: OpenChamberSummary?
    /// readers deliver concurrently; the debug export gate wants to know
    /// callbacks ran even when a reader's data is empty (stays nil)
    private var autoclawArrived = false
    private var devecoArrived = false
    private var t3Arrived = false
    private var antigravityArrived = false
    private var installedScanArrived = false
    private var flushWorkItem: DispatchWorkItem?
    private var exportNoticeWorkItem: DispatchWorkItem?
    private var pendingSnapshotRebuild = false
    private var wakeObserver: NSObjectProtocol?
    private var dayObserver: NSObjectProtocol?
    private var currentHourByClient: [String: HourlyJSON.Entry] = [:]
    /// Quota comes from a network call; don't hit the provider every token refresh.
    private let quotaTTL: TimeInterval = 300
    /// Re-scan installed apps/CLIs periodically (and instantly when /Applications mtime changes).
    private let installedAgentsTTL: TimeInterval = 300

    deinit {
        refreshTimer?.invalidate()
        flushWorkItem?.cancel()
        exportNoticeWorkItem?.cancel()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        if let dayObserver {
            NotificationCenter.default.removeObserver(dayObserver)
        }
    }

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
        installLifecycleObservers()
        scheduleNextRefresh()
        refresh(force: true)
    }

    private func installLifecycleObservers() {
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.lastActiveSeen = Date()
                    self.scheduleNextRefresh()
                    self.refresh(force: true)
                }
            }
        }
        if dayObserver == nil {
            dayObserver = NotificationCenter.default.addObserver(
                forName: .NSCalendarDayChanged,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.lastActiveSeen = Date()
                    self.scheduleNextRefresh()
                    self.refresh(force: true)
                }
            }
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
        service.fetchGraph { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                self.inflight = false
                self.loading = false
                switch result {
                case .success(let json):
                    self.baseJSON = json
                    self.errorMessage = nil
                    self.lastRefresh = Date()
                    self.scheduleFlush(needsSnapshotRebuild: true, immediate: true)
                    if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                        let agentSummary = (self.snapshot?.agents ?? [])
                            .map { "\($0.id)=\($0.today.tokens)" }
                            .joined(separator: " ")
                        print("[ZMeter] today total=\(self.snapshot?.today.tokens ?? 0) "
                            + "week=\(self.snapshot?.week.tokens ?? 0) month=\(self.snapshot?.month.tokens ?? 0) "
                            + "all=\(self.snapshot?.all.tokens ?? 0) agents: \(agentSummary)")
                    }
                case .failure(let error):
                    self.errorMessage = error.localizedDescription
                    let info = QuotaErrorCategory.categorize(error)
                    ZMeterLogger.shared.error(
                        "Graph refresh failed: \(info.message)",
                        category: "graph",
                        stage: "fetch",
                        code: info.exitCode
                    )
                    if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                        print("[ZMeter] error: \(error)")
                    }
                    self.onUpdate?()
                }
            }
        }
        maybeFetchQuota(force: force)
        fetchWorkingAgents()
        refreshInstalledAgentsIfNeeded(force: force)
    }

    func refreshInstalledAgentsIfNeeded(force: Bool = false) {
        let additionalIDs = Set((snapshot?.agents.map(\.id) ?? []) + liveAgents.map(\.id))
        let shouldScan: Bool = {
            if force { return true }
            guard let inventory = installedAgentInventory else { return true }
            guard let lastInstalledScan,
                  Date().timeIntervalSince(lastInstalledScan) < installedAgentsTTL else {
                return true
            }
            if InstalledAgentDetector.shared.applicationsDirectoryChanged(since: inventory) {
                return true
            }
            return inventory.needsCheck(for: additionalIDs)
        }()
        guard shouldScan, !installedScanInflight else { return }
        installedScanInflight = true
        InstalledAgentDetector.shared.scan(additionalClientIDs: additionalIDs) { [weak self] inventory in
            DispatchQueue.main.async {
                guard let self else { return }
                self.installedScanInflight = false
                self.installedScanArrived = true
                self.lastInstalledScan = Date()
                if force || self.installedAgentInventory != inventory {
                    AgentIcon.invalidateInstalledAppsCache()
                    self.installedAgentInventory = inventory
                    if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                        let installed = inventory.installedKnownIDs.sorted().joined(separator: ", ")
                        print("[ZMeter] installed agents: \(installed)")
                    }
                    self.scheduleFlush()
                } else {
                    self.checkDebugExport()
                }
            }
        }
    }

    func dismissError() {
        errorMessage = nil
    }

    func dismissQuotaWarning() {
        quotaHealth.isDismissed = true
    }

    func openLogs() {
        ZMeterLogger.shared.revealLogInFinder()
    }

    @discardableResult
    func copyDiagnostics() -> String {
        ZMeterLogger.shared.copyDiagnosticsToPasteboard(
            quotaHealth: quotaHealth,
            lastSuccessfulQuotaFetch: lastSuccessfulQuotaFetch,
            errorMessage: errorMessage
        )
    }

    func openTroubleshootingGuide() {
        ZMeterLogger.shared.openTroubleshootingGuide()
    }

    func notifyExported(url: URL) {
        let notice = ExportNotice(url: url)
        exportNotice = notice
        exportNoticeWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.exportNotice?.id == notice.id else { return }
            self.exportNotice = nil
        }
        exportNoticeWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: item)
    }

    func dismissExportNotice() {
        exportNoticeWorkItem?.cancel()
        exportNotice = nil
    }

    func setSubscriptions(_ items: [AgentSubscription], for agentID: String) {
        let id = agentID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !id.isEmpty else { return }
        let valid = items.filter(\.isValid)
        if valid.isEmpty {
            subscriptions.removeValue(forKey: id)
        } else {
            subscriptions[id] = valid
        }
        SubscriptionPersistence.save(subscriptions)
        onUpdate?()
    }

    func addSubscription(_ item: AgentSubscription, for agentID: String) {
        let id = agentID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !id.isEmpty, item.isValid else { return }
        var list = subscriptions[id, default: []].filter(\.isValid)
        list.append(item)
        subscriptions[id] = list
        SubscriptionPersistence.save(subscriptions)
        onUpdate?()
    }

    func updateSubscription(
        _ item: AgentSubscription,
        fromAgentID oldAgentID: String,
        toAgentID newAgentID: String
    ) {
        let oldID = oldAgentID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let newID = newAgentID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !newID.isEmpty, item.isValid else { return }

        if oldID == newID {
            var list = subscriptions[newID, default: []].filter(\.isValid)
            if let idx = list.firstIndex(where: { $0.id == item.id }) {
                list[idx] = item
            } else {
                list.append(item)
            }
            subscriptions[newID] = list
        } else {
            if !oldID.isEmpty {
                let remaining = (subscriptions[oldID] ?? []).filter { $0.isValid && $0.id != item.id }
                if remaining.isEmpty {
                    subscriptions.removeValue(forKey: oldID)
                } else {
                    subscriptions[oldID] = remaining
                }
            }
            var targetList = subscriptions[newID, default: []].filter { $0.isValid && $0.id != item.id }
            targetList.append(item)
            subscriptions[newID] = targetList
        }
        SubscriptionPersistence.save(subscriptions)
        onUpdate?()
    }

    func removeSubscription(id entryID: UUID, for agentID: String) {
        let id = agentID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !id.isEmpty else { return }
        let remaining = (subscriptions[id] ?? []).filter { $0.isValid && $0.id != entryID }
        if remaining.isEmpty {
            subscriptions.removeValue(forKey: id)
        } else {
            subscriptions[id] = remaining
        }
        SubscriptionPersistence.save(subscriptions)
        onUpdate?()
    }

    func setStatusBarStyle(_ style: StatusBarQuotaStyle) {
        var next = quotaSettings
        next.setStyle(style, detected: quotas)
        applyQuotaSettings(next)
    }

    func setStatusBarRingStyle(_ style: StatusBarRingStyle) {
        var next = quotaSettings
        next.setRingStyle(style)
        applyQuotaSettings(next)
    }

    func toggleStatusBarProvider(_ canonicalKey: String) {
        var next = quotaSettings
        next.toggleStatusBarProvider(canonicalKey, detected: quotas)
        applyQuotaSettings(next)
    }

    func moveStatusBarProvider(_ canonicalKey: String, offset: Int) {
        var next = quotaSettings
        next.moveStatusBarProvider(canonicalKey, offset: offset, detected: quotas)
        applyQuotaSettings(next)
    }

    func toggleTodayCardProvider(_ canonicalKey: String) {
        var next = quotaSettings
        next.toggleTodayCardProvider(canonicalKey, detected: quotas)
        applyQuotaSettings(next)
    }

    private func applyQuotaSettings(_ next: QuotaDisplaySettings) {
        let sanitized = next.sanitized
        guard sanitized != quotaSettings else { return }
        quotaSettings = sanitized
        QuotaDisplayPersistence.save(sanitized)
        onUpdate?()
        DispatchQueue.main.async { [weak self] in
            self?.onUpdate?()
        }
    }

    /// Coalesces rapid concurrent reader arrivals within the same refresh
    /// wave into a single rebuild + recompute + UI update pass.
    private func scheduleFlush(needsSnapshotRebuild: Bool = false, immediate: Bool = false) {
        if needsSnapshotRebuild {
            pendingSnapshotRebuild = true
        }
        if immediate || (pendingSnapshotRebuild && snapshot == nil) {
            flushWorkItem?.cancel()
            flushWorkItem = nil
            flushUpdates()
            return
        }
        flushWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.flushUpdates()
        }
        flushWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: item)
    }

    private func flushUpdates() {
        flushWorkItem = nil
        if pendingSnapshotRebuild {
            pendingSnapshotRebuild = false
            rebuildSnapshot()
        } else {
            checkDebugExport()
            recomputeWorking()
        }
        onUpdate?()
    }

    /// Re-applies the AutoClaw / DevEco / T3 / Antigravity merges over the
    /// last tokscale payload; called when any input changes so the panel
    /// updates as soon as any side is ready.
    private func rebuildSnapshot() {
        guard let baseJSON else { return }
        snapshot = SnapshotBuilder.build(
            from: baseJSON,
            autoclaw: autoclaw,
            deveco: deveco,
            t3: t3,
            antigravity: antigravity
        )
        // all readers deliver concurrently — hold the debug export until
        // each has landed at least once so no client is missing
        if let inventory = installedAgentInventory,
           inventory.needsCheck(for: snapshot?.agents.map(\.id) ?? []) {
            refreshInstalledAgentsIfNeeded(force: false)
        }
        checkDebugExport()
        recomputeWorking()
    }

    private func checkDebugExport() {
        let readersSettled = autoclawArrived && omp != nil && devecoArrived && t3Arrived && antigravityArrived && installedScanArrived
        ReportExporter.debugExportIfRequested(
            snapshot: readersSettled ? snapshot : nil,
            subscriptions: subscriptions
        )
        if readersSettled {
            DebugSnapshot.captureIfRequested(store: self)
        }
    }

    private func fetchWorkingAgents() {
        // "working now" doesn't need minute precision: refresh it at most
        // every 2 minutes, on top of the (already adaptive) graph cadence
        AutoClawReader.shared.summary { [weak self] summary in
            DispatchQueue.main.async {
                guard let self else { return }
                if summary == nil && self.autoclaw != nil {
                    ZMeterLogger.shared.warning("AutoClaw reader returned nil after previous data", category: "reader", stage: "autoclaw")
                }
                self.autoclaw = summary
                self.autoclawArrived = true
                self.scheduleFlush(needsSnapshotRebuild: true)
            }
        }
        OmpReader.shared.summary { [weak self] summary in
            DispatchQueue.main.async {
                guard let self else { return }
                if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                    print("[ZMeter] omp live models: \(summary.liveModels)")
                }
                self.omp = summary
                self.scheduleFlush()
            }
        }
        T3Reader.shared.summary { [weak self] summary in
            DispatchQueue.main.async {
                guard let self else { return }
                if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                    let merged = summary.daily.values.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.tokens } }
                    print("[ZMeter] t3 hosted: \(summary.hosted.map { "\($0.agentID)/\($0.model ?? "-")" }) "
                        + "merge days: \(summary.daily.count) tokens: \(merged)")
                }
                if summary.daily.isEmpty && summary.hosted.isEmpty,
                   let prev = self.t3, (!prev.daily.isEmpty || !prev.hosted.isEmpty) {
                    ZMeterLogger.shared.warning("T3 reader returned empty summary after previous data", category: "reader", stage: "t3")
                }
                self.t3 = summary
                self.t3Arrived = true
                self.scheduleFlush(needsSnapshotRebuild: true)
            }
        }
        OpenChamberReader.shared.summary { [weak self] summary in
            DispatchQueue.main.async {
                guard let self else { return }
                if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                    print("[ZMeter] openchamber hosted: \(summary.hosted.map { "\($0.agentID)/\($0.model ?? "-")" })")
                }
                self.openchamber = summary
                self.scheduleFlush()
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
                if summary.daily.isEmpty && self.deveco != nil {
                    ZMeterLogger.shared.warning("DevEco reader returned empty summary after previous data", category: "reader", stage: "deveco")
                }
                self.deveco = summary.daily.isEmpty ? nil : summary
                self.devecoArrived = true
                self.scheduleFlush(needsSnapshotRebuild: true)
            }
        }
        AntigravityReader.shared.summary { [weak self] summary in
            DispatchQueue.main.async {
                guard let self else { return }
                if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                    let total = summary.daily.values.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.tokens } }
                    print("[ZMeter] antigravity days: \(summary.daily.count) tokens: \(total) live: \(summary.liveModels)")
                }
                if summary.daily.isEmpty && summary.lastWrite == nil && self.antigravity != nil {
                    ZMeterLogger.shared.warning("Antigravity reader returned empty summary after previous data", category: "reader", stage: "antigravity")
                }
                self.antigravity = summary.daily.isEmpty && summary.lastWrite == nil ? nil : summary
                self.antigravityArrived = true
                self.scheduleFlush(needsSnapshotRebuild: true)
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
                self.scheduleFlush()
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
        if let ag = antigravity {
            let last = [ag.lastActivity, ag.lastWrite].compactMap { $0 }.max()
            if let last, Date().timeIntervalSince(last) < AntigravityReader.activeWindow {
                working.insert(AntigravityReader.clientID)
            }
        }
        for (id, last) in [(T3Reader.clientID, t3?.lastActivity),
                           (OpenChamberReader.clientID, openchamber?.lastActivity)] {
            if let last, Date().timeIntervalSince(last) < T3Reader.activeWindow {
                working.insert(id)
            }
        }
        if !working.isEmpty {
            lastActiveSeen = Date()
        }
        working = working.filter { isAgentInstalled($0) }

        let live = working.map { id -> LiveAgent in
            let agent = snapshot?.agentByID[id]
            // the hour stats only feed the row when the entry names this
            // one client (per-client splits do; a shared-hour fallback
            // from a failed split query must not double count)
            let hourEntry = currentHourByClient[id].flatMap { $0.clients == [id] ? $0 : nil }
            var hour: LiveAgent.HourStat?
            if id == AntigravityReader.clientID {
                let totalTokens = (hourEntry?.tokens ?? 0) + (antigravity?.currentHour?.tokens ?? 0)
                if totalTokens > 0 {
                    hour = LiveAgent.HourStat(
                        tokens: totalTokens,
                        messages: (hourEntry?.messageCount ?? 0) + (antigravity?.currentHour?.messages ?? 0)
                    )
                }
            } else if let entry = hourEntry {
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
            } else if id == AntigravityReader.clientID {
                last = [antigravity?.lastActivity, antigravity?.lastWrite].compactMap { $0 }.max()
            } else if id == T3Reader.clientID {
                last = t3?.lastActivity
            } else if id == OpenChamberReader.clientID {
                last = openchamber?.lastActivity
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
        // host rows describe their attached agents, not today's token
        // leaders: "agent · model" where the host knows a model
        switch id {
        case T3Reader.clientID:
            return (t3?.hosted ?? []).map(\.label)
        case OpenChamberReader.clientID:
            return (openchamber?.hosted ?? []).map(\.label)
        default:
            break
        }
        let ranked = (agent?.models ?? []).filter { $0.tokens > 0 }.map(\.model)
        var current: [String] = []
        if id == OmpReader.clientID, let live = omp?.liveModels, !live.isEmpty {
            // a main session and its advisor reply in turns, so recency
            // order would flip between refreshes; a live model the graph
            // hasn't caught up on yet still shows, after the ranked ones
            let liveSet = Set(live.map(ModelName.canonical))
            current = ranked.filter(liveSet.contains) + liveSet.subtracting(ranked).sorted()
        } else if id == AntigravityReader.clientID, let live = antigravity?.liveModels, !live.isEmpty {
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
                self.applyQuotaFetchResult(result)
                self.onUpdate?()
            }
        }
    }

    func applyQuotaFetchResult(_ result: Result<QuotaFetchResult, Error>, at now: Date = Date()) {
        switch result {
        case .success(let payload):
            let hasFailures = payload.sourceHealth.contains { $0.status == .failed }
            if hasFailures {
                if !payload.quotas.isEmpty {
                    let liveKeys = Set(payload.quotas.map(\.canonicalKey))
                    let retained = quotas.filter { !liveKeys.contains($0.canonicalKey) }
                    self.quotas = payload.quotas + retained
                }
                self.unavailableQuotaProviders = payload.unavailableProviders
                self.quotaHealth = QuotaHealthState(
                    sources: payload.sourceHealth,
                    isStale: true,
                    isDismissed: false
                )
            } else {
                self.quotas = payload.quotas
                self.unavailableQuotaProviders = payload.unavailableProviders
                self.lastSuccessfulQuotaFetch = now
                self.quotaHealth = QuotaHealthState(
                    sources: payload.sourceHealth,
                    isStale: false,
                    isDismissed: false
                )
            }
            if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                if payload.quotas.isEmpty {
                    print("[ZMeter] quota: none")
                } else {
                    for q in payload.quotas {
                        let summary = q.metrics.map { m in
                            let val = m.remainingPercent.map { "\(Int($0.rounded()))%" } ?? (m.remainingLabel ?? "-")
                            return "\(m.label)=\(val)"
                        }.joined(separator: " ")
                        print("[ZMeter] quota \(q.provider): \(summary)")
                    }
                }
                if !payload.unavailableProviders.isEmpty {
                    print("[ZMeter] quota unavailable (omp oauth): \(payload.unavailableProviders.joined(separator: ", "))")
                }
                if hasFailures {
                    print("[ZMeter] quota degraded: \(quotaHealth.failureSummary(chinese: false))")
                }
            }
        case .failure(let error):
            let health: [SourceHealth]
            if let quotaFailure = error as? QuotaFetchFailure {
                health = quotaFailure.sourceHealth
            } else {
                let entry = SourceHealth.failed(source: .tokscale, error: error, at: now)
                health = [entry]
                ZMeterLogger.shared.error(
                    entry.summaryText(chinese: false),
                    category: "quota",
                    stage: "tokscale",
                    code: entry.exitCode,
                    metadata: [
                        "source": QuotaSource.tokscale.rawValue,
                        "category": entry.errorCategory?.rawValue ?? QuotaErrorCategory.unknown.rawValue,
                        "detail": entry.message ?? "",
                    ]
                )
            }
            // Keep previously cached `quotas` visible while marking them stale.
            self.quotaHealth = QuotaHealthState(
                sources: health,
                isStale: true,
                isDismissed: false
            )
            if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                print("[ZMeter] quota fetch failed: \(error)")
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

    func openTUI() {
        let script = """
        tell application "Terminal"
            do script "tokscale tui"
            activate
        end tell
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        try? process.run()
    }
}
