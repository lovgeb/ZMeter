import AppKit
import Combine
import Foundation
import ServiceManagement
import UniformTypeIdentifiers
import ZMeterCore

/// Models `SMAppService.mainApp` registration outcomes independently from
/// usage scan errors (`Store.errorMessage` / `Store.lastError`).
enum LaunchAtLoginState: Equatable, Sendable {
    case enabled
    case disabled
    case requiresApproval
    case failed(String)

    init(serviceStatus: SMAppService.Status) {
        switch serviceStatus {
        case .enabled:
            self = .enabled
        case .requiresApproval:
            self = .requiresApproval
        case .notRegistered, .notFound:
            self = .disabled
        @unknown default:
            self = .disabled
        }
    }

    /// True when user action in Settings / System Settings is needed.
    var needsUserAttention: Bool {
        switch self {
        case .requiresApproval, .failed:
            true
        case .enabled, .disabled:
            false
        }
    }
}

/// Thin abstraction over `SMAppService.mainApp` for deterministic unit tests.
protocol LaunchAtLoginManaging {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
    func openSystemSettingsLoginItems()
}

struct SystemLaunchAtLoginManager: LaunchAtLoginManaging {
    var status: SMAppService.Status {
        SMAppService.mainApp.status
    }

    func register() throws {
        try SMAppService.mainApp.register()
    }

    func unregister() throws {
        try SMAppService.mainApp.unregister()
    }

    func openSystemSettingsLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// Main-thread state shared between the menu bar item and the dashboard UI.
@MainActor
final class Store: ObservableObject {
    struct ExportNotice: Equatable {
        let id = UUID()
        let url: URL
    }

    struct QuotaStatusNotice: Equatable {
        enum Kind: Equatable {
            case success
            case warning
            case error
        }

        let kind: Kind
        let message: String
    }

    static let tokscaleInstallCommand = "npm install -g tokscale"

    @Published var snapshot: UsageSnapshot? {
        didSet { syncStatusBarState() }
    }

    @Published var quotas: [ProviderQuota] = [] {
        didSet { syncStatusBarState() }
    }

    @Published var unavailableQuotaProviders: [String] = []
    @Published var quotaHealth = QuotaHealthState() {
        didSet { syncStatusBarState() }
    }

    @Published var lastSuccessfulQuotaFetch: Date? {
        didSet { syncStatusBarState() }
    }

    @Published var quotaSettings: QuotaDisplaySettings {
        didSet { syncStatusBarState() }
    }

    @Published var statusBarNow = Date() {
        didSet { syncStatusBarState() }
    }

    @Published var showQuotaSettings: Bool = ProcessInfo.processInfo.environment["ZMETER_SETTINGS"] == "1"
    @Published var liveAgents: [LiveAgent] = []
    @Published var installedAgentInventory: InstalledAgentInventory?
    @Published var subscriptions: [String: [AgentSubscription]] {
        didSet {
            periodSubscriptionSummaryCache.invalidate()
            syncStatusBarState()
        }
    }

    @Published var isPopoverOpen = false {
        didSet {
            if isPopoverOpen {
                if !oldValue {
                    requestHourlyBreakdownIfNeeded()
                }
            } else {
                pendingHourlyBreakdown = false
            }
        }
    }

    @Published var loading = false
    @Published var lastError: ScanError? {
        didSet {
            guard !isSyncingError else { return }
            isSyncingError = true
            errorMessage = lastError?.summary
            isSyncingError = false
        }
    }

    @Published var errorMessage: String? {
        didSet {
            guard !isSyncingError else { return }
            isSyncingError = true
            if let message = errorMessage, !message.isEmpty {
                if lastError?.summary != message {
                    lastError = ScanError(
                        kind: .general,
                        title: L("Usage scan failed"),
                        summary: message,
                        remediationCommand: nil,
                        technicalDetails: nil
                    )
                }
            } else {
                lastError = nil
            }
            isSyncingError = false
        }
    }

    @Published var isBinaryMissing: Bool = ProcessInfo.processInfo.environment["ZMETER_SETUP"] == "1"
    @Published var prerequisites: PrerequisiteStatus?
    @Published var isCheckingPrerequisites = false
    @Published var setupNotice: String?
    @Published var apiKeySource: APIKeySource = .none
    @Published var hasKeychainAPIKey = false
    @Published var isTestingAPIKey = false
    @Published var quotaStatusNotice: QuotaStatusNotice?
    @Published var cliInstallPath: String? = CLIInstaller.existingInstallPath()
    @Published var cliInstallNotice: QuotaStatusNotice?
    @Published var portablePreferencesNotice: QuotaStatusNotice?
    @Published var exportNotice: ExportNotice?
    @Published var lastRefresh: Date?
    @Published var launchAtLoginState: LaunchAtLoginState
    @Published var notificationAuthStatus: QuotaNotificationAuthStatus = .notDetermined

    let statusBarState = StatusBarState()
    let periodSubscriptionSummaryCache = PeriodSubscriptionSummaryCache()

    func periodSubscriptionSummary(
        for period: PeriodSnapshot,
        referenceDate: Date? = nil,
        calendar: Calendar? = nil,
        chinese: Bool = prefersChinese
    ) -> PeriodSubscriptionSummary {
        let resolvedCalendar = calendar ?? snapshot?.calendar ?? .current
        let resolvedReferenceDate = referenceDate ?? snapshot?.generatedAt ?? Date()
        return periodSubscriptionSummaryCache.summary(
            subscriptions: subscriptions,
            in: period,
            referenceDate: resolvedReferenceDate,
            calendar: resolvedCalendar,
            chinese: chinese
        )
    }

    /// Convenience boolean reflecting whether Launch at Login is currently active.
    var launchAtLogin: Bool {
        switch launchAtLoginState {
        case .enabled:
            true
        case .disabled, .requiresApproval:
            false
        case .failed:
            launchAtLoginStatusAtFailure == .enabled
        }
    }

    let notificationManager = QuotaNotificationManager()

    private var isSyncingError = false

    private func syncStatusBarState() {
        statusBarState.update(
            snapshot: snapshot,
            quotas: quotas,
            quotaSettings: quotaSettings,
            context: quotaDefaultContext,
            quotaHealth: quotaHealth,
            lastSuccessfulQuotaFetch: lastSuccessfulQuotaFetch,
            statusBarNow: statusBarNow
        )
    }

    /// Dynamic default ranking context derived from configured subscriptions
    /// and recent period attributed token usage.
    var quotaDefaultContext: QuotaDefaultContext {
        let subscribedKeys = Set(subscriptions.keys.map { SubscriptionAttribution.canonicalKey(for: $0) })
        let recentPeriod = snapshot?.period(.month) ?? snapshot?.period(.day)
        var usageByProvider: [String: Int] = [:]
        if let recentPeriod {
            for (providerKey, usage) in recentPeriod.subscriptionUsage where usage.bucket.tokens > 0 {
                usageByProvider[providerKey] = usage.bucket.tokens
            }
        }
        return QuotaDefaultContext(
            subscribedProviderKeys: subscribedKeys,
            providerTokenUsage: usageByProvider
        )
    }

    /// Providers carrying 5h/weekly remaining quota gauges in the menu bar.
    var statusBarQuotas: [ProviderQuota] {
        quotaSettings.resolvedStatusBarQuotas(from: quotas, context: quotaDefaultContext)
    }

    /// Supplementary providers opted into the Today card (strictly excludes status bar providers).
    var todayCardQuotas: [ProviderQuota] {
        quotaSettings.resolvedTodayCardQuotas(from: quotas, context: quotaDefaultContext)
    }

    /// All tracked quota providers across status bar and Today card.
    var activeQuotas: [ProviderQuota] {
        quotaSettings.activeTrackedQuotas(from: quotas, context: quotaDefaultContext)
    }

    /// Primary provider shown on the menu bar when displaying a single ring pair.
    var quota: ProviderQuota? {
        statusBarQuotas.first
    }

    func isAgentInstalled(_ clientID: String) -> Bool {
        installedAgentInventory?.isInstalled(clientID) ?? true
    }

    typealias SnapshotBuildHandler = (
        GraphJSON,
        AutoClawSummary?,
        DevecoSummary?,
        T3Summary?,
        AntigravitySummary?
    ) -> UsageSnapshot

    var onUpdate: (() -> Void)?
    var onOpenSubscriptionLedger: ((Int) -> Void)?

    func openSubscriptionLedger(year: Int? = nil) {
        let resolvedYear = year
            ?? snapshot.map { $0.calendar.component(.year, from: $0.generatedAt) }
            ?? Calendar.current.component(.year, from: Date())
        onOpenSubscriptionLedger?(resolvedYear)
    }

    private let service: TokscaleService
    private let defaults: UserDefaults
    private let installedAgentDetector: InstalledAgentDetector
    private let now: () -> Date
    private let snapshotCache: SnapshotCache
    private let snapshotQueue = DispatchQueue(label: "zmeter.store.snapshot", qos: .utility)
    private let snapshotBuilder: SnapshotBuildHandler
    private let widgetSnapshotStore: WidgetSnapshotStore
    private let widgetReloader: DebouncedWidgetReloader
    private let launchAtLoginManager: LaunchAtLoginManaging
    private var launchAtLoginStatusAtFailure: LaunchAtLoginState?
    private var alertEvaluator = QuotaAlertEvaluator()
    private var inflight = false
    private var quotaInflight = false
    private(set) var hourlyInflight = false
    private var pendingHourlyBreakdown = false
    private var installedScanInflight = false
    private var snapshotRebuildInflight = false
    private var snapshotRevision: UInt64 = 0
    private var appliedSnapshotRevision: UInt64 = 0
    private var lastQuotaFetch: Date?
    private var lastHourlyFetch: Date?
    private var lastHourlyBreakdownFetch: Date?
    private var lastInstalledScan: Date?
    private var baseJSON: GraphJSON?
    private var autoclaw: AutoClawSummary?
    private var omp: OmpSummary?
    private var deveco: DevecoSummary?
    var antigravity: AntigravitySummary?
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
    private var pendingInventoryUpdate = false
    var hasPendingFlush: Bool { flushWorkItem != nil }
    private var wakeObserver: NSObjectProtocol?
    private var dayObserver: NSObjectProtocol?
    var currentHourByClient: [String: HourlyJSON.Entry] = [:]
    /// Hourly activity and per-client breakdown cache window.
    private let hourlyTTL: TimeInterval = 120
    /// Quota comes from a network call; don't hit the provider every token refresh.
    private let quotaTTL: TimeInterval = 300
    /// Minimum interval between deep-link-triggered forced quota fetches.
    private let deepLinkQuotaCooldown: TimeInterval = 60
    /// Re-scan installed apps/CLIs periodically (and instantly when /Applications mtime changes).
    private let installedAgentsTTL: TimeInterval = 300
    /// Refresh `snapshot.json` before `ZMeterCLIOptions.defaultQueryMaxAge` (300s) expires
    /// even when semantic content is unchanged, so idle CLI queries remain cache-fresh.
    static let snapshotCacheHeartbeatInterval: TimeInterval = 240
    private var lastBuiltSnapshotDayKey: String?
    private var lastPersistedCachedSnapshot: CachedSnapshot?
    private var lastPersistedWidgetSnapshot: WidgetSnapshot?

    init(
        service: TokscaleService = TokscaleService(),
        defaults: UserDefaults = ZMeterDefaults.shared,
        installedAgentDetector: InstalledAgentDetector = .shared,
        now: @escaping () -> Date = Date.init,
        snapshotCache: SnapshotCache = .shared,
        snapshotBuilder: @escaping SnapshotBuildHandler = Store.buildDefaultSnapshot,
        widgetSnapshotStore: WidgetSnapshotStore = .shared,
        widgetReloader: DebouncedWidgetReloader? = nil,
        launchAtLoginManager: LaunchAtLoginManaging = SystemLaunchAtLoginManager()
    ) {
        self.service = service
        self.defaults = defaults
        quotaSettings = QuotaDisplayPersistence.load(from: defaults)
        subscriptions = SubscriptionPersistence.load(from: defaults)
        self.installedAgentDetector = installedAgentDetector
        self.now = now
        self.snapshotCache = snapshotCache
        self.snapshotBuilder = snapshotBuilder
        lastActiveSeen = now()
        self.widgetSnapshotStore = widgetSnapshotStore
        self.widgetReloader = widgetReloader ?? DebouncedWidgetReloader()
        self.launchAtLoginManager = launchAtLoginManager
        launchAtLoginState = LaunchAtLoginState(serviceStatus: launchAtLoginManager.status)
        apiKeySource = service.currentAPIKeySource()
        hasKeychainAPIKey = service.hasKeychainAPIKey()
        notificationAuthStatus = notificationManager.authStatus
        notificationManager.onAuthStatusChange = { [weak self] status in
            self?.notificationAuthStatus = status
        }
        syncStatusBarState()
    }

    private nonisolated static func buildDefaultSnapshot(
        from baseJSON: GraphJSON,
        autoclaw: AutoClawSummary?,
        deveco: DevecoSummary?,
        t3: T3Summary?,
        antigravity: AntigravitySummary?
    ) -> UsageSnapshot {
        SnapshotBuilder.build(
            from: baseJSON,
            autoclaw: autoclaw,
            deveco: deveco,
            t3: t3,
            antigravity: antigravity
        )
    }

    deinit {
        refreshTimer?.invalidate()
        readoutCountdownTimer?.invalidate()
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
    private var readoutCountdownTimer: Timer?
    /// While agents were active recently, refresh at the fast cadence;
    /// once the panel has been idle a while, back off 3×.
    private(set) var lastActiveSeen: Date

    /// Starts the self-rescheduling refresh loop. Battery machines refresh
    /// 3× slower than AC, and idle stretches back off another 3×; timers
    /// carry tolerance so the system can coalesce wakeups.
    func startScheduler() {
        lastActiveSeen = now()
        installLifecycleObservers()
        scheduleNextRefresh()
        updateReadoutCountdownTimer()
        refresh(force: true)
    }

    private func updateReadoutCountdownTimer() {
        readoutCountdownTimer?.invalidate()
        readoutCountdownTimer = nil
        guard quotaSettings.readoutMode.showsResetCountdown else { return }
        statusBarNow = Date()
        let timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                statusBarNow = Date()
                onUpdate?()
            }
        }
        timer.tolerance = 5
        readoutCountdownTimer = timer
    }

    private func installLifecycleObservers() {
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, quotaSettings.refreshInterval != .manual else { return }
                    lastActiveSeen = now()
                    scheduleNextRefresh()
                    refresh(force: true)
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
                    guard let self, quotaSettings.refreshInterval != .manual else { return }
                    lastActiveSeen = now()
                    scheduleNextRefresh()
                    refresh(force: true)
                }
            }
        }
    }

    nonisolated static func nextRefreshInterval(
        for interval: RefreshInterval,
        onBattery: Bool,
        isIdle: Bool
    ) -> TimeInterval? {
        switch interval {
        case .manual:
            nil
        case .oneMinute:
            60
        case .fiveMinutes:
            300
        case .fifteenMinutes:
            900
        case .thirtyMinutes:
            1800
        case .auto:
            (onBattery ? 180 : 60) * (isIdle ? 3 : 1)
        }
    }

    private func scheduleNextRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        let isIdle = now().timeIntervalSince(lastActiveSeen) > 600
        guard let interval = Self.nextRefreshInterval(
            for: quotaSettings.refreshInterval,
            onBattery: PowerSource.onBattery(),
            isIdle: isIdle
        ) else {
            return
        }
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                refresh()
                scheduleNextRefresh()
            }
        }
        timer.tolerance = interval * 0.25
        refreshTimer = timer
    }

    func refresh(force: Bool = false) {
        performRefresh(
            forceGraph: force,
            forceQuota: force,
            forceInstalledAgents: force
        )
    }

    func refreshFromDeepLink() {
        let shouldForceQuota: Bool
        if let lastQuotaFetch {
            let elapsed = now().timeIntervalSince(lastQuotaFetch)
            shouldForceQuota = elapsed < 0 || elapsed >= deepLinkQuotaCooldown
        } else {
            shouldForceQuota = true
        }
        performRefresh(
            forceGraph: true,
            forceQuota: shouldForceQuota,
            forceInstalledAgents: false
        )
    }

    private func performRefresh(
        forceGraph: Bool,
        forceQuota: Bool,
        forceInstalledAgents: Bool
    ) {
        if inflight { return }
        if !forceGraph, let lastRefresh, now().timeIntervalSince(lastRefresh) < 15 { return }
        inflight = true
        loading = true
        service.fetchGraph { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                self.inflight = false
                self.loading = false
                switch result {
                case let .success(json):
                    self.applyBaseJSON(json)
                case let .failure(error):
                    if let tokError = error as? TokscaleError, tokError == .binaryNotFound {
                        self.isBinaryMissing = true
                    }
                    self.lastError = ScanError.from(error)
                    let info = QuotaErrorCategory.categorize(error)
                    ZMeterLogger.shared.error(
                        "Graph refresh failed: \(info.message)",
                        category: "graph",
                        stage: "fetch",
                        code: info.exitCode
                    )
                    if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                        print("[ZMeter] error: \(ZMeterLogger.redact(String(describing: error)))")
                    }
                    self.onUpdate?()
                }
            }
        }
        maybeFetchQuota(force: forceQuota)
        fetchWorkingAgents()
        refreshInstalledAgentsIfNeeded(force: forceInstalledAgents)
    }

    func refreshInstalledAgentsIfNeeded(force: Bool = false) {
        let additionalIDs = Set((snapshot?.agents.map(\.id) ?? []) + liveAgents.map(\.id))
        let shouldScan: Bool = {
            if force { return true }
            guard let inventory = installedAgentInventory,
                  let lastInstalledScan,
                  now().timeIntervalSince(lastInstalledScan) < installedAgentsTTL else
            {
                return true
            }
            if installedAgentDetector.applicationsDirectoryChanged(since: inventory) {
                return true
            }
            return inventory.needsCheck(for: additionalIDs)
        }()
        guard shouldScan, !installedScanInflight else { return }
        installedScanInflight = true
        installedAgentDetector.scan(additionalClientIDs: additionalIDs) { [weak self] inventory in
            DispatchQueue.main.async {
                guard let self else { return }
                self.installedScanInflight = false
                self.applyInstalledAgentInventory(inventory)
            }
        }
    }

    func dismissError() {
        lastError = nil
    }

    // MARK: - Setup & Keychain credentials

    func checkPrerequisites(
        forceRefresh: Bool = false,
        completion: ((PrerequisiteStatus) -> Void)? = nil
    ) {
        isCheckingPrerequisites = true
        service.checkPrerequisites(forceRefresh: forceRefresh) { [weak self] status in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isCheckingPrerequisites = false
                self.prerequisites = status
                self.apiKeySource = status.apiKeySource
                self.hasKeychainAPIKey = self.service.hasKeychainAPIKey()
                if status.needsTokscaleSetup {
                    if self.snapshot == nil {
                        self.isBinaryMissing = true
                    }
                } else {
                    self.isBinaryMissing = false
                    self.setupNotice = nil
                }
                completion?(status)
                self.onUpdate?()
            }
        }
    }

    func recheckPrerequisites() {
        setupNotice = nil
        checkPrerequisites(forceRefresh: true) { [weak self] status in
            guard let self else { return }
            if !status.needsTokscaleSetup {
                errorMessage = nil
                refresh(force: true)
            }
        }
    }

    func copyTokscaleInstallCommand() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(Self.tokscaleInstallCommand, forType: .string)
    }

    func installTokscaleInTerminal() {
        runInTerminal(Self.tokscaleInstallCommand)
    }

    func chooseTokscaleBinary() {
        let panel = NSOpenPanel()
        panel.title = L("Choose tokscale Binary")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        let fm = FileManager.default
        if fm.fileExists(atPath: "/opt/homebrew/bin") {
            panel.directoryURL = URL(filePath: "/opt/homebrew/bin", directoryHint: .isDirectory)
        } else if fm.fileExists(atPath: "/usr/local/bin") {
            panel.directoryURL = URL(filePath: "/usr/local/bin", directoryHint: .isDirectory)
        } else {
            panel.directoryURL = fm.homeDirectoryForCurrentUser
        }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        selectCustomTokscaleBinary(at: url.path(percentEncoded: false))
    }

    @discardableResult
    func selectCustomTokscaleBinary(at path: String) -> Bool {
        guard service.setCustomTokscalePath(path) else {
            setupNotice = L("Selected file is not executable")
            return false
        }
        setupNotice = nil
        isBinaryMissing = false
        errorMessage = nil
        checkPrerequisites(forceRefresh: false)
        refresh(force: true)
        return true
    }

    func refreshAPIKeyState() {
        apiKeySource = service.currentAPIKeySource()
        hasKeychainAPIKey = service.hasKeychainAPIKey()
        if let current = prerequisites {
            prerequisites = PrerequisiteStatus(
                tokscalePath: current.tokscalePath,
                hasNpx: current.hasNpx,
                ompPath: current.ompPath,
                apiKeySource: apiKeySource
            )
        }
    }

    func saveAndTestAPIKey(_ rawKey: String) {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard service.saveAPIKeyToKeychain(trimmed) else {
            quotaStatusNotice = QuotaStatusNotice(
                kind: .error,
                message: L("Failed to save API key to Keychain")
            )
            return
        }
        refreshAPIKeyState()
        isTestingAPIKey = true
        quotaStatusNotice = nil
        service.fetchQuota { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isTestingAPIKey = false
                self.lastQuotaFetch = self.now()
                switch result {
                case let .success(payload):
                    self.applyQuotaFetchResult(.success(payload))
                    if payload.quotas.contains(where: { $0.canonicalKey == "z.ai" }) {
                        self.quotaStatusNotice = QuotaStatusNotice(
                            kind: .success,
                            message: L("Connected — live quota updated")
                        )
                    } else {
                        self.quotaStatusNotice = QuotaStatusNotice(
                            kind: .warning,
                            message: L("Key saved — no Z.ai quota returned yet")
                        )
                    }
                case let .failure(error):
                    self.applyQuotaFetchResult(.failure(error))
                    self.quotaStatusNotice = QuotaStatusNotice(
                        kind: .error,
                        message: Self.conciseQuotaErrorMessage(from: error, apiKeySource: self.apiKeySource)
                    )
                }
                self.persistSnapshotCache()
                self.syncWidgetSnapshot()
                self.onUpdate?()
            }
        }
    }

    func clearSavedAPIKey() {
        service.deleteAPIKeyFromKeychain()
        refreshAPIKeyState()
        quotaStatusNotice = nil
        maybeFetchQuota(force: true)
        onUpdate?()
    }

    static func conciseQuotaErrorMessage(
        from error: Error,
        apiKeySource: APIKeySource,
        chinese: Bool = prefersChinese
    ) -> String {
        if let tokError = error as? TokscaleError {
            switch tokError {
            case .binaryNotFound:
                return L("tokscale CLI not found — install it first", chinese: chinese)
            case .invalidOutput:
                return L("Quota check returned unexpected output", chinese: chinese)
            case .outputLimitExceeded:
                return L("Quota check output exceeded safety limit", chinese: chinese)
            case .timedOut:
                return L("Quota request timed out", chinese: chinese)
            case let .executionFailed(code, rawMessage):
                let lower = rawMessage.lowercased()
                let authKeywords = [
                    "401", "403", "unauthorized", "forbidden",
                    "invalid api key", "invalid_api_key", "invalid key",
                    "authentication", "auth failed", "invalid token",
                    "token expired", "api key"
                ]
                if authKeywords.contains(where: { lower.contains($0) }) {
                    return L("Quota authentication failed — check your API key", chinese: chinese)
                }
                if code == -1 || lower.contains("timed out") {
                    return L("Quota request timed out", chinese: chinese)
                }
                if apiKeySource != .none {
                    return L("Quota check failed — verify your API key", chinese: chinese)
                }
                return L("Quota check failed", chinese: chinese)
            }
        }
        return L("Quota check failed", chinese: chinese)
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
            guard let self, exportNotice?.id == notice.id else { return }
            exportNotice = nil
        }
        exportNoticeWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: item)
    }

    func dismissExportNotice() {
        exportNoticeWorkItem?.cancel()
        exportNotice = nil
    }

    func addSubscription(_ item: AgentSubscription, for agentID: String) {
        let id = agentID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !id.isEmpty, item.isValid else { return }
        var list = subscriptions[id, default: []].filter(\.isValid)
        list.append(item)
        subscriptions[id] = list
        SubscriptionPersistence.save(subscriptions, to: defaults)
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
        SubscriptionPersistence.save(subscriptions, to: defaults)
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
        SubscriptionPersistence.save(subscriptions, to: defaults)
    }

    func setStatusBarStyle(_ style: StatusBarQuotaStyle) {
        var next = quotaSettings
        next.setStyle(style)
        applyQuotaSettings(next)
    }

    func setStatusBarRingStyle(_ style: StatusBarRingStyle) {
        var next = quotaSettings
        next.setRingStyle(style)
        applyQuotaSettings(next)
    }

    func setStatusBarReadoutMode(_ mode: StatusBarReadoutMode) {
        var next = quotaSettings
        next.setReadoutMode(mode)
        applyQuotaSettings(next)
    }

    func setStatusBarQuotaOrientation(_ orientation: StatusBarQuotaOrientation) {
        var next = quotaSettings
        next.setQuotaOrientation(orientation)
        applyQuotaSettings(next)
    }

    func setStatusBarProviderStyle(_ style: StatusBarProviderStyle?, forProvider canonicalKey: String) {
        var next = quotaSettings
        next.setProviderStyle(style, forProvider: canonicalKey)
        applyQuotaSettings(next)
    }

    func resetStatusBarProviderStyles() {
        var next = quotaSettings
        next.clearProviderStyles()
        applyQuotaSettings(next)
    }

    func toggleStatusBarProvider(_ canonicalKey: String) {
        var next = quotaSettings
        next.toggleStatusBarProvider(canonicalKey, detected: quotas, context: quotaDefaultContext)
        applyQuotaSettings(next)
    }

    func moveStatusBarProvider(_ canonicalKey: String, offset: Int) {
        var next = quotaSettings
        next.moveStatusBarProvider(canonicalKey, offset: offset, detected: quotas, context: quotaDefaultContext)
        applyQuotaSettings(next)
    }

    func toggleTodayCardProvider(_ canonicalKey: String) {
        var next = quotaSettings
        next.toggleTodayCardProvider(canonicalKey, detected: quotas, context: quotaDefaultContext)
        applyQuotaSettings(next)
    }

    func hideQuotaProvider(_ canonicalKey: String) {
        var next = quotaSettings
        next.hideProvider(canonicalKey)
        applyQuotaSettings(next)
    }

    func unhideQuotaProvider(_ canonicalKey: String) {
        var next = quotaSettings
        next.unhideProvider(canonicalKey)
        applyQuotaSettings(next)
    }

    func unhideAllQuotaProviders() {
        var next = quotaSettings
        next.unhideAllProviders()
        applyQuotaSettings(next)
    }

    func setQuotaAlertsEnabled(_ enabled: Bool) {
        var next = quotaSettings
        next.setAlertsEnabled(enabled)
        applyQuotaSettings(next)
        if enabled {
            notificationManager.requestAuthorizationIfNeeded { [weak self] status in
                self?.notificationAuthStatus = status
            }
        }
    }

    func setQuotaAlertThreshold(_ percent: Int) {
        var next = quotaSettings
        next.setLowThresholdPercent(percent)
        applyQuotaSettings(next)
    }

    func setQuotaAlertNotifyOnReset(_ enabled: Bool) {
        var next = quotaSettings
        next.setNotifyOnReset(enabled)
        applyQuotaSettings(next)
    }

    func setRefreshInterval(_ interval: RefreshInterval) {
        var next = quotaSettings
        next.setRefreshInterval(interval)
        applyQuotaSettings(next)
        scheduleNextRefresh()
    }

    func refreshNotificationAuthorizationStatus() {
        notificationManager.refreshAuthorizationStatus { [weak self] status in
            self?.notificationAuthStatus = status
        }
    }

    func sendTestQuotaNotification() {
        notificationManager.sendTestNotification(thresholdPercent: quotaSettings.lowThresholdPercent)
    }

    func openNotificationSettings() {
        notificationManager.openSystemNotificationSettings()
    }

    private func applyQuotaSettings(_ next: QuotaDisplaySettings) {
        let sanitized = next.sanitized
        guard sanitized != quotaSettings else { return }
        quotaSettings = sanitized
        QuotaDisplayPersistence.save(sanitized, to: defaults)
        updateReadoutCountdownTimer()
        persistSnapshotCache()
        syncWidgetSnapshot()
        onUpdate?()
    }

    func makeWidgetSnapshot(now: Date? = nil) -> WidgetSnapshot {
        let timestamp = now ?? self.now()
        let totals = snapshot.map { snap in
            WidgetTokenTotals(
                todayTokens: snap.today.tokens,
                weekTokens: snap.week.tokens,
                todayInputTokens: snap.today.input,
                todayOutputTokens: snap.today.output,
                todayCacheTokens: snap.today.cacheRead
            )
        }
        let context = quotaDefaultContext
        return WidgetSnapshot(
            generatedAt: timestamp,
            tokenTotals: totals,
            quotas: quotas,
            displaySettings: quotaSettings,
            isQuotaStale: quotaHealth.isDegraded,
            lastSuccessfulQuotaFetch: lastSuccessfulQuotaFetch,
            subscribedProviderKeys: Array(context.subscribedProviderKeys),
            providerTokenUsage: context.providerTokenUsage
        )
    }

    func syncWidgetSnapshot(now: Date? = nil) {
        let widgetSnapshot = makeWidgetSnapshot(now: now)
        if let last = lastPersistedWidgetSnapshot, last.hasSameSemanticContent(as: widgetSnapshot) {
            return
        }
        if widgetSnapshotStore.save(widgetSnapshot) {
            lastPersistedWidgetSnapshot = widgetSnapshot
            widgetReloader.scheduleReload()
        }
    }

    /// Coalesces rapid concurrent reader arrivals within the same refresh
    /// wave into a single rebuild + recompute + UI update pass.
    private func scheduleFlush(
        needsSnapshotRebuild: Bool = false,
        installedInventoryChanged: Bool = false,
        immediate: Bool = false
    ) {
        if needsSnapshotRebuild {
            pendingSnapshotRebuild = true
        }
        if installedInventoryChanged {
            pendingInventoryUpdate = true
        }
        if immediate || (pendingSnapshotRebuild && snapshot == nil && !snapshotRebuildInflight) {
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

    func flushUpdates() {
        flushWorkItem?.cancel()
        flushWorkItem = nil
        let inventoryChanged = pendingInventoryUpdate
        pendingInventoryUpdate = false
        if pendingSnapshotRebuild {
            if !snapshotRebuildInflight {
                if inventoryChanged {
                    pendingInventoryUpdate = true
                }
                startSnapshotRebuild()
                return
            }
            recomputeWorking()
            persistSnapshotCache()
            checkDebugExport()
            syncWidgetSnapshot()
            if inventoryChanged {
                onUpdate?()
            }
        } else {
            checkDebugExport()
            recomputeWorking()
            persistSnapshotCache()
            syncWidgetSnapshot()
            if inventoryChanged {
                onUpdate?()
            }
        }
    }

    /// Re-applies the AutoClaw / DevEco / T3 / Antigravity merges over the
    /// last tokscale payload on a serial background queue; single-flight
    /// coalescing guarantees at most one build runs at a time and any inputs
    /// arriving mid-build trigger one coalesced follow-up pass.
    private func startSnapshotRebuild() {
        guard !snapshotRebuildInflight else { return }
        guard let baseJSON else {
            pendingSnapshotRebuild = false
            let inventoryChanged = pendingInventoryUpdate
            pendingInventoryUpdate = false
            recomputeWorking()
            checkDebugExport()
            if inventoryChanged {
                onUpdate?()
            }
            return
        }
        pendingSnapshotRebuild = false
        snapshotRebuildInflight = true
        snapshotRevision &+= 1
        let revision = snapshotRevision
        let buildDayKey = localDayKey(for: now())
        let autoclaw = autoclaw
        let deveco = deveco
        let t3 = t3
        let antigravity = antigravity
        let builder = snapshotBuilder

        snapshotQueue.async { [weak self] in
            let built = builder(baseJSON, autoclaw, deveco, t3, antigravity)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                completeSnapshotRebuild(built, revision: revision, dayKey: buildDayKey)
            }
        }
    }

    private func completeSnapshotRebuild(_ built: UsageSnapshot, revision: UInt64, dayKey: String) {
        snapshotRebuildInflight = false
        let applied = applyBuiltSnapshot(built, revision: revision, dayKey: dayKey)
        let inventoryChanged = pendingInventoryUpdate
        pendingInventoryUpdate = false
        if pendingSnapshotRebuild {
            flushWorkItem?.cancel()
            flushWorkItem = nil
            startSnapshotRebuild()
        }
        checkDebugExport()
        if applied {
            persistSnapshotCache()
            syncWidgetSnapshot()
        }
        if applied || inventoryChanged {
            onUpdate?()
        }
    }

    @discardableResult
    func applyBuiltSnapshot(_ built: UsageSnapshot, revision: UInt64, dayKey: String? = nil) -> Bool {
        guard revision > appliedSnapshotRevision else { return false }
        appliedSnapshotRevision = revision
        lastBuiltSnapshotDayKey = dayKey ?? localDayKey(for: now(), calendar: built.calendar)
        snapshot = built
        if let inventory = installedAgentInventory,
           inventory.needsCheck(for: built.agents.map(\.id))
        {
            refreshInstalledAgentsIfNeeded(force: false)
        }
        recomputeWorking()
        if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
            let agentSummary = built.agents
                .map { "\($0.id)=\($0.today.tokens)" }
                .joined(separator: " ")
            print("[ZMeter] today total=\(built.today.tokens) "
                + "week=\(built.week.tokens) month=\(built.month.tokens) "
                + "all=\(built.all.tokens) agents: \(agentSummary)")
        }
        return true
    }

    private func localDayKey(for date: Date, calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0
        )
    }

    private func hasCalendarDayChanged(at date: Date) -> Bool {
        guard let lastBuiltSnapshotDayKey else { return false }
        let calendar = snapshot?.calendar ?? .current
        return localDayKey(for: date, calendar: calendar) != lastBuiltSnapshotDayKey
    }

    private func hasExpiredLiveAgent(
        id: String,
        lastTimestamp: Date?,
        activeWindow: TimeInterval
    ) -> Bool {
        guard currentHourByClient[id] == nil, liveAgents.contains(where: { $0.id == id }) else { return false }
        guard let lastTimestamp else { return true }
        return Date().timeIntervalSince(lastTimestamp) >= activeWindow
    }

    private func hasAnyExpiredLiveAgent() -> Bool {
        guard !liveAgents.isEmpty else { return false }
        let autoclawLast = [autoclaw?.lastActivity, autoclaw?.lastWrite].compactMap { $0 }.max()
        let antigravityLast = [antigravity?.lastActivity, antigravity?.lastWrite].compactMap { $0 }.max()
        return hasExpiredLiveAgent(
            id: AutoClawReader.clientID,
            lastTimestamp: autoclawLast,
            activeWindow: AutoClawReader.activeWindow
        ) || hasExpiredLiveAgent(
            id: DevecoReader.clientID,
            lastTimestamp: deveco?.lastActivity,
            activeWindow: DevecoReader.activeWindow
        ) || hasExpiredLiveAgent(
            id: AntigravityReader.clientID,
            lastTimestamp: antigravityLast,
            activeWindow: AntigravityReader.activeWindow
        ) || hasExpiredLiveAgent(
            id: T3Reader.clientID,
            lastTimestamp: t3?.lastActivity,
            activeWindow: T3Reader.activeWindow
        ) || hasExpiredLiveAgent(
            id: OpenChamberReader.clientID,
            lastTimestamp: openchamber?.lastActivity,
            activeWindow: T3Reader.activeWindow
        )
    }

    private func touchLastActiveSeenIfActive(lastTimestamp: Date?, activeWindow: TimeInterval) {
        if let lastTimestamp, Date().timeIntervalSince(lastTimestamp) < activeWindow {
            lastActiveSeen = now()
        }
    }

    func applyBaseJSON(_ json: GraphJSON) {
        let currentTime = now()
        let jsonChanged = baseJSON != json
        let needsSnapshot = snapshot == nil && !snapshotRebuildInflight
        let dayChanged = hasCalendarDayChanged(at: currentTime)
        let hadErrorState = errorMessage != nil || lastError != nil || isBinaryMissing || setupNotice != nil

        baseJSON = json
        errorMessage = nil
        isBinaryMissing = false
        setupNotice = nil
        lastRefresh = currentTime

        if jsonChanged || needsSnapshot || dayChanged {
            scheduleFlush(needsSnapshotRebuild: true)
        } else {
            persistSnapshotCache(at: currentTime)
            if hadErrorState {
                onUpdate?()
            }
        }
    }

    func applyAutoClawSummary(_ summary: AutoClawSummary) {
        let previous = autoclaw
        let firstArrival = !autoclawArrived
        autoclaw = summary
        autoclawArrived = true

        let dailyChanged = (previous?.daily ?? [:]) != summary.daily
        let workingChanged = previous?.lastActivity != summary.lastActivity
            || previous?.lastWrite != summary.lastWrite
            || previous?.currentHour != summary.currentHour
        let lastTimestamp = [summary.lastActivity, summary.lastWrite].compactMap { $0 }.max()
        let expired = hasExpiredLiveAgent(
            id: AutoClawReader.clientID,
            lastTimestamp: lastTimestamp,
            activeWindow: AutoClawReader.activeWindow
        )

        if dailyChanged {
            scheduleFlush(needsSnapshotRebuild: true)
        } else if workingChanged || expired {
            scheduleFlush()
        } else {
            touchLastActiveSeenIfActive(lastTimestamp: lastTimestamp, activeWindow: AutoClawReader.activeWindow)
            if firstArrival {
                checkDebugExport()
            }
        }
    }

    func applyOmpSummary(_ summary: OmpSummary) {
        let firstArrival = omp == nil
        let previousModels = omp?.liveModels ?? []
        omp = summary

        if previousModels != summary.liveModels {
            scheduleFlush()
        } else if firstArrival {
            checkDebugExport()
        }
    }

    func applyT3Summary(_ summary: T3Summary) {
        let previous = t3
        let firstArrival = !t3Arrived
        t3 = summary
        t3Arrived = true

        let dailyChanged = (previous?.daily ?? [:]) != summary.daily
        let workingChanged = (previous?.hosted ?? []) != summary.hosted
        let expired = hasExpiredLiveAgent(
            id: T3Reader.clientID,
            lastTimestamp: summary.lastActivity,
            activeWindow: T3Reader.activeWindow
        )

        if dailyChanged {
            scheduleFlush(needsSnapshotRebuild: true)
        } else if workingChanged || expired {
            scheduleFlush()
        } else {
            touchLastActiveSeenIfActive(lastTimestamp: summary.lastActivity, activeWindow: T3Reader.activeWindow)
            if firstArrival {
                checkDebugExport()
            }
        }
    }

    func applyOpenChamberSummary(_ summary: OpenChamberSummary) {
        let previous = openchamber
        openchamber = summary

        let workingChanged = (previous?.hosted ?? []) != summary.hosted
        let expired = hasExpiredLiveAgent(
            id: OpenChamberReader.clientID,
            lastTimestamp: summary.lastActivity,
            activeWindow: T3Reader.activeWindow
        )

        if workingChanged || expired {
            scheduleFlush()
        } else {
            touchLastActiveSeenIfActive(lastTimestamp: summary.lastActivity, activeWindow: T3Reader.activeWindow)
        }
    }

    func applyDevecoSummary(_ summary: DevecoSummary) {
        let previous = deveco
        let firstArrival = !devecoArrived
        let normalized: DevecoSummary? = summary.daily.isEmpty ? nil : summary
        deveco = normalized
        devecoArrived = true

        let dailyChanged = (previous?.daily ?? [:]) != (normalized?.daily ?? [:])
        let workingChanged = previous?.lastActivity != normalized?.lastActivity
        let expired = hasExpiredLiveAgent(
            id: DevecoReader.clientID,
            lastTimestamp: normalized?.lastActivity,
            activeWindow: DevecoReader.activeWindow
        )

        if dailyChanged {
            scheduleFlush(needsSnapshotRebuild: true)
        } else if workingChanged || expired {
            scheduleFlush()
        } else {
            touchLastActiveSeenIfActive(
                lastTimestamp: normalized?.lastActivity,
                activeWindow: DevecoReader.activeWindow
            )
            if firstArrival {
                checkDebugExport()
            }
        }
    }

    func applyAntigravitySummary(_ summary: AntigravitySummary) {
        let previous = antigravity
        let firstArrival = !antigravityArrived
        let normalized: AntigravitySummary? = summary.daily.isEmpty && summary.lastWrite == nil ? nil : summary
        antigravity = normalized
        antigravityArrived = true

        let dailyChanged = (previous?.daily ?? [:]) != (normalized?.daily ?? [:])
        let workingChanged = previous?.lastActivity != normalized?.lastActivity
            || previous?.lastWrite != normalized?.lastWrite
            || previous?.currentHour != normalized?.currentHour
            || (previous?.liveModels ?? []) != (normalized?.liveModels ?? [])
        let lastTimestamp = [normalized?.lastActivity, normalized?.lastWrite].compactMap { $0 }.max()
        let expired = hasExpiredLiveAgent(
            id: AntigravityReader.clientID,
            lastTimestamp: lastTimestamp,
            activeWindow: AntigravityReader.activeWindow
        )

        if dailyChanged {
            scheduleFlush(needsSnapshotRebuild: true)
        } else if workingChanged || expired {
            scheduleFlush()
        } else {
            touchLastActiveSeenIfActive(lastTimestamp: lastTimestamp, activeWindow: AntigravityReader.activeWindow)
            if firstArrival {
                checkDebugExport()
            }
        }
    }

    func applyInstalledAgentInventory(_ inventory: InstalledAgentInventory, force: Bool = false) {
        installedScanArrived = true
        lastInstalledScan = now()
        let changed = installedAgentInventory != inventory
        if force || changed {
            AgentIcon.invalidateInstalledAppsCache()
            installedAgentInventory = inventory
            let prewarmIDs = Array(
                Set((snapshot?.agents.map(\.id) ?? []) + liveAgents.map(\.id) + Array(subscriptions.keys))
            )
            AgentIcon.prewarm(clientIDs: prewarmIDs)
            if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                let installed = inventory.installedKnownIDs.sorted().joined(separator: ", ")
                print("[ZMeter] installed agents: \(installed)")
            }
            scheduleFlush(installedInventoryChanged: changed)
        } else {
            checkDebugExport()
        }
    }

    var isDebugExportReady: Bool {
        let readersSettled = autoclawArrived && omp != nil && devecoArrived && t3Arrived && antigravityArrived &&
            installedScanArrived
        return readersSettled && !snapshotRebuildInflight && !pendingSnapshotRebuild
    }

    private func checkDebugExport() {
        #if DEBUG
            let ready = isDebugExportReady
            ReportExporter.debugExportIfRequested(
                snapshot: ready ? snapshot : nil,
                subscriptions: subscriptions
            )
            if ready {
                DebugSnapshot.captureIfRequested(store: self)
            }
        #endif
    }

    private func fetchWorkingAgents() {
        // "working now" doesn't need minute precision: refresh it at most
        // every 2 minutes, on top of the (already adaptive) graph cadence
        AutoClawReader.shared.summary { [weak self] summary in
            DispatchQueue.main.async {
                guard let self else { return }
                if summary.daily.isEmpty, summary.lastWrite == nil,
                   let prev = self.autoclaw, !prev.daily.isEmpty || prev.lastWrite != nil
                {
                    ZMeterLogger.shared.warning(
                        "AutoClaw reader returned empty summary after previous data",
                        category: "reader",
                        stage: "autoclaw"
                    )
                }
                self.applyAutoClawSummary(summary)
            }
        }
        OmpReader.shared.summary { [weak self] summary in
            DispatchQueue.main.async {
                guard let self else { return }
                if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                    print("[ZMeter] omp live models: \(summary.liveModels)")
                }
                self.applyOmpSummary(summary)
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
                if summary.daily.isEmpty, summary.hosted.isEmpty,
                   let prev = self.t3, !prev.daily.isEmpty || !prev.hosted.isEmpty
                {
                    ZMeterLogger.shared.warning(
                        "T3 reader returned empty summary after previous data",
                        category: "reader",
                        stage: "t3"
                    )
                }
                self.applyT3Summary(summary)
            }
        }
        OpenChamberReader.shared.summary { [weak self] summary in
            DispatchQueue.main.async {
                guard let self else { return }
                if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                    print("[ZMeter] openchamber hosted: \(summary.hosted.map { "\($0.agentID)/\($0.model ?? "-")" })")
                }
                self.applyOpenChamberSummary(summary)
            }
        }
        DevecoReader.shared.summary { [weak self] summary in
            DispatchQueue.main.async {
                guard let self else { return }
                if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                    let models = Set(summary.daily.values.flatMap(\.keys)).sorted()
                    print("[ZMeter] deveco days: \(summary.daily.count) models: \(models) "
                        + "today: \(summary.daily.values.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.tokens } })")
                }
                if summary.daily.isEmpty, self.deveco != nil {
                    ZMeterLogger.shared.warning(
                        "DevEco reader returned empty summary after previous data",
                        category: "reader",
                        stage: "deveco"
                    )
                }
                self.applyDevecoSummary(summary)
            }
        }
        AntigravityReader.shared.summary { [weak self] summary in
            DispatchQueue.main.async {
                guard let self else { return }
                if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                    let total = summary.daily.values.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.tokens } }
                    print(
                        "[ZMeter] antigravity days: \(summary.daily.count) tokens: \(total) live: \(summary.liveModels)"
                    )
                }
                if summary.daily.isEmpty, summary.lastWrite == nil, self.antigravity != nil {
                    ZMeterLogger.shared.warning(
                        "Antigravity reader returned empty summary after previous data",
                        category: "reader",
                        stage: "antigravity"
                    )
                }
                self.applyAntigravitySummary(summary)
            }
        }
        fetchHourlyActivityIfNeeded()
    }

    private var unsplitHourlyClients: [String] {
        currentHourByClient.values.first { $0.clients.count > 1 }?.clients ?? []
    }

    func fetchHourlyActivityIfNeeded() {
        guard !hourlyInflight else { return }
        if let lastHourlyFetch, now().timeIntervalSince(lastHourlyFetch) < hourlyTTL { return }
        let includeBreakdown = isPopoverOpen
        hourlyInflight = true
        service.fetchCurrentHour(includePerClientBreakdown: includeBreakdown) { [weak self] entries in
            DispatchQueue.main.async {
                self?.completeHourlyFetch(entries, includedBreakdown: includeBreakdown)
            }
        }
    }

    func requestHourlyBreakdownIfNeeded() {
        guard isPopoverOpen else { return }
        if hourlyInflight {
            pendingHourlyBreakdown = true
            return
        }
        let clients = unsplitHourlyClients
        guard clients.count > 1 else { return }
        let currentTime = now()
        if let lastHourlyBreakdownFetch, currentTime.timeIntervalSince(lastHourlyBreakdownFetch) < hourlyTTL {
            return
        }
        hourlyInflight = true
        if let lastHourlyFetch, currentTime.timeIntervalSince(lastHourlyFetch) < hourlyTTL {
            service.fetchCurrentHourBreakdown(for: clients) { [weak self] entries in
                DispatchQueue.main.async {
                    self?.completeHourlyBreakdown(entries)
                }
            }
        } else {
            service.fetchCurrentHour(includePerClientBreakdown: true) { [weak self] entries in
                DispatchQueue.main.async {
                    self?.completeHourlyFetch(entries, includedBreakdown: true)
                }
            }
        }
    }

    private func completeHourlyFetch(_ entries: [HourlyJSON.Entry], includedBreakdown: Bool) {
        hourlyInflight = false
        let finishedAt = now()
        lastHourlyFetch = finishedAt
        let updated = Dictionary(
            entries.flatMap { entry in entry.clients.map { ($0, entry) } },
            uniquingKeysWith: { first, _ in first }
        )
        let changed = currentHourByClient != updated
        currentHourByClient = updated
        if includedBreakdown, entries.count > 1, entries.allSatisfy({ $0.clients.count == 1 }) {
            lastHourlyBreakdownFetch = finishedAt
        }
        if changed || hasAnyExpiredLiveAgent() {
            scheduleFlush()
        } else if !currentHourByClient.isEmpty {
            lastActiveSeen = finishedAt
        }
        if pendingHourlyBreakdown {
            pendingHourlyBreakdown = false
            if isPopoverOpen {
                requestHourlyBreakdownIfNeeded()
            }
        }
    }

    private func completeHourlyBreakdown(_ entries: [HourlyJSON.Entry]) {
        hourlyInflight = false
        let finishedAt = now()
        if let activeHour = entries.first?.hour {
            var updated = currentHourByClient.filter { $0.value.hour == activeHour }
            for entry in entries {
                for client in entry.clients {
                    updated[client] = entry
                }
            }
            let changed = currentHourByClient != updated
            currentHourByClient = updated
            lastHourlyBreakdownFetch = finishedAt
            if changed || hasAnyExpiredLiveAgent() {
                scheduleFlush()
            } else if !currentHourByClient.isEmpty {
                lastActiveSeen = finishedAt
            }
        }
        pendingHourlyBreakdown = false
    }

    /// Working now = token activity in the current hour (hourly), OR an
    /// AutoClaw run / DevEco activity within the active window. The set
    /// feeds both the working-now card and the energy backoff
    /// (lastActiveSeen).
    func recomputeWorking() {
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
           Date().timeIntervalSince(last) < DevecoReader.activeWindow
        {
            working.insert(DevecoReader.clientID)
        }
        if let ag = antigravity {
            let last = [ag.lastActivity, ag.lastWrite].compactMap { $0 }.max()
            if let last, Date().timeIntervalSince(last) < AntigravityReader.activeWindow {
                working.insert(AntigravityReader.clientID)
            }
        }
        for (id, last) in [(T3Reader.clientID, t3?.lastActivity),
                           (OpenChamberReader.clientID, openchamber?.lastActivity)]
        {
            if let last, Date().timeIntervalSince(last) < T3Reader.activeWindow {
                working.insert(id)
            }
        }
        if !working.isEmpty {
            lastActiveSeen = now()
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
                let agHour = antigravity?.currentHour
                let totalTokens = (hourEntry?.tokens ?? 0).addingSaturating(agHour?.tokens ?? 0)
                if totalTokens > 0 {
                    let entryMessages = hourEntry?.messageCount ?? 0
                    let totalMessages = entryMessages.addingSaturating(agHour?.messages ?? 0)
                    hour = LiveAgent.HourStat(tokens: totalTokens, messages: totalMessages)
                }
            } else if let entry = hourEntry {
                hour = LiveAgent.HourStat(
                    tokens: entry.tokens,
                    messages: entry.messageCount ?? 0
                )
            } else if id == AutoClawReader.clientID,
                      let current = autoclaw?.currentHour, current.tokens > 0
            {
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
        if !force, let lastQuotaFetch, now().timeIntervalSince(lastQuotaFetch) < quotaTTL { return }
        quotaInflight = true
        service.fetchQuota { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                self.quotaInflight = false
                self.lastQuotaFetch = self.now()
                self.refreshAPIKeyState()
                self.applyQuotaFetchResult(result)
                switch result {
                case let .success(payload):
                    if !payload.quotas.isEmpty, self.quotaStatusNotice?.kind == .error {
                        self.quotaStatusNotice = nil
                    }
                case let .failure(error):
                    let underlying = (error as? QuotaFetchFailure)?.underlying ?? error
                    let isMissingBinary = (underlying as? TokscaleError) == .binaryNotFound
                    if self.apiKeySource != .none || !isMissingBinary {
                        self.quotaStatusNotice = QuotaStatusNotice(
                            kind: .error,
                            message: Self.conciseQuotaErrorMessage(from: underlying, apiKeySource: self.apiKeySource)
                        )
                    }
                }
                self.persistSnapshotCache()
                self.syncWidgetSnapshot()
                self.onUpdate?()
            }
        }
    }

    func persistSnapshotCache(at now: Date? = nil) {
        guard snapshot != nil || !quotas.isEmpty else { return }
        let timestamp = now ?? self.now()
        let cached = CachedSnapshot.from(
            snapshot: snapshot,
            quotas: quotas,
            quotaUpdatedAt: lastSuccessfulQuotaFetch,
            isQuotaStale: quotaHealth.isDegraded,
            liveAgents: liveAgents,
            statusBarProviderKeys: statusBarQuotas.map(\.canonicalKey),
            generatedAt: timestamp
        )
        if let last = lastPersistedCachedSnapshot, last.hasSameSemanticContent(as: cached) {
            let elapsed = timestamp.timeIntervalSince(last.generatedAt)
            if elapsed >= 0, elapsed < Self.snapshotCacheHeartbeatInterval {
                return
            }
        }
        lastPersistedCachedSnapshot = cached
        snapshotCache.writeAsync(cached)
    }

    func refreshCLIInstallPath() {
        cliInstallPath = CLIInstaller.existingInstallPath()
    }

    @discardableResult
    func installCLI() -> Result<CLIInstallResult, Error> {
        do {
            let result = try CLIInstaller.installBundledCLI()
            cliInstallPath = result.destinationPath
            cliInstallNotice = QuotaStatusNotice(
                kind: .success,
                message: String(format: L("CLI installed at %@"), result.destinationPath)
            )
            return .success(result)
        } catch {
            cliInstallNotice = QuotaStatusNotice(
                kind: .error,
                message: error.localizedDescription
            )
            return .failure(error)
        }
    }

    func exportPortablePreferences() {
        guard let url = ExportPipeline.savePanel(
            name: PortablePreferencesStore.defaultFileName,
            type: .json
        ) else { return }
        _ = exportPortablePreferences(to: url)
    }

    @discardableResult
    func exportPortablePreferences(to url: URL) -> Result<PortablePreferencesBundle, Error> {
        do {
            let bundle = try PortablePreferencesStore.exportToFile(at: url, from: defaults)
            portablePreferencesNotice = QuotaStatusNotice(
                kind: .success,
                message: String(format: L("Exported to %@"), url.lastPathComponent)
            )
            return .success(bundle)
        } catch {
            portablePreferencesNotice = QuotaStatusNotice(
                kind: .error,
                message: ZMeterLogger.redact(error.localizedDescription)
            )
            return .failure(error)
        }
    }

    func importPortablePreferences() {
        let panel = NSOpenPanel()
        panel.title = L("Import Portable Preferences")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        _ = importPortablePreferences(from: url)
    }

    @discardableResult
    func importPortablePreferences(from url: URL) -> Result<PortablePreferencesBundle, Error> {
        do {
            let bundle = try PortablePreferencesStore.importFromFile(at: url, into: defaults)
            quotaSettings = QuotaDisplayPersistence.load(from: defaults)
            subscriptions = SubscriptionPersistence.load(from: defaults)
            scheduleNextRefresh()
            updateReadoutCountdownTimer()
            persistSnapshotCache()
            syncWidgetSnapshot()
            onUpdate?()
            portablePreferencesNotice = QuotaStatusNotice(
                kind: .success,
                message: String(format: L("Imported from %@"), url.lastPathComponent)
            )
            return .success(bundle)
        } catch {
            portablePreferencesNotice = QuotaStatusNotice(
                kind: .error,
                message: ZMeterLogger.redact(error.localizedDescription)
            )
            return .failure(error)
        }
    }

    func applyQuotaFetchResult(_ result: Result<QuotaFetchResult, Error>, at now: Date = Date()) {
        switch result {
        case let .success(payload):
            let hasFailures = payload.sourceHealth.contains { $0.status == .failed }
            if hasFailures {
                if !payload.quotas.isEmpty {
                    let liveKeys = Set(payload.quotas.map(\.canonicalKey))
                    let retained = quotas.filter { !liveKeys.contains($0.canonicalKey) }
                    quotas = payload.quotas + retained
                }
                unavailableQuotaProviders = payload.unavailableProviders
                quotaHealth = QuotaHealthState(
                    sources: payload.sourceHealth,
                    isStale: true,
                    isDismissed: false
                )
            } else {
                quotas = payload.quotas
                unavailableQuotaProviders = payload.unavailableProviders
                lastSuccessfulQuotaFetch = now
                quotaHealth = QuotaHealthState(
                    sources: payload.sourceHealth,
                    isStale: false,
                    isDismissed: false
                )
            }
            evaluateAndDeliverAlerts(now: now)
            if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                if payload.quotas.isEmpty {
                    print("[ZMeter] quota: none")
                } else {
                    for q in payload.quotas {
                        let summary = q.metrics.map { m in
                            let val = m.remainingPercent
                                .flatMap(SafeNumerics.clampedRoundedPercent)
                                .map { "\($0)%" } ?? (m.remainingLabel ?? "-")
                            return "\(m.label)=\(val)"
                        }.joined(separator: " ")
                        print("[ZMeter] quota \(q.provider): \(summary)")
                    }
                }
                if !payload.unavailableProviders.isEmpty {
                    print(
                        "[ZMeter] quota unavailable (omp oauth): \(payload.unavailableProviders.joined(separator: ", "))"
                    )
                }
                if hasFailures {
                    print("[ZMeter] quota degraded: \(quotaHealth.failureSummary(chinese: false))")
                }
            }
        case let .failure(error):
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
                        "detail": entry.message ?? ""
                    ]
                )
            }
            // Keep previously cached `quotas` visible while marking them stale.
            quotaHealth = QuotaHealthState(
                sources: health,
                isStale: true,
                isDismissed: false
            )
            if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                print("[ZMeter] quota fetch failed: \(ZMeterLogger.redact(String(describing: error)))")
            }
        }
    }

    private func evaluateAndDeliverAlerts(now: Date) {
        let events = alertEvaluator.evaluate(
            quotas: activeQuotas,
            settings: quotaSettings,
            now: now
        )
        for event in events {
            notificationManager.deliver(event)
        }
    }

    func toggleLaunchAtLogin() {
        do {
            if launchAtLoginManager.status == .enabled {
                try launchAtLoginManager.unregister()
            } else {
                try launchAtLoginManager.register()
            }
            launchAtLoginStatusAtFailure = nil
            launchAtLoginState = LaunchAtLoginState(serviceStatus: launchAtLoginManager.status)
        } catch {
            launchAtLoginStatusAtFailure = LaunchAtLoginState(serviceStatus: launchAtLoginManager.status)
            launchAtLoginState = .failed(error.localizedDescription)
            ZMeterLogger.shared.error(
                "Launch at Login update failed: \(error.localizedDescription)",
                category: "settings",
                stage: "launchAtLogin"
            )
        }
    }

    func refreshLaunchAtLoginStatus() {
        let liveState = LaunchAtLoginState(serviceStatus: launchAtLoginManager.status)
        if case .failed = launchAtLoginState {
            if let prior = launchAtLoginStatusAtFailure {
                if liveState != prior {
                    launchAtLoginStatusAtFailure = nil
                    launchAtLoginState = liveState
                }
            } else if liveState == .enabled {
                launchAtLoginState = liveState
            }
            return
        }
        launchAtLoginStatusAtFailure = nil
        if launchAtLoginState != liveState {
            launchAtLoginState = liveState
        }
    }

    func openLoginItemsSettings() {
        launchAtLoginManager.openSystemSettingsLoginItems()
    }

    func dismissLaunchAtLoginError() {
        launchAtLoginStatusAtFailure = nil
        launchAtLoginState = LaunchAtLoginState(serviceStatus: launchAtLoginManager.status)
    }

    func openTUI() {
        runInTerminal("tokscale tui")
    }

    private func runInTerminal(_ command: String) {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        tell application "Terminal"
            do script "\(escaped)"
            activate
        end tell
        """
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        try? process.run()
    }
}
