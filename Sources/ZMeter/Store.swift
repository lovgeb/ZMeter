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
protocol LaunchAtLoginManaging: Sendable {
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

enum ExportNoticeDestination: Equatable {
    case file(URL)
    case clipboard(String)
}

/// Main-thread state shared between the menu bar item and the dashboard UI.
@MainActor
final class Store: ObservableObject {
    struct ExportNotice: Equatable {
        let id: UUID
        let destination: ExportNoticeDestination
        let detail: String?

        var url: URL? {
            if case let .file(url) = destination { return url }
            return nil
        }

        init(id: UUID = UUID(), url: URL, detail: String? = nil) {
            self.id = id
            destination = .file(url)
            self.detail = detail
        }

        init(id: UUID = UUID(), copiedLabel: String, detail: String? = nil) {
            self.id = id
            destination = .clipboard(copiedLabel)
            self.detail = detail
        }
    }

    struct QuotaStatusNotice: Equatable {
        enum Kind: Equatable {
            case success
            case info
            case warning
            case error
        }

        let kind: Kind
        let message: String
    }

    struct PortablePreferencesNotice: Equatable {
        let id: UUID
        let kind: QuotaStatusNotice.Kind
        let message: String
        let canUndo: Bool

        init(
            id: UUID = UUID(),
            kind: QuotaStatusNotice.Kind,
            message: String,
            canUndo: Bool = false
        ) {
            self.id = id
            self.kind = kind
            self.message = message
            self.canUndo = canUndo
        }
    }

    static let tokscaleInstallCommand = "npm install -g tokscale"

    let usageStore: UsageStore
    let quotaStore: QuotaStore
    let liveActivityStore: LiveActivityStore
    let subscriptionStore: SubscriptionStore
    let sessionExplorerStore: SessionExplorerStore
    let settingsStore: SettingsStore

    // MARK: - UsageStore Forwarding Accessors

    var snapshot: UsageSnapshot? {
        get { usageStore.snapshot }
        set { usageStore.snapshot = newValue }
    }

    var loading: Bool {
        get { usageStore.loading }
        set { usageStore.loading = newValue }
    }

    var lastRefresh: Date? {
        get { usageStore.lastRefresh }
        set { usageStore.lastRefresh = newValue }
    }

    var lastError: ScanError? {
        get { usageStore.lastError }
        set { usageStore.lastError = newValue }
    }

    var errorMessage: String? {
        get { usageStore.errorMessage }
        set { usageStore.errorMessage = newValue }
    }

    var localPricingResolver: LocalPricingResolver {
        get { usageStore.localPricingResolver }
        set { usageStore.localPricingResolver = newValue }
    }

    var exchangeRates: ExchangeRateTable {
        get { usageStore.exchangeRates }
        set { usageStore.exchangeRates = newValue }
    }

    var isRefreshingExchangeRates: Bool {
        get { usageStore.isRefreshingExchangeRates }
        set { usageStore.isRefreshingExchangeRates = newValue }
    }

    var exportNotice: ExportNotice? {
        get { usageStore.exportNotice }
        set { usageStore.exportNotice = newValue }
    }

    private(set) var isExporting: Bool {
        get { usageStore.isExporting }
        set { usageStore.isExporting = newValue }
    }

    // MARK: - QuotaStore Forwarding Accessors

    var quotas: [ProviderQuota] {
        get { quotaStore.quotas }
        set { quotaStore.quotas = newValue }
    }

    var unavailableQuotaProviders: [String] {
        get { quotaStore.unavailableQuotaProviders }
        set { quotaStore.unavailableQuotaProviders = newValue }
    }

    var quotaHealth: QuotaHealthState {
        get { quotaStore.quotaHealth }
        set { quotaStore.quotaHealth = newValue }
    }

    var lastSuccessfulQuotaFetch: Date? {
        get { quotaStore.lastSuccessfulQuotaFetch }
        set { quotaStore.lastSuccessfulQuotaFetch = newValue }
    }

    var providerStatuses: [String: ProviderServiceStatus] {
        get { quotaStore.providerStatuses }
        set { quotaStore.providerStatuses = newValue }
    }

    var providerStatusFailureCounts: [String: Int] {
        get { quotaStore.providerStatusFailureCounts }
        set { quotaStore.providerStatusFailureCounts = newValue }
    }

    var dismissedProviderIncidents: [String: DismissedProviderIncident] {
        get { quotaStore.dismissedProviderIncidents }
        set { quotaStore.dismissedProviderIncidents = newValue }
    }

    var dismissedSpendBudgetAlerts: Set<String> {
        get { quotaStore.dismissedSpendBudgetAlerts }
        set { quotaStore.dismissedSpendBudgetAlerts = newValue }
    }

    var spendBudgetNotificationsEnabled: Bool {
        get { quotaStore.spendBudgetNotificationsEnabled }
        set { quotaStore.spendBudgetNotificationsEnabled = newValue }
    }

    private(set) var quotaHistory: QuotaHistorySnapshot {
        get { quotaStore.quotaHistory }
        set { quotaStore.quotaHistory = newValue }
    }

    var quotaSettings: QuotaDisplaySettings {
        get { quotaStore.quotaSettings }
        set { quotaStore.quotaSettings = newValue }
    }

    /// In-memory hysteresis state for `Auto: Limiting` menu bar selection.
    private(set) var limitingQuotaSelection: LimitingQuotaSelection? {
        get { quotaStore.limitingQuotaSelection }
        set { quotaStore.limitingQuotaSelection = newValue }
    }

    var isQuotaRefreshing: Bool {
        get { quotaStore.isQuotaRefreshing }
        set { quotaStore.isQuotaRefreshing = newValue }
    }

    var quotaStatusNotice: QuotaStatusNotice? {
        get { quotaStore.quotaStatusNotice }
        set { quotaStore.quotaStatusNotice = newValue }
    }

    private var _statusBarNow: Date
    var statusBarNow: Date {
        get { _statusBarNow }
        set {
            _statusBarNow = newValue
            _ = syncStatusBarState(syncLocalAPI: false)
        }
    }

    // MARK: - LiveActivityStore Forwarding Accessors

    var liveAgents: [LiveAgent] {
        get { liveActivityStore.liveAgents }
        set { liveActivityStore.liveAgents = newValue }
    }

    var localRuntimes: [LocalRuntimeSnapshot] {
        get { liveActivityStore.localRuntimes }
        set { liveActivityStore.localRuntimes = newValue }
    }

    var installedAgentInventory: InstalledAgentInventory? {
        get { liveActivityStore.installedAgentInventory }
        set { liveActivityStore.installedAgentInventory = newValue }
    }

    private(set) var keepAwakeStatus: KeepAwakeStatus {
        get { liveActivityStore.keepAwakeStatus }
        set { liveActivityStore.keepAwakeStatus = newValue }
    }

    var isPopoverOpen: Bool {
        get { liveActivityStore.isPopoverOpen }
        set { liveActivityStore.isPopoverOpen = newValue }
    }

    // MARK: - SubscriptionStore Forwarding Accessors

    var subscriptions: [String: [AgentSubscription]] {
        get { subscriptionStore.subscriptions }
        set { subscriptionStore.subscriptions = newValue }
    }

    var periodSubscriptionSummaryCache: PeriodSubscriptionSummaryCache {
        subscriptionStore.periodSubscriptionSummaryCache
    }

    // MARK: - SessionExplorerStore Forwarding Accessors

    var indexedSessions: [IndexedSession] {
        get { sessionExplorerStore.indexedSessions }
        set { sessionExplorerStore.indexedSessions = newValue }
    }

    var isRefreshingSessionIndex: Bool {
        get { sessionExplorerStore.isRefreshingSessionIndex }
        set { sessionExplorerStore.isRefreshingSessionIndex = newValue }
    }

    var sessionIndexLastRefreshedAt: Date?
    var pendingSessionIndexRefresh = false
    var pendingSessionIndexForceFullScan = false

    // MARK: - SettingsStore Forwarding Accessors

    var isBinaryMissing: Bool {
        get { settingsStore.isBinaryMissing }
        set { settingsStore.isBinaryMissing = newValue }
    }

    var prerequisites: PrerequisiteStatus? {
        get { settingsStore.prerequisites }
        set { settingsStore.prerequisites = newValue }
    }

    var isCheckingPrerequisites: Bool {
        get { settingsStore.isCheckingPrerequisites }
        set { settingsStore.isCheckingPrerequisites = newValue }
    }

    var setupNotice: String? {
        get { settingsStore.setupNotice }
        set { settingsStore.setupNotice = newValue }
    }

    var isOnboardingDismissed: Bool {
        get { settingsStore.isOnboardingDismissed }
        set { settingsStore.isOnboardingDismissed = newValue }
    }

    var apiKeySource: APIKeySource {
        get { settingsStore.apiKeySource }
        set { settingsStore.apiKeySource = newValue }
    }

    var hasKeychainAPIKey: Bool {
        get { settingsStore.hasKeychainAPIKey }
        set { settingsStore.hasKeychainAPIKey = newValue }
    }

    var isTestingAPIKey: Bool {
        get { settingsStore.isTestingAPIKey }
        set { settingsStore.isTestingAPIKey = newValue }
    }

    var accountProfiles: [AccountProfile] {
        get { settingsStore.accountProfiles }
        set { settingsStore.accountProfiles = newValue }
    }

    var accountProfileKeychainPresence: [String: Bool] {
        get { settingsStore.accountProfileKeychainPresence }
        set { settingsStore.accountProfileKeychainPresence = newValue }
    }

    var isAddingAccountProfile: Bool {
        get { settingsStore.isAddingAccountProfile }
        set { settingsStore.isAddingAccountProfile = newValue }
    }

    var savingProfileKeyIDs: Set<String> {
        get { settingsStore.savingProfileKeyIDs }
        set { settingsStore.savingProfileKeyIDs = newValue }
    }

    var testingProfileID: String? {
        get { settingsStore.testingProfileID }
        set { settingsStore.testingProfileID = newValue }
    }

    var profileStatusNotices: [String: QuotaStatusNotice] {
        get { settingsStore.profileStatusNotices }
        set { settingsStore.profileStatusNotices = newValue }
    }

    var providerKeySources: [String: APIKeySource] {
        get { settingsStore.providerKeySources }
        set { settingsStore.providerKeySources = newValue }
    }

    var providerKeychainPresence: [String: Bool] {
        get { settingsStore.providerKeychainPresence }
        set { settingsStore.providerKeychainPresence = newValue }
    }

    var providerWebCredentialPresence: [String: ProviderKeychainPresence] {
        get { settingsStore.providerWebCredentialPresence }
        set { settingsStore.providerWebCredentialPresence = newValue }
    }

    var providerAuthModes: [String: ProviderAuthMode] {
        get { settingsStore.providerAuthModes }
        set { settingsStore.providerAuthModes = newValue }
    }

    var providerSessionKeyDrafts: [String: String] {
        get { settingsStore.providerSessionKeyDrafts }
        set { settingsStore.providerSessionKeyDrafts = newValue }
    }

    var oauthCallbackURLDrafts: [String: String] {
        get { settingsStore.oauthCallbackURLDrafts }
        set { settingsStore.oauthCallbackURLDrafts = newValue }
    }

    var activeOAuthProviderKey: String? {
        get { settingsStore.activeOAuthProviderKey }
        set { settingsStore.activeOAuthProviderKey = newValue }
    }

    var activeOAuthPort: Int? {
        get { settingsStore.activeOAuthPort }
        set { settingsStore.activeOAuthPort = newValue }
    }

    var activeOAuthAuthorizeURL: URL? {
        get { settingsStore.activeOAuthAuthorizeURL }
        set { settingsStore.activeOAuthAuthorizeURL = newValue }
    }

    var activeOAuthBrowserLaunchFailed: Bool {
        get { settingsStore.activeOAuthBrowserLaunchFailed }
        set { settingsStore.activeOAuthBrowserLaunchFailed = newValue }
    }

    var isExchangingOAuthToken: Bool {
        get { settingsStore.isExchangingOAuthToken }
        set { settingsStore.isExchangingOAuthToken = newValue }
    }

    var activeOAuthSession: BrowserOAuthSession?
    var oauthLoopbackListener: OAuthLoopbackListener?
    var browserURLOpener: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    var customPricingFileOpener: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    var customPricingFilePreparer: @Sendable (URL, URL) throws -> Bool = { fileURL, directoryURL in
        try Store.prepareCustomPricingFileThrowing(fileURL: fileURL, directoryURL: directoryURL)
    }

    var networkProxyProbeTask: Task<Void, Never>?
    var networkProxyProbeGeneration: UInt64 = 0
    var networkProxyProbeRunner: @Sendable (NetworkProxyEndpoint) async -> NetworkProxyProbeResult = {
        await NetworkProxyProbe.probe($0)
    }

    let customPricingLoader: @Sendable (URL, URL, Bool) -> LocalPricingResolver

    var providerStatusNotices: [String: QuotaStatusNotice] {
        get { settingsStore.providerStatusNotices }
        set { settingsStore.providerStatusNotices = newValue }
    }

    var testingKeyTargetID: String? {
        get { settingsStore.testingKeyTargetID }
        set { settingsStore.testingKeyTargetID = newValue }
    }

    var discoveredExtensions: [DiscoveredExtension] {
        get { settingsStore.discoveredExtensions }
        set { settingsStore.discoveredExtensions = newValue }
    }

    var extensionSecretSources: [String: APIKeySource] {
        get { settingsStore.extensionSecretSources }
        set { settingsStore.extensionSecretSources = newValue }
    }

    var extensionSecretKeychainPresence: [String: Bool] {
        get { settingsStore.extensionSecretKeychainPresence }
        set { settingsStore.extensionSecretKeychainPresence = newValue }
    }

    var extensionStatusNotices: [String: QuotaStatusNotice] {
        get { settingsStore.extensionStatusNotices }
        set { settingsStore.extensionStatusNotices = newValue }
    }

    var portablePreferencesNotice: PortablePreferencesNotice? {
        get { settingsStore.portablePreferencesNotice }
        set { settingsStore.portablePreferencesNotice = newValue }
    }

    var stagedPortablePreferencesImport: PortablePreferencesImportPreview? {
        get { settingsStore.stagedPortablePreferencesImport }
        set { settingsStore.stagedPortablePreferencesImport = newValue }
    }

    var launchAtLoginState: LaunchAtLoginState {
        get { settingsStore.launchAtLoginState }
        set { settingsStore.launchAtLoginState = newValue }
    }

    var globalHotkeyState: GlobalHotkeyRegistrationState {
        get { settingsStore.globalHotkeyState }
        set { settingsStore.globalHotkeyState = newValue }
    }

    var cycleProviderHotkeyState: GlobalHotkeyRegistrationState {
        get { settingsStore.cycleProviderHotkeyState }
        set { settingsStore.cycleProviderHotkeyState = newValue }
    }

    var isRecordingGlobalHotkey: Bool {
        get { settingsStore.isRecordingGlobalHotkey }
        set { settingsStore.isRecordingGlobalHotkey = newValue }
    }

    var isShowingSettings: Bool {
        get { settingsStore.isShowingSettings }
        set { settingsStore.isShowingSettings = newValue }
    }

    var selectedSettingsTab: SettingsTab {
        get { settingsStore.selectedSettingsTab }
        set { settingsStore.selectedSettingsTab = newValue }
    }

    var pendingSettingsSectionAnchor: SettingsSectionAnchor? {
        get { settingsStore.pendingSettingsSectionAnchor }
        set { settingsStore.pendingSettingsSectionAnchor = newValue }
    }

    var settingsSearchQuery: String {
        get { settingsStore.settingsSearchQuery }
        set { settingsStore.settingsSearchQuery = newValue }
    }

    var settingsSearchFocusRequestID: Int {
        get { settingsStore.settingsSearchFocusRequestID }
        set { settingsStore.settingsSearchFocusRequestID = newValue }
    }

    var settingsAPIKeyInput: String {
        get { settingsStore.settingsAPIKeyInput }
        set { settingsStore.settingsAPIKeyInput = newValue }
    }

    var settingsProviderKeyDrafts: [String: String] {
        get { settingsStore.settingsProviderKeyDrafts }
        set { settingsStore.settingsProviderKeyDrafts = newValue }
    }

    var settingsExtensionSecretDrafts: [String: String] {
        get { settingsStore.settingsExtensionSecretDrafts }
        set { settingsStore.settingsExtensionSecretDrafts = newValue }
    }

    var settingsExpandedProviderKey: String? {
        get { settingsStore.settingsExpandedProviderKey }
        set { settingsStore.settingsExpandedProviderKey = newValue }
    }

    var localAPIServerStatus: LocalAPIServerStatus {
        get { settingsStore.localAPIServerStatus }
        set { settingsStore.localAPIServerStatus = newValue }
    }

    let statusBarState = StatusBarState()
    let localAPIStateBox = LocalAPIStateBox()
    var localAPIServer: LoopbackHTTPServer?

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
            chinese: chinese,
            currencyContext: currencyDisplayContext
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

    private var quotaBatchDepth = 0
    private var pendingStatusBarSync = false
    private var pendingLocalAPISync = false
    private var pendingCountdownTimerSchedule = false
    var apiKeyStateRevision: UInt64 = 0
    var accountProfileKeyStateRevision: UInt64 = 0
    private var extensionDiscoveryGeneration: UInt64 = 0

    private(set) var statusBarSyncCount = 0
    private(set) var statusBarModeResolveCount = 0
    var localAPISyncCount = 0
    var localAPISnapshotBuildCount = 0
    var cachedSnapshotBuildCount = 0
    private(set) var quotaDefaultContextBuildCount = 0
    private(set) var readoutCountdownScheduleCount = 0
    private var scopedQuotaDefaultContext: QuotaDefaultContext?

    private func performBatchedQuotaUpdates(_ body: () -> Void) {
        quotaBatchDepth += 1
        defer {
            quotaBatchDepth -= 1
            if quotaBatchDepth == 0 {
                flushPendingQuotaSync()
            }
        }
        body()
    }

    private func flushPendingQuotaSync() {
        let needsStatusBarSync = pendingStatusBarSync
        let needsLocalAPISync = pendingLocalAPISync
        let needsCountdownTimer = pendingCountdownTimerSchedule
        pendingStatusBarSync = false
        pendingLocalAPISync = false
        pendingCountdownTimerSchedule = false

        let tracksStatusBarTime = quotaSettings.tracksStatusBarTimeInStatusBar
            || quotaSettings.statusBarSourceMode == .autoLimiting
        if needsCountdownTimer, tracksStatusBarTime {
            _statusBarNow = now()
        }
        if needsStatusBarSync {
            _ = syncStatusBarState()
        } else if needsLocalAPISync, localAPIServer != nil {
            syncLocalAPIState()
        }
        if needsCountdownTimer {
            scheduleReadoutCountdownTimer(at: _statusBarNow)
        }
    }

    @discardableResult
    func syncStatusBarState(
        context: QuotaDefaultContext? = nil,
        syncLocalAPI: Bool = true
    ) -> Bool {
        statusBarSyncCount += 1
        let resolvedContext = context ?? quotaDefaultContext
        let previousLimiting = quotaSettings.statusBarSourceMode == .autoLimiting ? limitingQuotaSelection : nil
        statusBarModeResolveCount += 1
        let resolvedMode = StatusBarQuotaMode.resolve(
            from: quotas,
            settings: quotaSettings,
            context: resolvedContext,
            previousLimitingSelection: previousLimiting,
            frontmostProviderKey: frontmostProviderKey,
            now: _statusBarNow
        )
        let nextLimiting = quotaSettings.statusBarSourceMode == .autoLimiting ? resolvedMode.limitingSelection : nil
        let limitingSelectionChanged = limitingQuotaSelection != nextLimiting
        if limitingSelectionChanged {
            limitingQuotaSelection = nextLimiting
        }
        let updated = statusBarState.update(
            snapshot: snapshot,
            quotas: quotas,
            quotaSettings: quotaSettings,
            context: resolvedContext,
            quotaHealth: quotaHealth,
            lastSuccessfulQuotaFetch: lastSuccessfulQuotaFetch,
            providerStatuses: quotaSettings.providerStatusChecksEnabled ? providerStatuses : [:],
            statusBarNow: _statusBarNow,
            resolvedMode: resolvedMode,
            currencyContext: currencyDisplayContext
        )
        if localAPIServer != nil, syncLocalAPI || limitingSelectionChanged {
            syncLocalAPIState(
                context: resolvedContext,
                statusBarProviderKeys: resolvedMode.displayedQuotas.map(\.accountKey)
            )
        }
        return updated
    }

    private func withPrecomputedQuotaDefaultContext<T>(_ body: (QuotaDefaultContext) -> T) -> T {
        if let existing = scopedQuotaDefaultContext {
            return body(existing)
        }
        let context = quotaDefaultContext
        scopedQuotaDefaultContext = context
        defer { scopedQuotaDefaultContext = nil }
        return body(context)
    }

    /// Dynamic default ranking context derived from configured subscriptions
    /// and recent period attributed token usage.
    var quotaDefaultContext: QuotaDefaultContext {
        if let scopedQuotaDefaultContext {
            return scopedQuotaDefaultContext
        }
        quotaDefaultContextBuildCount += 1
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

    func statusBarQuotas(using context: QuotaDefaultContext) -> [ProviderQuota] {
        if quotaSettings.statusBarSourceMode != .pinned {
            return statusBarState.content.mode.displayedQuotas
        }
        return quotaSettings.resolvedStatusBarQuotas(from: quotas, context: context)
    }

    func activeQuotas(using context: QuotaDefaultContext) -> [ProviderQuota] {
        quotaSettings.activeTrackedQuotas(from: quotas, context: context)
    }

    /// Providers carrying 5h/weekly remaining quota gauges in the menu bar.
    var statusBarQuotas: [ProviderQuota] {
        if quotaSettings.statusBarSourceMode != .pinned {
            return statusBarState.content.mode.displayedQuotas
        }
        return quotaSettings.resolvedStatusBarQuotas(from: quotas, context: quotaDefaultContext)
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

    let localRuntimeCollector = LocalRuntimeCollector()
    var localRuntimePollGeneration: UInt64 = 0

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
    var onOpenSessionExplorer: ((String?, String?, String?) -> Void)?
    var onOpenSessionExplorerCompare: (() -> Void)?
    var onOpenSettings: ((SettingsTab?) -> Void)?
    var onGlobalHotkeyCommit: ((GlobalHotkey?) -> Bool)?
    var onGlobalHotkeyChange: ((GlobalHotkey?) -> Void)?
    var onCycleProviderHotkeyCommit: ((GlobalHotkey?) -> Bool)?
    var onCycleProviderHotkeyChange: ((GlobalHotkey?) -> Void)?
    var onGlobalHotkeyCaptureChange: ((Bool) -> Void)?
    var onDismissPopover: (() -> Void)?

    func openSubscriptionLedger(year: Int? = nil) {
        let resolvedYear = year
            ?? snapshot.map { $0.calendar.component(.year, from: $0.generatedAt) }
            ?? Calendar.current.component(.year, from: Date())
        onOpenSubscriptionLedger?(resolvedYear)
    }

    func openSettings(tab: SettingsTab? = nil, section: SettingsSectionAnchor? = nil) {
        if let tab {
            selectedSettingsTab = tab
        } else if let section {
            selectedSettingsTab = section.tab
        }
        pendingSettingsSectionAnchor = section
        isShowingSettings = true
        onOpenSettings?(tab)
    }

    func consumePendingSettingsSectionAnchor() -> SettingsSectionAnchor? {
        defer { pendingSettingsSectionAnchor = nil }
        return pendingSettingsSectionAnchor
    }

    func closeSettings() {
        pendingSettingsSectionAnchor = nil
        settingsSearchQuery = ""
        isShowingSettings = false
    }

    let service: TokscaleService
    let providerStatusService: ProviderStatusService
    let defaults: UserDefaults
    let customPricingDirectoryURL: URL
    let customPricingFileURL: URL
    private let installedAgentDetector: InstalledAgentDetector
    private let ompReader: OmpReader
    private let projectScanner: ProjectSessionScanner
    let sessionIndexScanner: SessionIndexScanner
    let now: () -> Date
    private let snapshotCache: SnapshotCache
    private let quotaHistoryStore: QuotaHistoryStore
    /// In-memory latest capture timestamps per series key for duplicate polls that do
    /// not trigger `@Published quotaHistory` invalidation or disk writes.
    private var latestQuotaCaptureTimestamps: [String: Date] = [:]
    private var isQuotaHistoryHydrated = false
    private var wroteQuotaHistoryBeforeHydration = false
    private var pendingPreHydrationQuotaRecords: [(quotas: [ProviderQuota], at: Date)] = []
    let utilityQueue = DispatchQueue(label: "zmeter.store.utility", qos: .utility, attributes: .concurrent)
    var localPricingRevision: UInt64 = 0
    private var launchAtLoginRevision: UInt64 = 0
    private let snapshotQueue = DispatchQueue(label: "zmeter.store.snapshot", qos: .utility)
    private let customSnapshotBuilder: SnapshotBuildHandler?
    private let widgetSnapshotStore: WidgetSnapshotStore
    private let widgetReloader: DebouncedWidgetReloader
    private var lastSyncedWidgetFingerprint: WidgetSnapshot.RenderFingerprint?
    private var pendingWidgetWriteGeneration: UInt64 = 0
    private var pendingWidgetImmediateReload = false
    private var isWidgetWriteInFlight = false
    private var pendingImmediateWidgetReloadOnRebuild = false
    private let launchAtLoginManager: LaunchAtLoginManaging
    private let keepAwakeController: KeepAwakeController
    private var lastLiveAgentSeen: Date?
    private var launchAtLoginStatusAtFailure: LaunchAtLoginState?
    private var inflight = false
    var quotaFetchGeneration: UInt64 = 0
    var quotaNoticeGeneration: UInt64 = 0
    var providerStatusTask: Task<Void, Never>?
    var pendingProviderStatusKeys: Set<String> = []
    var pendingProviderStatusForceAll = false
    let exchangeRateStore: ExchangeRateStore
    let modelPricingCatalogStore: ModelPricingCatalogStore
    let spendBudgetAlertCoordinator: SpendBudgetAlertCoordinator
    var exchangeRateTask: Task<Void, Never>?
    var pricingCatalogSyncTask: Task<Void, Never>?
    var localAPIServerStatusGeneration: UInt64 = 0
    private(set) var hourlyInflight = false
    private var pendingHourlyBreakdown = false
    private var installedScanInflight = false
    private var snapshotRebuildInflight = false
    private var snapshotRevision: UInt64 = 0
    private var appliedSnapshotRevision: UInt64 = 0
    var lastQuotaFetch: Date?
    private var lastHourlyFetch: Date?
    private var lastHourlyBreakdownFetch: Date?
    private var lastInstalledScan: Date?
    private var baseJSON: GraphJSON?
    private var autoclaw: AutoClawSummary?
    private var omp: OmpSummary?
    private var lastOmpSessionRootMtime: Date?
    private var deveco: DevecoSummary?
    var antigravity: AntigravitySummary?
    /// host tools that attach agents; they surface on the working card, and
    /// T3 additionally merges usage for the providers tokscale cannot see
    private var t3: T3Summary?
    private var openchamber: OpenChamberSummary?
    private var projectUsage: ProjectUsageSummary?
    /// readers deliver concurrently; the debug export gate wants to know
    /// callbacks ran even when a reader's data is empty (stays nil)
    private var autoclawArrived = false
    private var devecoArrived = false
    private var t3Arrived = false
    private var antigravityArrived = false
    private var installedScanArrived = false
    private var flushWorkItem: DispatchWorkItem?
    private var exportNoticeWorkItem: DispatchWorkItem?
    private var activeExportCount = 0
    private var portablePreferencesNoticeWorkItem: DispatchWorkItem?
    private var lastImportUndoSnapshot: PortablePreferencesBundle?
    var exportNoticeDismissDelay: TimeInterval = 4
    private(set) var pendingSnapshotRebuild = false
    private var pendingInventoryUpdate = false
    var hasPendingFlush: Bool { flushWorkItem != nil }
    var canUndoPortablePreferencesImport: Bool { lastImportUndoSnapshot != nil }
    var frontmostProviderKey: String?
    private var wakeObserver: NSObjectProtocol?
    private var dayObserver: NSObjectProtocol?
    private var powerStateObserver: NSObjectProtocol?
    private var thermalStateObserver: NSObjectProtocol?
    let isLowPowerModeEnabled: () -> Bool
    let thermalStateProvider: () -> ProcessInfo.ThermalState
    private let onBatteryProvider: () -> Bool
    private var frontmostAppObserver: NSObjectProtocol?
    var currentHourByClient: [String: HourlyJSON.Entry] = [:]
    /// Hourly activity and per-client breakdown cache window derived from the active refresh interval.
    var hourlyTTL: TimeInterval {
        quotaSettings.refreshInterval.hourlyCacheTTL
    }

    /// Quota network fetch cache window derived from the active refresh interval.
    var quotaTTL: TimeInterval {
        quotaSettings.refreshInterval.quotaCacheTTL
    }

    /// Upstream provider status feeds poll on an independent 5-minute TTL.
    let providerStatusTTL: TimeInterval = 300
    /// Minimum interval between deep-link-triggered forced quota fetches.
    private let deepLinkQuotaCooldown: TimeInterval = 60
    /// Re-scan installed apps/CLIs periodically (and instantly when /Applications mtime changes).
    private let installedAgentsTTL: TimeInterval = 300
    /// Refresh `snapshot.json` before `ZMeterAppInfo.defaultQueryMaxAge` (300s) expires
    /// even when semantic content is unchanged, so idle reads remain cache-fresh.
    static let snapshotCacheHeartbeatInterval: TimeInterval = 240
    private var lastBuiltSnapshotDayKey: String?
    private var lastPersistedCachedSnapshot: CachedSnapshot?

    init(
        service: TokscaleService = TokscaleService(),
        providerStatusService: ProviderStatusService = ProviderStatusService(),
        defaults: UserDefaults = ZMeterDefaults.shared,
        installedAgentDetector: InstalledAgentDetector = .shared,
        ompReader: OmpReader = .shared,
        projectScanner: ProjectSessionScanner = .shared,
        now: @escaping () -> Date = Date.init,
        snapshotCache: SnapshotCache = .shared,
        quotaHistoryStore: QuotaHistoryStore = .shared,
        snapshotBuilder: SnapshotBuildHandler? = nil,
        widgetSnapshotStore: WidgetSnapshotStore = .shared,
        widgetReloader: DebouncedWidgetReloader? = nil,
        launchAtLoginManager: LaunchAtLoginManaging = SystemLaunchAtLoginManager(),
        powerAssertionManager: PowerAssertionManaging? = nil,
        exchangeRateStore: ExchangeRateStore? = nil,
        modelPricingCatalogStore: ModelPricingCatalogStore? = nil,
        spendBudgetAlertCoordinator: SpendBudgetAlertCoordinator? = nil,
        customPricingFileURL: URL? = nil,
        customPricingDirectoryURL: URL? = nil,
        customPricingLoader: (@Sendable (URL, URL, Bool) -> LocalPricingResolver)? = nil,
        sessionIndexScanner: SessionIndexScanner = .shared,
        onBatteryProvider: @escaping () -> Bool = PowerSource.onBattery,
        isLowPowerModeEnabled: @escaping () -> Bool = PowerSource.isLowPowerModeEnabled,
        thermalStateProvider: @escaping () -> ProcessInfo.ThermalState = PowerSource.thermalState
    ) {
        self.service = service
        self.providerStatusService = providerStatusService
        self.defaults = defaults
        self.onBatteryProvider = onBatteryProvider
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        self.thermalStateProvider = thermalStateProvider
        let resolvedPricingDir = customPricingDirectoryURL ?? LocalPricingResolver.defaultDirectoryURL
        let resolvedPricingFile = customPricingFileURL
            ?? resolvedPricingDir.appending(component: LocalPricingResolver.fileName, directoryHint: .notDirectory)
        self.customPricingDirectoryURL = resolvedPricingDir
        self.customPricingFileURL = resolvedPricingFile
        self.customPricingLoader = customPricingLoader ?? Store.defaultLoadCustomPricing
        self.exchangeRateStore = exchangeRateStore ?? ExchangeRateStore(defaults: defaults)
        self.modelPricingCatalogStore = modelPricingCatalogStore ?? ModelPricingCatalogStore()
        self.spendBudgetAlertCoordinator = spendBudgetAlertCoordinator
            ?? SpendBudgetAlertCoordinator(defaults: defaults)
        let loadedSettings = QuotaDisplayPersistence.load(from: defaults)
        Self.applyInitialGlobalPreferences(loadedSettings)
        self.installedAgentDetector = installedAgentDetector
        self.ompReader = ompReader
        self.projectScanner = projectScanner
        self.sessionIndexScanner = sessionIndexScanner
        self.now = now
        let initialNow = now()
        _statusBarNow = initialNow
        self.snapshotCache = snapshotCache
        self.quotaHistoryStore = quotaHistoryStore
        customSnapshotBuilder = snapshotBuilder
        lastActiveSeen = initialNow
        self.widgetSnapshotStore = widgetSnapshotStore
        self.widgetReloader = widgetReloader ?? DebouncedWidgetReloader()
        self.launchAtLoginManager = launchAtLoginManager
        keepAwakeController = KeepAwakeController(
            manager: powerAssertionManager ?? SystemPowerAssertionManager(),
            now: now
        )
        usageStore = Self.makeUsageStore(defaults: defaults, exchangeRateStore: self.exchangeRateStore)
        quotaStore = Self.makeQuotaStore(settings: loadedSettings, defaults: defaults)
        liveActivityStore = LiveActivityStore()
        subscriptionStore = SubscriptionStore(subscriptions: SubscriptionPersistence.load(from: defaults))
        sessionExplorerStore = SessionExplorerStore()
        settingsStore = Self.makeSettingsStore(defaults: defaults)
        bindSubStoreSideEffects()
        syncAutoRefreshConstraintReason()
        startInitialHydration()
    }

    private static func makeQuotaStore(settings: QuotaDisplaySettings, defaults: UserDefaults) -> QuotaStore {
        QuotaStore(
            quotaSettings: settings,
            dismissedProviderIncidents: DismissedProviderIncidentPersistence.load(from: defaults),
            dismissedSpendBudgetAlerts: SpendBudgetAlertCoordinator.loadDismissedBannerKeys(from: defaults),
            spendBudgetNotificationsEnabled: SpendBudgetAlertCoordinator.loadNotificationsEnabled(from: defaults),
            quotaHistory: QuotaHistorySnapshot()
        )
    }

    private static func makeSettingsStore(defaults: UserDefaults) -> SettingsStore {
        SettingsStore(
            isOnboardingDismissed: defaults.bool(forKey: onboardingDismissedDefaultsKey),
            accountProfiles: AccountProfilePersistence.load(from: defaults),
            launchAtLoginState: .disabled
        )
    }

    private static func makeUsageStore(
        defaults: UserDefaults,
        exchangeRateStore: ExchangeRateStore
    ) -> UsageStore {
        UsageStore(
            localPricingResolver: LocalPricingResolver(
                autoPriceLocalModels: LocalPricingPersistence.loadAutoPriceLocalModels(from: defaults),
                overlayStatus: .missing
            ),
            autoSyncPricingCatalog: LocalPricingPersistence.loadAutoSyncPricingCatalog(from: defaults),
            exchangeRates: exchangeRateStore.loadCached()
        )
    }

    private func startInitialHydration() {
        reloadCustomPricing(notifyIfChangedOnly: true)
        hydrateQuotaHistoryOnStartup()
        refreshLaunchAtLoginStatus()
        refreshDiscoveredExtensions(notifyIfChangedOnly: true)
        refreshAPIKeyState()
        refreshAccountProfileKeyStates()
        keepAwakeController.onStatusChange = { [weak self] status in
            self?.keepAwakeStatus = status
        }
        syncKeepAwake()
        syncStatusBarState()
    }

    private func bindSubStoreSideEffects() {
        usageStore.onSnapshotDidSet = { [weak self] in
            self?.scopedQuotaDefaultContext = nil
            _ = self?.syncStatusBarState()
            self?.evaluateSpendBudgetAlerts()
        }
        quotaStore.onQuotasDidSet = { [weak self] in
            self?.handleQuotasDidSet()
        }
        quotaStore.onQuotaHealthDidSet = { [weak self] in
            self?.handleBatchedStatusBarSync()
        }
        quotaStore.onLastSuccessfulQuotaFetchDidSet = { [weak self] in
            self?.handleBatchedStatusBarSync()
        }
        quotaStore.onProviderStatusesDidSet = { [weak self] in
            _ = self?.syncStatusBarState()
        }
        quotaStore.onQuotaHistoryDidSet = { [weak self] in
            self?.handleQuotaHistoryDidSet()
        }
        quotaStore.onQuotaSettingsDidSet = { [weak self] oldValue in
            self?.handleQuotaSettingsDidSet(oldValue: oldValue)
        }
        subscriptionStore.onSubscriptionsDidSet = { [weak self] in
            self?.handleSubscriptionsDidSet()
        }
        liveActivityStore.onPopoverOpenDidSet = { [weak self] oldValue in
            self?.handlePopoverOpenDidSet(oldValue: oldValue)
        }
    }

    private func handleQuotasDidSet() {
        if quotaBatchDepth > 0 {
            pendingStatusBarSync = true
            pendingCountdownTimerSchedule = true
            return
        }
        if quotaSettings.tracksStatusBarTimeInStatusBar || quotaSettings.statusBarSourceMode == .autoLimiting {
            _statusBarNow = now()
        }
        _ = syncStatusBarState()
        scheduleReadoutCountdownTimer(at: _statusBarNow)
    }

    private func handleBatchedStatusBarSync() {
        if quotaBatchDepth > 0 {
            pendingStatusBarSync = true
            return
        }
        _ = syncStatusBarState()
    }

    private func handleQuotaHistoryDidSet() {
        if quotaBatchDepth > 0 {
            if localAPIServer != nil {
                pendingLocalAPISync = true
            }
            return
        }
        if localAPIServer != nil {
            syncLocalAPIState()
        }
    }

    private func handleQuotaSettingsDidSet(oldValue: QuotaDisplaySettings) {
        let modeChanged = oldValue.statusBarSourceMode != quotaSettings.statusBarSourceMode
        if modeChanged || quotaSettings.statusBarSourceMode != .autoLimiting {
            limitingQuotaSelection = nil
        }
        if quotaSettings.tracksStatusBarTimeInStatusBar || quotaSettings.statusBarSourceMode == .autoLimiting {
            _statusBarNow = now()
        }
        _ = syncStatusBarState()
        scheduleReadoutCountdownTimer(at: _statusBarNow)
        let capsChanged = oldValue.dailySpendCapUSD != quotaSettings.dailySpendCapUSD
            || oldValue.monthlySpendCapUSD != quotaSettings.monthlySpendCapUSD
            || oldValue.agentMonthlySpendCapsUSD != quotaSettings.agentMonthlySpendCapsUSD
        if capsChanged {
            evaluateSpendBudgetAlerts()
        }
        if oldValue.refreshInterval != quotaSettings.refreshInterval {
            syncAutoRefreshConstraintReason()
        }
    }

    private func handleSubscriptionsDidSet() {
        scopedQuotaDefaultContext = nil
        _ = syncStatusBarState()
        if quotaSettings.showsLiveResetCountdownInStatusBar {
            scheduleReadoutCountdownTimer(at: now())
        }
    }

    private func handlePopoverOpenDidSet(oldValue: Bool) {
        if isPopoverOpen {
            if !oldValue {
                performPopoverRefreshIfAllowed(.hourlyBreakdown)
                if let notice = exportNotice, exportNoticeWorkItem == nil {
                    scheduleExportNoticeDismiss(for: notice.id)
                }
            }
        } else {
            pendingHourlyBreakdown = false
        }
    }

    deinit {
        localAPIServer?.stopSynchronously()
        refreshTimer?.invalidate()
        readoutCountdownTimer?.invalidate()
        providerStatusTask?.cancel()
        exchangeRateTask?.cancel()
        pricingCatalogSyncTask?.cancel()
        flushWorkItem?.cancel()
        exportNoticeWorkItem?.cancel()
        portablePreferencesNoticeWorkItem?.cancel()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        if let dayObserver {
            NotificationCenter.default.removeObserver(dayObserver)
        }
        if let powerStateObserver {
            NotificationCenter.default.removeObserver(powerStateObserver)
        }
        if let thermalStateObserver {
            NotificationCenter.default.removeObserver(thermalStateObserver)
        }
        if let frontmostAppObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(frontmostAppObserver)
        }
    }

    // MARK: - Energy-aware scheduling

    private(set) var refreshTimer: Timer?
    private(set) var scheduledRefreshInterval: TimeInterval?
    private var readoutCountdownTimer: Timer?
    private(set) var scheduledCountdownDelay: TimeInterval?

    var hasScheduledReadoutCountdownTimer: Bool {
        readoutCountdownTimer != nil
    }

    var primaryResetCountdownDate: Date? {
        if let primaryItem = statusBarState.content.mode.items.first {
            if primaryItem.limitingWindow == .weekly {
                return primaryItem.quota.weeklyResetsAt ?? primaryItem.quota.sessionResetsAt
            }
            return primaryItem.quota.sessionResetsAt ?? primaryItem.quota.weeklyResetsAt
        }
        let primary = quota
        return primary?.sessionResetsAt ?? primary?.weeklyResetsAt
    }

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
        performRefresh(
            forceGraph: true,
            forceQuota: true,
            forceInstalledAgents: true,
            immediateWidgetReload: true,
            ignoreBackoff: false
        )
    }

    func updateReadoutCountdownTimer() {
        let currentNow = now()
        if quotaSettings.tracksStatusBarTimeInStatusBar {
            _statusBarNow = currentNow
            _ = syncStatusBarState(syncLocalAPI: false)
        }
        scheduleReadoutCountdownTimer(at: currentNow)
    }

    func handleReadoutCountdownTick() {
        readoutCountdownTimer?.invalidate()
        readoutCountdownTimer = nil
        scheduledCountdownDelay = nil
        guard quotaSettings.showsLiveResetCountdownInStatusBar else { return }
        syncStatusBarCountdownAndReschedule()
    }

    private func nextStatusBarCountdownDelay(at currentNow: Date) -> TimeInterval? {
        let items = statusBarState.content.mode.items
        if quotaSettings.statusBarLayoutMode == .mergedHorizontal || items.count <= 1 {
            return Fmt.nextResetCountdownBoundaryDelay(until: primaryResetCountdownDate, now: currentNow)
        }
        return items.compactMap { item -> TimeInterval? in
            let resetDate: Date? = if item.limitingWindow == .weekly {
                item.quota.weeklyResetsAt ?? item.quota.sessionResetsAt
            } else {
                item.quota.sessionResetsAt ?? item.quota.weeklyResetsAt
            }
            return Fmt.nextResetCountdownBoundaryDelay(until: resetDate, now: currentNow)
        }.min()
    }

    func scheduleReadoutCountdownTimer(at currentNow: Date) {
        readoutCountdownScheduleCount += 1
        readoutCountdownTimer?.invalidate()
        readoutCountdownTimer = nil
        scheduledCountdownDelay = nil
        guard quotaSettings.showsLiveResetCountdownInStatusBar else { return }
        let nextDelay = nextStatusBarCountdownDelay(at: currentNow)
        guard let delay = nextDelay else { return }
        scheduledCountdownDelay = delay
        let interval = max(0.05, delay)
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleReadoutCountdownTick()
            }
        }
        timer.tolerance = min(5.0, max(0.0, interval * 0.1))
        readoutCountdownTimer = timer
    }

    private func refreshReadoutCountdownAfterLifecycleEvent() {
        guard quotaSettings.tracksStatusBarTimeInStatusBar else {
            scheduleReadoutCountdownTimer(at: now())
            return
        }
        syncStatusBarCountdownAndReschedule()
    }

    private func syncStatusBarCountdownAndReschedule() {
        let currentNow = now()
        _statusBarNow = currentNow
        let changed = syncStatusBarState(syncLocalAPI: false)
        scheduleReadoutCountdownTimer(at: currentNow)
        if changed {
            onUpdate?()
        }
    }

    func handleSystemWake() {
        syncKeepAwake()
        refreshAfterLifecycleEvent()
    }

    func handleCalendarDayChanged() {
        refreshAfterLifecycleEvent()
    }

    private func refreshAfterLifecycleEvent() {
        refreshReadoutCountdownAfterLifecycleEvent()
        guard allowsAutomaticRefresh else { return }
        lastActiveSeen = now()
        scheduleNextRefresh()
        performRefresh(
            forceGraph: true,
            forceQuota: true,
            forceInstalledAgents: true,
            immediateWidgetReload: true,
            ignoreBackoff: false
        )
    }

    func handlePowerOrThermalStateChanged() {
        syncAutoRefreshConstraintReason()
        guard allowsAutomaticRefresh else { return }
        scheduleNextRefresh()
    }

    func installLifecycleObservers() {
        installMainActorObserver(
            into: &wakeObserver,
            center: NSWorkspace.shared.notificationCenter,
            name: NSWorkspace.didWakeNotification
        ) { $0.handleSystemWake() }
        installMainActorObserver(
            into: &dayObserver,
            center: NotificationCenter.default,
            name: .NSCalendarDayChanged
        ) { $0.handleCalendarDayChanged() }
        installPowerAndThermalObservers()
        installFrontmostAppObserver()
    }

    private func installPowerAndThermalObservers() {
        installMainActorObserver(
            into: &powerStateObserver,
            center: NotificationCenter.default,
            name: .NSProcessInfoPowerStateDidChange
        ) { $0.handlePowerOrThermalStateChanged() }
        installMainActorObserver(
            into: &thermalStateObserver,
            center: NotificationCenter.default,
            name: ProcessInfo.thermalStateDidChangeNotification
        ) { $0.handlePowerOrThermalStateChanged() }
    }

    private func installMainActorObserver(
        into token: inout NSObjectProtocol?,
        center: NotificationCenter,
        name: Notification.Name,
        handler: @escaping @MainActor (Store) -> Void
    ) {
        guard token == nil else { return }
        token = center.addObserver(
            forName: name,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                handler(self)
            }
        }
    }

    private func installFrontmostAppObserver() {
        guard frontmostAppObserver == nil else { return }
        handleFrontmostApplicationChanged(
            bundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        )
        frontmostAppObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleIdentifier = app?.bundleIdentifier
            Task { @MainActor [weak self] in
                self?.handleFrontmostApplicationChanged(bundleIdentifier: bundleIdentifier)
            }
        }
    }

    nonisolated static let constrainedAutoRefreshInterval: TimeInterval = 1800

    nonisolated static func isPowerOrThermallyConstrained(
        isLowPowerModeEnabled: Bool,
        thermalState: ProcessInfo.ThermalState
    ) -> Bool {
        isLowPowerModeEnabled || thermalState == .serious || thermalState == .critical
    }

    nonisolated static func nextRefreshInterval(
        for interval: RefreshInterval,
        onBattery: Bool,
        isIdle: Bool,
        isLowPowerModeEnabled: Bool = false,
        thermalState: ProcessInfo.ThermalState = .nominal
    ) -> TimeInterval? {
        switch interval {
        case .manual:
            return nil
        case .oneMinute:
            return 60
        case .fiveMinutes:
            return 300
        case .fifteenMinutes:
            return 900
        case .thirtyMinutes:
            return 1800
        case .auto:
            if isPowerOrThermallyConstrained(
                isLowPowerModeEnabled: isLowPowerModeEnabled,
                thermalState: thermalState
            ) {
                return constrainedAutoRefreshInterval
            }
            return (onBattery ? 180 : 60) * (isIdle ? 3 : 1)
        }
    }

    var isAutoRefreshConstrained: Bool {
        quotaSettings.refreshInterval == .auto
            && Self.isPowerOrThermallyConstrained(
                isLowPowerModeEnabled: isLowPowerModeEnabled(),
                thermalState: thermalStateProvider()
            )
    }

    private func scheduleNextRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        scheduledRefreshInterval = nil
        let isIdle = now().timeIntervalSince(lastActiveSeen) > 600
        guard let interval = Self.nextRefreshInterval(
            for: quotaSettings.refreshInterval,
            onBattery: onBatteryProvider(),
            isIdle: isIdle,
            isLowPowerModeEnabled: isLowPowerModeEnabled(),
            thermalState: thermalStateProvider()
        ) else {
            return
        }
        scheduledRefreshInterval = interval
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

    enum PopoverRefreshScope {
        case show
        case willShow
        case hourlyBreakdown
    }

    /// Whether automatic/background triggers (scheduled timers, wake, day change, popover open)
    /// are allowed under the user's configured refresh policy.
    var allowsAutomaticRefresh: Bool {
        quotaSettings.refreshInterval.allowsAutomaticRefresh
    }

    /// Single refresh policy entry point for popover-triggered updates.
    /// Skips all automatic scans when `quotaSettings.refreshInterval == .manual`.
    func performPopoverRefreshIfAllowed(_ scope: PopoverRefreshScope) {
        guard allowsAutomaticRefresh else { return }
        switch scope {
        case .show:
            refresh()
        case .willShow:
            refreshInstalledAgentsIfNeeded(force: false)
        case .hourlyBreakdown:
            requestHourlyBreakdownIfNeeded()
        }
    }

    func refresh(force: Bool = false) {
        performRefresh(
            forceGraph: force,
            forceQuota: force,
            forceInstalledAgents: force,
            immediateWidgetReload: force,
            ignoreBackoff: force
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
            forceInstalledAgents: false,
            immediateWidgetReload: true,
            ignoreBackoff: shouldForceQuota
        )
    }

    private func performRefresh(
        forceGraph: Bool,
        forceQuota: Bool,
        forceInstalledAgents: Bool,
        immediateWidgetReload: Bool = false,
        ignoreBackoff: Bool = false
    ) {
        if inflight { return }
        if !forceGraph, let lastRefresh, now().timeIntervalSince(lastRefresh) < 15 { return }
        inflight = true
        loading = true
        if immediateWidgetReload {
            pendingImmediateWidgetReloadOnRebuild = true
        }
        scheduleNextRefresh()
        service.fetchGraph { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                self.inflight = false
                self.loading = false
                switch result {
                case let .success(json):
                    self.applyBaseJSON(json)
                case let .failure(error):
                    self.pendingImmediateWidgetReloadOnRebuild = false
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
        maybeFetchQuota(
            force: forceQuota,
            immediateWidgetReload: immediateWidgetReload,
            ignoreBackoff: ignoreBackoff
        )
        maybeFetchProviderStatuses(force: forceQuota)
        refreshBackgroundPricingMetadata()
        let constrainedAuto = isAutoRefreshConstrained
        if forceGraph || !constrainedAuto {
            fetchWorkingAgents(forceFullScan: forceGraph)
        }
        if forceInstalledAgents || !constrainedAuto {
            refreshInstalledAgentsIfNeeded(force: forceInstalledAgents)
        }
    }

    func refreshInstalledAgentsIfNeeded(force: Bool = false) {
        guard !installedScanInflight else { return }
        let additionalIDs = Set((snapshot?.agents.map(\.id) ?? []) + liveAgents.map(\.id))
        let inventory = installedAgentInventory
        let ttlExpired = lastInstalledScan.map { now().timeIntervalSince($0) >= installedAgentsTTL } ?? true
        let needsImmediateScan = force
            || inventory == nil
            || ttlExpired
            || (inventory?.needsCheck(for: additionalIDs) ?? true)
        installedScanInflight = true
        installedAgentDetector.scanIfNeeded(
            since: inventory,
            additionalClientIDs: additionalIDs,
            force: needsImmediateScan
        ) { [weak self] scannedInventory in
            DispatchQueue.main.async {
                guard let self else { return }
                self.installedScanInflight = false
                if let scannedInventory {
                    self.applyInstalledAgentInventory(scannedInventory)
                }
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
        let keyRevision = apiKeyStateRevision
        service.checkPrerequisites(forceRefresh: forceRefresh) { [weak self] status in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isCheckingPrerequisites = false
                if keyRevision == self.apiKeyStateRevision {
                    self.prerequisites = status
                    self.applyAPIKeyState(status.apiKeyState)
                } else {
                    self.prerequisites = PrerequisiteStatus(
                        tokscalePath: status.tokscalePath,
                        hasNpx: status.hasNpx,
                        ompPath: status.ompPath,
                        apiKeySource: self.apiKeySource,
                        hasKeychainAPIKey: self.hasKeychainAPIKey
                    )
                }
                if status.needsTokscaleSetup {
                    if self.snapshot == nil {
                        self.isBinaryMissing = true
                    }
                } else {
                    self.isBinaryMissing = false
                    self.setupNotice = nil
                }
                completion?(self.prerequisites ?? status)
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
        copyToPasteboard(Self.tokscaleInstallCommand)
    }

    func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func installTokscaleInTerminal() {
        runInTerminal(Self.tokscaleInstallCommand)
    }

    func chooseTokscaleBinary() {
        let selectedURL: URL? = ModalPanelCoordinator.runModal {
            let panel = NSOpenPanel()
            panel.title = L("Choose tokscale Binary")
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.showsHiddenFiles = true
            let fileManager = FileManager.default
            if fileManager.fileExists(atPath: "/opt/homebrew/bin") {
                panel.directoryURL = URL(filePath: "/opt/homebrew/bin", directoryHint: .isDirectory)
            } else if fileManager.fileExists(atPath: "/usr/local/bin") {
                panel.directoryURL = URL(filePath: "/usr/local/bin", directoryHint: .isDirectory)
            } else {
                panel.directoryURL = fileManager.homeDirectoryForCurrentUser
            }
            return panel.runModal() == .OK ? panel.url : nil
        }
        guard let url = selectedURL else { return }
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

    func keySource(forProvider providerKey: String) -> APIKeySource {
        let normalized = ProviderCatalog.normalizeProviderKey(providerKey)
        if let cached = providerKeySources[normalized] {
            return cached
        }
        return normalized == "z.ai" ? apiKeySource : .none
    }

    func hasKeychainKey(forProvider providerKey: String) -> Bool {
        let normalized = ProviderCatalog.normalizeProviderKey(providerKey)
        if let cached = providerKeychainPresence[normalized] {
            return cached
        }
        return normalized == "z.ai" ? hasKeychainAPIKey : false
    }

    func statusNotice(forProvider providerKey: String) -> QuotaStatusNotice? {
        let normalized = ProviderCatalog.normalizeProviderKey(providerKey)
        if let specific = providerStatusNotices[normalized] {
            return specific
        }
        return normalized == "z.ai" ? quotaStatusNotice : nil
    }

    func providerDisplayName(for rawKey: String) -> String {
        ProviderCatalog.displayName(for: rawKey, customProviders: quotaSettings.customProviders)
    }

    func detectedCatalogProviderKeys() -> Set<String> {
        var detected = Set<String>()
        if let inventory = installedAgentInventory {
            for entry in ProviderCatalog.allEntries
                where entry.agentIDs.contains(where: { inventory.isInstalled($0) })
            {
                detected.insert(entry.key)
            }
        }
        for quota in quotas {
            let key = ProviderCatalog.normalizeProviderKey(quota.canonicalKey)
            if ProviderCatalog.entry(for: key) != nil {
                detected.insert(key)
            }
        }
        if let agents = snapshot?.agents {
            for agent in agents where agent.all.tokens > 0 || agent.month.tokens > 0 || agent.today.tokens > 0 {
                let key = ProviderCatalog.normalizeProviderKey(agent.id)
                if ProviderCatalog.entry(for: key) != nil {
                    detected.insert(key)
                }
            }
        }
        return detected
    }

    func addProviderKey(_ rawKey: String) {
        let key = ProviderCatalog.normalizeProviderKey(rawKey)
        guard !key.isEmpty else { return }
        var next = quotaSettings
        next.addProviderKey(key)
        applyQuotaSettings(next)
        refreshAllProviderKeyStates()
        maybePollProviderStatusOnAddition(for: key)
    }

    func removeAddedProviderKey(_ rawKey: String) {
        let key = ProviderCatalog.normalizeProviderKey(rawKey)
        guard !key.isEmpty else { return }
        if settingsExpandedProviderKey == key {
            settingsExpandedProviderKey = nil
        }
        var next = quotaSettings
        next.removeAddedProviderKey(key)
        applyQuotaSettings(next)
        clearAllCredentialsAndDrafts(forProvider: key)
        pruneUnpolledProviderStatuses()
    }

    @discardableResult
    func addCustomProvider(displayName: String) -> CustomProviderEntry? {
        var next = quotaSettings
        guard let created = next.addCustomProvider(displayName: displayName) else { return nil }
        applyQuotaSettings(next)
        refreshAllProviderKeyStates()
        return created
    }

    func removeCustomProvider(key rawKey: String) {
        let key = ProviderCatalog.normalizeProviderKey(rawKey)
        guard !key.isEmpty else { return }
        if settingsExpandedProviderKey == key {
            settingsExpandedProviderKey = nil
        }
        var next = quotaSettings
        next.removeCustomProvider(key: key)
        applyQuotaSettings(next)
        clearAllCredentialsAndDrafts(forProvider: key)
    }

    private static func normalizedDraftProviderKey(_ providerKey: String) -> String {
        let normalized = ProviderCatalog.normalizeProviderKey(providerKey)
        return normalized.isEmpty ? providerKey : normalized
    }

    func providerKeyDraft(forProvider providerKey: String) -> String {
        let key = Self.normalizedDraftProviderKey(providerKey)
        return settingsProviderKeyDrafts[key] ?? ""
    }

    func setProviderKeyDraft(_ value: String, forProvider providerKey: String) {
        let key = Self.normalizedDraftProviderKey(providerKey)
        guard !key.isEmpty else { return }
        if value.isEmpty {
            settingsProviderKeyDrafts.removeValue(forKey: key)
        } else if settingsProviderKeyDrafts[key] != value {
            settingsProviderKeyDrafts[key] = value
        }
    }

    func clearProviderKeyDraft(forProvider providerKey: String) {
        let key = Self.normalizedDraftProviderKey(providerKey)
        guard !key.isEmpty else { return }
        settingsProviderKeyDrafts.removeValue(forKey: key)
    }

    func hasUnsavedProviderKeyDraft(forProvider providerKey: String) -> Bool {
        !providerKeyDraft(forProvider: providerKey)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    func extensionSecretDraft(extensionID: String, secretID: String) -> String {
        extensionSecretDraft(forSlotKey: Self.extensionSecretKey(extensionID: extensionID, secretID: secretID))
    }

    func extensionSecretDraft(forSlotKey slotKey: String) -> String {
        settingsExtensionSecretDrafts[slotKey] ?? ""
    }

    func setExtensionSecretDraft(_ value: String, extensionID: String, secretID: String) {
        setExtensionSecretDraft(
            value,
            forSlotKey: Self.extensionSecretKey(extensionID: extensionID, secretID: secretID)
        )
    }

    func setExtensionSecretDraft(_ value: String, forSlotKey slotKey: String) {
        guard !slotKey.isEmpty else { return }
        if value.isEmpty {
            settingsExtensionSecretDrafts.removeValue(forKey: slotKey)
        } else if settingsExtensionSecretDrafts[slotKey] != value {
            settingsExtensionSecretDrafts[slotKey] = value
        }
    }

    func clearExtensionSecretDraft(extensionID: String, secretID: String) {
        clearExtensionSecretDraft(forSlotKey: Self.extensionSecretKey(extensionID: extensionID, secretID: secretID))
    }

    func clearExtensionSecretDraft(forSlotKey slotKey: String) {
        guard !slotKey.isEmpty else { return }
        settingsExtensionSecretDrafts.removeValue(forKey: slotKey)
    }

    func hasUnsavedExtensionSecretDraft(extensionID: String, secretID: String) -> Bool {
        !extensionSecretDraft(extensionID: extensionID, secretID: secretID)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    var hasUnsavedProviderKeyDrafts: Bool {
        settingsProviderKeyDrafts.values.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var hasUnsavedExtensionSecretDrafts: Bool {
        settingsExtensionSecretDrafts.values.contains {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var hasUnsavedProviderOrExtensionDrafts: Bool {
        hasUnsavedProviderKeyDrafts || hasUnsavedExtensionSecretDrafts
    }

    func isTestingKeyTarget(_ targetID: String) -> Bool {
        testingKeyTargetID == targetID
    }

    static func extensionSecretKey(extensionID: String, secretID: String) -> String {
        "\(extensionID)::\(secretID)"
    }

    func extensionSecretSource(extensionID: String, secretID: String) -> APIKeySource {
        extensionSecretSources[Self.extensionSecretKey(extensionID: extensionID, secretID: secretID)] ?? .none
    }

    func hasKeychainExtensionSecret(extensionID: String, secretID: String) -> Bool {
        extensionSecretKeychainPresence[Self.extensionSecretKey(extensionID: extensionID, secretID: secretID)] ?? false
    }

    func extensionHealth(for extensionID: String) -> SourceHealth? {
        quotaHealth.sources.first { $0.source == .localExtension(id: extensionID) }
    }

    func applyAPIKeyState(_ state: APIKeyState) {
        if apiKeySource != state.source {
            apiKeySource = state.source
        }
        if hasKeychainAPIKey != state.hasKeychainKey {
            hasKeychainAPIKey = state.hasKeychainKey
        }
        if providerKeySources["z.ai"] != state.source {
            providerKeySources["z.ai"] = state.source
        }
        if providerKeychainPresence["z.ai"] != state.hasKeychainKey {
            providerKeychainPresence["z.ai"] = state.hasKeychainKey
        }
        if let current = prerequisites,
           current.apiKeySource != state.source || current.hasKeychainAPIKey != state.hasKeychainKey
        {
            prerequisites = PrerequisiteStatus(
                tokscalePath: current.tokscalePath,
                hasNpx: current.hasNpx,
                ompPath: current.ompPath,
                apiKeySource: state.source,
                hasKeychainAPIKey: state.hasKeychainKey
            )
        }
    }

    private func applyAPIKeyState(_ state: APIKeyState, ifRevisionMatches revision: UInt64) {
        guard revision == apiKeyStateRevision else { return }
        applyAPIKeyState(state)
    }

    func refreshAPIKeyState() {
        let revision = apiKeyStateRevision
        service.loadAPIKeyState { [weak self] state in
            DispatchQueue.main.async {
                guard let self else { return }
                self.applyAPIKeyState(state, ifRevisionMatches: revision)
            }
        }
    }

    func refreshAllProviderKeyStates() {
        let revision = apiKeyStateRevision
        let extensions = discoveredExtensions
        let additionalKeys = Array(
            detectedCatalogProviderKeys()
                .union(quotaSettings.addedProviderKeys)
                .union(quotaSettings.customProviders.map(\.key))
        )
        service.loadAllProviderKeyStates(
            for: extensions,
            additionalProviderKeys: additionalKeys
        ) { [weak self] sources, presence, extSources, extPresence in
            DispatchQueue.main.async {
                guard let self, revision == self.apiKeyStateRevision else { return }
                if self.providerKeySources != sources {
                    self.providerKeySources = sources
                }
                if self.providerKeychainPresence != presence {
                    self.providerKeychainPresence = presence
                }
                if self.extensionSecretSources != extSources {
                    self.extensionSecretSources = extSources
                }
                if self.extensionSecretKeychainPresence != extPresence {
                    self.extensionSecretKeychainPresence = extPresence
                }
                if let zAiSource = sources["z.ai"] {
                    self.applyAPIKeyState(
                        APIKeyState(
                            source: zAiSource,
                            hasKeychainKey: presence["z.ai"] ?? (zAiSource == .keychain)
                        )
                    )
                }
                self.refreshWebSessionKeychainPresence(for: Array(sources.keys), revision: revision)
            }
        }
    }

    struct APIKeyTestContext: Sendable {
        let targetKey: String
        let targetID: String
        let revision: UInt64
        var authMode: ProviderAuthMode?
        var generation: UInt64 = 0
    }

    @discardableResult
    func saveAPIKeyOnly(
        _ rawKey: String,
        forProvider providerKey: String
    ) async -> Bool {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let targetKey = ProviderCatalog.normalizeProviderKey(providerKey)
        guard !targetKey.isEmpty else { return false }
        let targetID = "provider:\(targetKey)"
        apiKeyStateRevision &+= 1
        let revision = apiKeyStateRevision
        testingKeyTargetID = targetID
        isTestingAPIKey = true
        providerStatusNotices.removeValue(forKey: targetKey)
        let (saved, state) = await withCheckedContinuation { continuation in
            service.saveAPIKeyToKeychain(trimmed, forProvider: targetKey) { saved, state in
                continuation.resume(returning: (saved, state))
            }
        }
        guard revision == apiKeyStateRevision else { return false }
        isTestingAPIKey = false
        if testingKeyTargetID == targetID {
            testingKeyTargetID = nil
        }
        if saved {
            providerKeySources[targetKey] = state.source
            providerKeychainPresence[targetKey] = state.hasKeychainKey
            updateWebCredentialPresence(for: targetKey, hasAPIKey: state.hasKeychainKey)
            if providerKeyDraft(forProvider: targetKey).trimmingCharacters(in: .whitespacesAndNewlines) == trimmed {
                clearProviderKeyDraft(forProvider: targetKey)
            }
            providerStatusNotices[targetKey] = saveNoticeForSavedAPIKey(forProvider: targetKey)
        } else {
            providerStatusNotices[targetKey] = QuotaStatusNotice(
                kind: .error,
                message: L("Failed to save API key to Keychain")
            )
        }
        onUpdate?()
        return saved
    }

    @discardableResult
    func saveAndTestAPIKey(
        _ rawKey: String,
        forProvider providerKey: String = "z.ai",
        customEndpoint: CustomProviderEndpointConfig? = nil
    ) async -> Bool {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let normalized = ProviderCatalog.normalizeProviderKey(providerKey)
        let targetKey = normalized.isEmpty ? providerKey : normalized
        let targetID = "provider:\(targetKey)"
        apiKeyStateRevision &+= 1
        let context = APIKeyTestContext(
            targetKey: targetKey,
            targetID: targetID,
            revision: apiKeyStateRevision,
            authMode: .apiKey
        )
        quotaNoticeGeneration &+= 1
        testingKeyTargetID = targetID
        isTestingAPIKey = true
        providerStatusNotices.removeValue(forKey: targetKey)
        if targetKey == "z.ai" {
            quotaStatusNotice = nil
        }
        let (saved, state) = await withCheckedContinuation { continuation in
            service.saveAPIKeyToKeychain(trimmed, forProvider: targetKey) { saved, state in
                continuation.resume(returning: (saved, state))
            }
        }
        let handled = handleSaveAPIKeyResult(
            saved: saved,
            state: state,
            context: context,
            customEndpoint: customEndpoint
        )
        if handled,
           providerKeyDraft(forProvider: targetKey).trimmingCharacters(in: .whitespacesAndNewlines) == trimmed
        {
            clearProviderKeyDraft(forProvider: targetKey)
        }
        return handled
    }

    private func handleSaveAPIKeyResult(
        saved: Bool,
        state: APIKeyState,
        context: APIKeyTestContext,
        customEndpoint: CustomProviderEndpointConfig? = nil
    ) -> Bool {
        guard context.revision == apiKeyStateRevision else { return false }
        guard saved else {
            isTestingAPIKey = false
            if testingKeyTargetID == context.targetID {
                testingKeyTargetID = nil
            }
            quotaNoticeGeneration &+= 1
            let notice = QuotaStatusNotice(kind: .error, message: L("Failed to save API key to Keychain"))
            providerStatusNotices[context.targetKey] = notice
            if context.targetKey == "z.ai" {
                quotaStatusNotice = notice
            }
            return false
        }
        providerKeySources[context.targetKey] = state.source
        providerKeychainPresence[context.targetKey] = state.hasKeychainKey
        updateWebCredentialPresence(for: context.targetKey, hasAPIKey: state.hasKeychainKey)
        if context.targetKey == "z.ai" {
            applyAPIKeyState(state)
        }
        quotaNoticeGeneration &+= 1
        runProviderConnectionProbe(context: context, fromSave: true, customEndpoint: customEndpoint)
        return true
    }

    func clearKeychainCredential<Value>(
        delete: (@escaping (Value) -> Void) -> Void,
        applyClearedState: @escaping @MainActor (Store, Value) -> Void
    ) {
        apiKeyStateRevision &+= 1
        let revision = apiKeyStateRevision
        quotaFetchGeneration &+= 1
        quotaNoticeGeneration &+= 1
        isQuotaRefreshing = false
        isTestingAPIKey = false
        testingKeyTargetID = nil
        delete { [weak self] value in
            DispatchQueue.main.async {
                guard let self, revision == self.apiKeyStateRevision else { return }
                applyClearedState(self, value)
                self.maybeFetchQuota(force: true, immediateWidgetReload: true)
                self.onUpdate?()
            }
        }
    }

    func clearSavedAPIKey(forProvider providerKey: String = "z.ai") {
        let canonical = SubscriptionAttribution.canonicalKey(for: providerKey)
        let targetKey = canonical.isEmpty ? providerKey : canonical
        clearProviderKeyDraft(forProvider: targetKey)
        providerStatusNotices.removeValue(forKey: targetKey)
        if targetKey == "z.ai" {
            quotaStatusNotice = nil
        }
        clearKeychainCredential(
            delete: { completion in
                service.deleteAPIKeyFromKeychain(forProvider: targetKey) { _, state in
                    completion(state)
                }
            },
            applyClearedState: { store, state in
                store.providerKeySources[targetKey] = state.source
                store.providerKeychainPresence[targetKey] = state.hasKeychainKey
                store.updateWebCredentialPresence(for: targetKey, hasAPIKey: state.hasKeychainKey)
                if targetKey == "z.ai" {
                    store.applyAPIKeyState(state)
                }
            }
        )
    }

    @discardableResult
    func saveAndTestExtensionSecret(
        _ rawValue: String,
        extensionID: String,
        secretID: String
    ) async -> Bool {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let targetID = "ext:\(extensionID):\(secretID)"
        let slot = Self.extensionSecretKey(extensionID: extensionID, secretID: secretID)
        apiKeyStateRevision &+= 1
        let revision = apiKeyStateRevision
        quotaNoticeGeneration &+= 1
        testingKeyTargetID = targetID
        isTestingAPIKey = true
        extensionStatusNotices.removeValue(forKey: extensionID)
        let saved = await withCheckedContinuation { continuation in
            service.saveExtensionSecret(trimmed, extensionID: extensionID, secretID: secretID) { saved in
                continuation.resume(returning: saved)
            }
        }
        let handled = handleSaveExtensionSecretResult(
            saved: saved,
            extensionID: extensionID,
            targetID: targetID,
            slot: slot,
            revision: revision
        )
        if handled, extensionSecretDraft(forSlotKey: slot).trimmingCharacters(in: .whitespacesAndNewlines) == trimmed {
            clearExtensionSecretDraft(forSlotKey: slot)
        }
        return handled
    }

    private func handleSaveExtensionSecretResult(
        saved: Bool,
        extensionID: String,
        targetID: String,
        slot: String,
        revision: UInt64
    ) -> Bool {
        guard revision == apiKeyStateRevision else { return false }
        guard saved else {
            isTestingAPIKey = false
            if testingKeyTargetID == targetID {
                testingKeyTargetID = nil
            }
            quotaNoticeGeneration &+= 1
            extensionStatusNotices[extensionID] = QuotaStatusNotice(
                kind: .error,
                message: L("Failed to save API key to Keychain")
            )
            return false
        }
        extensionSecretSources[slot] = .keychain
        extensionSecretKeychainPresence[slot] = true
        quotaFetchGeneration &+= 1
        quotaNoticeGeneration &+= 1
        let generation = quotaFetchGeneration
        isQuotaRefreshing = true
        service.fetchQuota(
            profiles: accountProfiles,
            customProviders: quotaSettings.customProviders,
            customProviderEnvVars: quotaSettings.customProviderEnvVars
        ) { [weak self] result, fetchedKeyState in
            DispatchQueue.main.async {
                guard let self,
                      revision == self.apiKeyStateRevision,
                      generation == self.quotaFetchGeneration else { return }
                self.isQuotaRefreshing = false
                self.isTestingAPIKey = false
                if self.testingKeyTargetID == targetID {
                    self.testingKeyTargetID = nil
                }
                self.lastQuotaFetch = self.now()
                self.applyAPIKeyState(fetchedKeyState)
                self.handleExtensionSecretTestResult(result, extensionID: extensionID)
                self.persistSnapshotCache()
                self.syncWidgetSnapshot(immediateReload: true)
                self.onUpdate?()
            }
        }
        return true
    }

    private func handleExtensionSecretTestResult(_ result: Result<QuotaFetchResult, Error>, extensionID: String) {
        switch result {
        case let .success(payload):
            applyQuotaFetchResult(.success(payload))
            let health = payload.sourceHealth.first { $0.source == .localExtension(id: extensionID) }
            if health?.status == .healthy {
                extensionStatusNotices[extensionID] = QuotaStatusNotice(
                    kind: .success,
                    message: L("Secret saved — extension updated")
                )
            } else if let health, health.status == .failed {
                let rawMessage = health.message ?? health.summaryText()
                extensionStatusNotices[extensionID] = QuotaStatusNotice(
                    kind: .error,
                    message: ZMeterLogger.redact(rawMessage)
                )
            } else {
                extensionStatusNotices[extensionID] = QuotaStatusNotice(
                    kind: .warning,
                    message: L("Secret saved — extension reported an error")
                )
            }
        case let .failure(error):
            applyQuotaFetchResult(.failure(error))
            let underlying = (error as? QuotaFetchFailure)?.underlying ?? error
            extensionStatusNotices[extensionID] = QuotaStatusNotice(
                kind: .error,
                message: ZMeterLogger.redact(Self.conciseQuotaErrorMessage(from: underlying, apiKeySource: .keychain))
            )
        }
    }

    func clearSavedExtensionSecret(extensionID: String, secretID: String) {
        clearExtensionSecretDraft(extensionID: extensionID, secretID: secretID)
        apiKeyStateRevision &+= 1
        let revision = apiKeyStateRevision
        quotaFetchGeneration &+= 1
        quotaNoticeGeneration &+= 1
        isQuotaRefreshing = false
        isTestingAPIKey = false
        testingKeyTargetID = nil
        extensionStatusNotices.removeValue(forKey: extensionID)
        service.deleteExtensionSecret(extensionID: extensionID, secretID: secretID) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, revision == self.apiKeyStateRevision else { return }
                self.refreshAllProviderKeyStates()
                self.maybeFetchQuota(force: true, immediateWidgetReload: true)
                self.onUpdate?()
            }
        }
    }

    func refreshDiscoveredExtensions(
        forceRefresh: Bool = false,
        fetchQuotaAfter: Bool = false,
        notifyIfChangedOnly: Bool = false
    ) {
        extensionDiscoveryGeneration &+= 1
        let generation = extensionDiscoveryGeneration
        service.discoverExtensions(forceRefresh: forceRefresh) { [weak self] discovered in
            DispatchQueue.main.async {
                guard let self, generation == self.extensionDiscoveryGeneration else { return }
                let changed = self.discoveredExtensions != discovered
                if changed {
                    self.discoveredExtensions = discovered
                }
                if changed || !notifyIfChangedOnly {
                    self.refreshAllProviderKeyStates()
                }
                if fetchQuotaAfter {
                    self.maybeFetchQuota(force: true)
                }
                if changed || !notifyIfChangedOnly {
                    self.onUpdate?()
                }
            }
        }
    }

    func setExtensionEnabled(_ enabled: Bool, extensionID: String) {
        service.setExtensionEnabled(enabled, extensionID: extensionID)
        discoveredExtensions = discoveredExtensions.map { ext in
            guard ext.id == extensionID else { return ext }
            return DiscoveredExtension(
                id: ext.id,
                directoryURL: ext.directoryURL,
                manifest: ext.manifest,
                executablePath: ext.executablePath,
                arguments: ext.arguments,
                validationError: ext.validationError,
                isEnabled: ext.isValid && enabled
            )
        }
        extensionStatusNotices.removeValue(forKey: extensionID)
        refreshAllProviderKeyStates()
        refreshDiscoveredExtensions(notifyIfChangedOnly: true)
        maybeFetchQuota(force: true)
        onUpdate?()
    }

    func reloadExtensions() {
        extensionStatusNotices.removeAll()
        refreshDiscoveredExtensions(forceRefresh: true, fetchQuotaAfter: true)
        onUpdate?()
    }

    func openExtensionsFolder() {
        let dirURL = service.extensionsDirectoryURL
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dirURL)
    }

    static func conciseQuotaErrorMessage(
        from error: Error,
        apiKeySource: APIKeySource,
        credentialSource: AccountProfileCredentialSource? = nil,
        chinese: Bool = prefersChinese
    ) -> String {
        if let profileError = error as? AccountProfileQuotaError {
            return profileError.localizedDescription(chinese: chinese)
        }
        if let directError = error as? DirectAPIBalanceError {
            if case .rateLimited = directError {
                return L("Quota request rate limited", chinese: chinese)
            }
        }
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
                return conciseExecutionFailedMessage(
                    code: code,
                    rawMessage: rawMessage,
                    apiKeySource: apiKeySource,
                    credentialSource: credentialSource,
                    chinese: chinese
                )
            }
        }
        return Self.fallbackQuotaErrorMessage(from: error, chinese: chinese)
    }

    func dismissQuotaWarning() {
        quotaHealth.isDismissed = true
    }

    func openLogs() {
        ZMeterLogger.shared.revealLogInFinder()
    }

    @discardableResult
    func copyDiagnostics() -> Task<String, Never> {
        let health = quotaHealth
        let lastFetch = lastSuccessfulQuotaFetch
        let currentError = errorMessage
        return Task { @MainActor [weak self] in
            let bundle = await ZMeterLogger.shared.copyDiagnosticsToPasteboard(
                quotaHealth: health,
                lastSuccessfulQuotaFetch: lastFetch,
                errorMessage: currentError
            )
            guard let self else { return bundle }
            let notice = ExportNotice(copiedLabel: L("diagnostics"))
            presentExportNotice(notice)
            announceClipboardNotice(notice)
            return bundle
        }
    }

    private func announceClipboardNotice(_ notice: ExportNotice) {
        guard let app = NSApp else { return }
        let message = ExportNoticeBanner.message(for: notice)
        NSAccessibility.post(
            element: app,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.high.rawValue
            ]
        )
    }

    func openTroubleshootingGuide() {
        ZMeterLogger.shared.openTroubleshootingGuide()
    }

    func notifyExported(url: URL, detail: String? = nil) {
        presentExportNotice(ExportNotice(url: url, detail: detail))
    }

    func notifyCopiedImage(label: String) {
        presentExportNotice(ExportNotice(copiedLabel: label))
    }

    private func presentExportNotice(_ notice: ExportNotice) {
        exportNotice = notice
        exportNoticeWorkItem?.cancel()
        exportNoticeWorkItem = nil
        if isPopoverOpen {
            scheduleExportNoticeDismiss(for: notice.id)
        }
    }

    private func scheduleExportNoticeDismiss(for noticeID: UUID) {
        exportNoticeWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, exportNotice?.id == noticeID else { return }
            exportNotice = nil
            exportNoticeWorkItem = nil
        }
        exportNoticeWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + exportNoticeDismissDelay, execute: item)
    }

    func dismissExportNotice() {
        exportNoticeWorkItem?.cancel()
        exportNoticeWorkItem = nil
        exportNotice = nil
    }

    func beginExport() {
        activeExportCount += 1
        if !isExporting {
            isExporting = true
        }
    }

    func endExport() {
        guard activeExportCount > 0 else { return }
        activeExportCount -= 1
        if activeExportCount == 0, isExporting {
            isExporting = false
        }
    }

    func setExporting(_ exporting: Bool) {
        if exporting {
            beginExport()
        } else {
            endExport()
        }
    }

    func dismissSetupNotice() {
        setupNotice = nil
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

    func setStatusBarSourceMode(_ mode: StatusBarQuotaSourceMode) {
        var next = quotaSettings
        next.setStatusBarSourceMode(mode)
        applyQuotaSettings(next)
    }

    func setStatusBarLayoutMode(_ mode: StatusBarLayoutMode) {
        var next = quotaSettings
        next.setStatusBarLayoutMode(mode)
        applyQuotaSettings(next)
    }

    func setStatusBarReadoutMode(_ mode: StatusBarReadoutMode) {
        var next = quotaSettings
        next.setReadoutMode(mode)
        applyQuotaSettings(next)
    }

    func setStatusBarReadoutLayout(_ layout: StatusBarReadoutLayout) {
        var next = quotaSettings
        next.setReadoutLayout(layout)
        applyQuotaSettings(next)
    }

    func setStatusBarProviderReadoutLayout(_ layout: StatusBarReadoutLayout?, forProvider canonicalKey: String) {
        var next = quotaSettings
        next.setProviderReadoutLayout(layout, forProvider: canonicalKey)
        applyQuotaSettings(next)
    }

    func setStatusBarQuotaOrientation(_ orientation: StatusBarQuotaOrientation) {
        var next = quotaSettings
        next.setQuotaOrientation(orientation)
        applyQuotaSettings(next)
    }

    func setResetTimeDisplayStyle(_ style: ResetTimeDisplayStyle) {
        var next = quotaSettings
        next.setResetTimeDisplayStyle(style)
        applyQuotaSettings(next)
    }

    func setDefaultProviderStyle(_ style: StatusBarProviderStyle) {
        var next = quotaSettings
        next.setDefaultProviderStyle(style)
        applyQuotaSettings(next)
    }

    func setStatusBarProviderStyle(_ style: StatusBarProviderStyle?, forProvider canonicalKey: String) {
        var next = quotaSettings
        next.setProviderStyle(style, forProvider: canonicalKey)
        applyQuotaSettings(next)
    }

    func toggleStatusBarProvider(_ canonicalKey: String) {
        var next = quotaSettings
        next.toggleStatusBarProvider(canonicalKey, detected: quotas, context: quotaDefaultContext)
        applyQuotaSettings(next)
    }

    func moveStatusBarProvider(_ canonicalKey: String, offset: Int) {
        performProviderOrderMutation(undoMessage: L("Provider order updated")) { next in
            next.moveStatusBarProvider(canonicalKey, offset: offset, detected: quotas, context: quotaDefaultContext)
        }
    }

    func toggleTodayCardProvider(_ canonicalKey: String) {
        var next = quotaSettings
        next.toggleTodayCardProvider(canonicalKey, detected: quotas, context: quotaDefaultContext)
        applyQuotaSettings(next)
    }

    func hideQuotaProvider(_ canonicalKey: String) {
        var next = quotaSettings
        next.hideProvider(canonicalKey, detected: quotas, context: quotaDefaultContext)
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

    func setAppLanguage(_ language: AppLanguagePreference) {
        var next = quotaSettings
        next.setAppLanguage(language)
        applyQuotaSettings(next)
    }

    func setRefreshInterval(_ interval: RefreshInterval) {
        var next = quotaSettings
        next.setRefreshInterval(interval)
        applyQuotaSettings(next)
        syncAutoRefreshConstraintReason()
        scheduleNextRefresh()
    }

    func setPaceSchedule(_ schedule: QuotaPaceSchedule) {
        var next = quotaSettings
        next.setPaceSchedule(schedule)
        applyQuotaSettings(next)
    }

    func setKeepAwakeMode(_ mode: KeepAwakeMode) {
        var next = quotaSettings
        next.setKeepAwakeMode(mode)
        applyQuotaSettings(next)
    }

    func setKeepAwakeCooldownMinutes(_ minutes: Int) {
        var next = quotaSettings
        next.setKeepAwakeCooldownMinutes(minutes)
        applyQuotaSettings(next)
    }

    func setKeepAwakePreventDisplaySleep(_ prevent: Bool) {
        var next = quotaSettings
        next.setKeepAwakePreventDisplaySleep(prevent)
        applyQuotaSettings(next)
    }

    func retryKeepAwake() {
        keepAwakeController.reconcile()
    }

    func releaseKeepAwake() {
        keepAwakeController.releaseAll()
    }

    func syncKeepAwake() {
        keepAwakeController.update(
            KeepAwakeInputs(
                mode: quotaSettings.keepAwakeMode,
                cooldownMinutes: quotaSettings.keepAwakeCooldownMinutes,
                preventDisplaySleep: quotaSettings.keepAwakePreventDisplaySleep,
                hasLiveAgents: !liveAgents.isEmpty,
                lastActiveSeen: lastLiveAgentSeen
            )
        )
    }

    enum HotkeyTarget {
        case global
        case cycleProvider
    }

    private struct HotkeyBinding {
        let current: () -> GlobalHotkey?
        let opposing: () -> GlobalHotkey?
        let setState: (GlobalHotkeyRegistrationState) -> Void
        let onCommit: ((GlobalHotkey?) -> Bool)?
        let onChange: ((GlobalHotkey?) -> Void)?
        let apply: (inout QuotaDisplaySettings, GlobalHotkey?) -> Void
    }

    @discardableResult
    func setGlobalHotkey(_ hotkey: GlobalHotkey?) -> Bool {
        commitHotkey(hotkey, for: .global)
    }

    func commitHotkey(_ hotkey: GlobalHotkey?, for target: HotkeyTarget) -> Bool {
        let sanitized: GlobalHotkey?
        if let hotkey {
            guard let valid = hotkey.sanitized else {
                return false
            }
            sanitized = valid
        } else {
            sanitized = nil
        }

        let binding = hotkeyBinding(for: target)
        if let sanitized, sanitized == binding.opposing() {
            onGlobalHotkeyCaptureChange?(false)
            binding.setState(
                .conflict(
                    rejected: sanitized,
                    retained: binding.current(),
                    status: GlobalHotkeyManager.conflictStatus
                )
            )
            return false
        }

        if let onCommit = binding.onCommit {
            guard onCommit(sanitized) else {
                return false
            }
        }

        var next = quotaSettings
        binding.apply(&next, sanitized)
        applyQuotaSettings(next)
        binding.onChange?(binding.current())
        return true
    }

    private func hotkeyBinding(for target: HotkeyTarget) -> HotkeyBinding {
        switch target {
        case .global:
            HotkeyBinding(
                current: { self.quotaSettings.globalHotkey },
                opposing: { self.quotaSettings.cycleProviderHotkey },
                setState: { self.globalHotkeyState = $0 },
                onCommit: onGlobalHotkeyCommit,
                onChange: onGlobalHotkeyChange,
                apply: { $0.setGlobalHotkey($1) }
            )
        case .cycleProvider:
            HotkeyBinding(
                current: { self.quotaSettings.cycleProviderHotkey },
                opposing: { self.quotaSettings.globalHotkey },
                setState: { self.cycleProviderHotkeyState = $0 },
                onCommit: onCycleProviderHotkeyCommit,
                onChange: onCycleProviderHotkeyChange,
                apply: { $0.setCycleProviderHotkey($1) }
            )
        }
    }

    private func dispatchHotkeyReload(for target: HotkeyTarget) {
        let binding = hotkeyBinding(for: target)
        let hotkey = binding.current()
        if let onCommit = binding.onCommit {
            _ = onCommit(hotkey)
        } else {
            binding.onChange?(hotkey)
        }
    }

    func setGlobalHotkeyCaptureActive(_ capturing: Bool, resumeHotkey: Bool = true) {
        guard isRecordingGlobalHotkey != capturing else { return }
        isRecordingGlobalHotkey = capturing
        if capturing || resumeHotkey {
            onGlobalHotkeyCaptureChange?(capturing)
        }
    }

    func dismissPopover() {
        onDismissPopover?()
    }

    func applyQuotaSettings(_ next: QuotaDisplaySettings) {
        let sanitized = next.sanitized
        guard sanitized != quotaSettings else { return }
        let previous = quotaSettings
        let previousMode = statusBarState.content.mode
        let languageChanged = previous.appLanguage != sanitized.appLanguage
        let keychainAccessChanged = previous.disableKeychainAccess != sanitized.disableKeychainAccess
        let networkProxyChanged = previous.networkProxyURL != sanitized.networkProxyURL
        if languageChanged {
            AppLanguage.setUserPreference(sanitized.appLanguage)
            SharedDateFormatter.invalidateFormatterCache()
        }
        if keychainAccessChanged {
            KeychainAccessPolicy.setUserPreferenceDisabled(sanitized.disableKeychainAccess)
        }
        if networkProxyChanged {
            NetworkProxyConfiguration.setActiveProxyURL(sanitized.networkProxyURL)
        }
        withPrecomputedQuotaDefaultContext { context in
            quotaSettings = sanitized
            QuotaDisplayPersistence.save(sanitized, to: defaults)
            if keychainAccessChanged {
                refreshAllKeychainBackedStates()
            }
            syncKeepAwake()
            let nextMode = statusBarState.content.mode
            persistSnapshotCache(
                context: context,
                statusBarProviderKeys: nextMode.displayedQuotas.map(\.accountKey),
                reusedCachedSnapshot: localAPIServer != nil ? localAPIStateBox.snapshot.cachedSnapshot : nil
            )
            let widgetDisplayChanged = previousMode != nextMode
                || previous.hiddenProviderKeys != sanitized.hiddenProviderKeys
                || previous.providerStyles != sanitized.providerStyles
                || previous.defaultProviderStyle != sanitized.defaultProviderStyle
                || previous.resetTimeDisplayStyle != sanitized.resetTimeDisplayStyle
                || previous.paceSchedule != sanitized.paceSchedule
                || previous.dailySpendCapUSD != sanitized.dailySpendCapUSD
                || previous.monthlySpendCapUSD != sanitized.monthlySpendCapUSD
                || previous.preferredCurrency != sanitized.preferredCurrency
                || previous.highContrastStatusColors != sanitized.highContrastStatusColors
                || previous.statusColorOverrides != sanitized.statusColorOverrides
                || languageChanged
            if widgetDisplayChanged {
                syncWidgetSnapshot(immediateReload: true, context: context)
            }
            onUpdate?()
        }
    }

    func makeWidgetSnapshot(now: Date? = nil, context: QuotaDefaultContext? = nil) -> WidgetSnapshot {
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
        let resolvedContext = context ?? quotaDefaultContext
        return WidgetSnapshot(
            generatedAt: timestamp,
            tokenTotals: totals,
            quotas: quotas,
            displaySettings: quotaSettings,
            isQuotaStale: quotaHealth.isDegraded,
            lastSuccessfulQuotaFetch: lastSuccessfulQuotaFetch,
            subscribedProviderKeys: Array(resolvedContext.subscribedProviderKeys),
            providerTokenUsage: resolvedContext.providerTokenUsage,
            dailyUsageHistory: makeWidgetDailyUsageHistory(),
            spendBudget: makeWidgetSpendBudget(at: timestamp),
            currencyContext: WidgetCurrencyContext(displayContext: currencyDisplayContext),
            quotaBurndown: makeWidgetQuotaBurndown()
        )
    }

    func syncWidgetSnapshot(
        now: Date? = nil,
        immediateReload: Bool = false,
        context: QuotaDefaultContext? = nil
    ) {
        let widgetSnapshot = makeWidgetSnapshot(now: now, context: context)
        let fingerprint = widgetSnapshot.renderFingerprint
        if fingerprint == lastSyncedWidgetFingerprint {
            if immediateReload, isWidgetWriteInFlight {
                pendingWidgetImmediateReload = true
            }
            return
        }
        lastSyncedWidgetFingerprint = fingerprint
        pendingWidgetWriteGeneration &+= 1
        let generation = pendingWidgetWriteGeneration
        pendingWidgetImmediateReload = pendingWidgetImmediateReload || immediateReload
        isWidgetWriteInFlight = true

        widgetSnapshotStore.saveAsync(widgetSnapshot) { [weak self] saved in
            DispatchQueue.main.async {
                guard let self, self.pendingWidgetWriteGeneration == generation else { return }
                self.isWidgetWriteInFlight = false
                let shouldReloadImmediately = self.pendingWidgetImmediateReload
                self.pendingWidgetImmediateReload = false
                if saved {
                    self.widgetReloader.scheduleReload(immediate: shouldReloadImmediately)
                } else if self.lastSyncedWidgetFingerprint == fingerprint {
                    self.lastSyncedWidgetFingerprint = nil
                }
            }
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

    func rebuildSnapshotForPricingChange() {
        guard baseJSON != nil else { return }
        pendingSnapshotRebuild = true
        if !snapshotRebuildInflight {
            startSnapshotRebuild()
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
        let projectUsage = projectUsage
        let customBuilder = customSnapshotBuilder
        let pricingResolver = localPricingResolver

        snapshotQueue.async { [weak self] in
            let built: UsageSnapshot
            if let customBuilder {
                var custom = customBuilder(baseJSON, autoclaw, deveco, t3, antigravity)
                let mergedProjects = (projectUsage ?? ProjectUsageSummary()).merging(t3?.projectUsage)
                if !mergedProjects.isEmpty {
                    custom = custom.withProjectUsage(mergedProjects)
                }
                built = custom
            } else {
                built = SnapshotBuilder.build(
                    from: baseJSON,
                    autoclaw: autoclaw,
                    deveco: deveco,
                    t3: t3,
                    antigravity: antigravity,
                    projectUsage: projectUsage,
                    pricingResolver: pricingResolver
                )
            }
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
            let immediateReload = pendingImmediateWidgetReloadOnRebuild
            pendingImmediateWidgetReloadOnRebuild = false
            persistSnapshotCache()
            syncWidgetSnapshot(immediateReload: immediateReload)
            if localPricingResolver.hasUnpricedCloudRow(in: built.dailyContributions) {
                maybeRefreshModelPricingCatalog(reason: .unpricedModel)
            }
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
        return now().timeIntervalSince(lastTimestamp) >= activeWindow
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

        let sameRevision = summary.dailyRevision > 0 && previous?.dailyRevision == summary.dailyRevision
        let dailyChanged = sameRevision ? false : (previous?.daily ?? [:]) != summary.daily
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

        let sameRevision = previous?.revision != nil && previous?.revision == normalized?.revision
        let dailyChanged = sameRevision ? false : (previous?.daily ?? [:]) != (normalized?.daily ?? [:])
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

        let sameRevision = (normalized?.dailyRevision ?? 0) > 0
            && previous?.dailyRevision == normalized?.dailyRevision
        let dailyChanged = sameRevision ? false : (previous?.daily ?? [:]) != (normalized?.daily ?? [:])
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

    func applyProjectUsageSummary(_ summary: ProjectUsageSummary) {
        let previous = projectUsage
        let normalized: ProjectUsageSummary? = summary.isEmpty ? nil : summary
        projectUsage = normalized
        let sameRevision = (normalized?.revision ?? 0) > 0 && previous?.revision == normalized?.revision
        let changed = sameRevision ? false : previous?.daily != normalized?.daily
        if changed {
            scheduleFlush(needsSnapshotRebuild: true)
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
            refreshLocalRuntimes(force: false)
            syncProviderStatusesForDetectedInventory()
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

    private func fetchWorkingAgents(forceFullScan: Bool = false) {
        // "working now" doesn't need minute precision: refresh it at most
        // every 2 minutes, on top of the (already adaptive) graph cadence
        AutoClawReader.shared.summary(forceFullScan: forceFullScan) { [weak self] summary in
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
        refreshOmpIfNeeded()
        refreshLocalRuntimes(force: forceFullScan)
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
        AntigravityReader.shared.summary(forceFullScan: forceFullScan) { [weak self] summary in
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
        projectScanner.summary(forceFullScan: forceFullScan) { [weak self] summary in
            DispatchQueue.main.async {
                guard let self else { return }
                self.applyProjectUsageSummary(summary)
            }
        }
        fetchHourlyActivityIfNeeded()
    }

    func refreshOmpIfNeeded() {
        let isOmpActive = currentHourByClient[OmpReader.clientID] != nil
        ompReader.refreshSummaryIfNeeded(isActive: isOmpActive) { [weak self] outcome in
            DispatchQueue.main.async {
                guard let self else { return }
                self.lastOmpSessionRootMtime = outcome.sessionRootModificationDate
                guard let summary = outcome.summary else {
                    if self.omp == nil {
                        self.omp = OmpSummary()
                        self.checkDebugExport()
                    }
                    return
                }
                if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                    print("[ZMeter] omp live models: \(summary.liveModels)")
                }
                self.applyOmpSummary(summary)
            }
        }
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
        let updated = LiveAgentResolver.currentHourByClient(from: entries)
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
        if currentHourByClient[OmpReader.clientID] != nil {
            refreshOmpIfNeeded()
        }
        if pendingHourlyBreakdown {
            pendingHourlyBreakdown = false
            if isPopoverOpen {
                performPopoverRefreshIfAllowed(.hourlyBreakdown)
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
        let currentTime = now()
        let resolution = LiveAgentResolver.resolve(
            snapshot: snapshot,
            currentHourByClient: currentHourByClient,
            readers: LiveAgentResolver.ReaderSummaries(
                autoclaw: autoclaw,
                omp: omp,
                deveco: deveco,
                antigravity: antigravity,
                t3Summary: t3,
                openchamber: openchamber,
                localRuntimes: localRuntimes
            ),
            now: currentTime,
            isAgentInstalled: { self.isAgentInstalled($0) || self.isMonitoredLocalRuntimeID($0) }
        )
        if resolution.hasActiveAgents {
            lastActiveSeen = currentTime
        }
        if !resolution.liveAgents.isEmpty {
            lastLiveAgentSeen = lastActiveSeen
        }
        if resolution.liveAgents != liveAgents {
            liveAgents = resolution.liveAgents
        }
        syncKeepAwake()
    }

    func maybeFetchQuota(
        force: Bool,
        immediateWidgetReload: Bool = false,
        ignoreBackoff: Bool = false
    ) {
        if isQuotaRefreshing || isTestingAPIKey { return }
        if !force, let lastQuotaFetch, now().timeIntervalSince(lastQuotaFetch) < quotaTTL { return }
        quotaFetchGeneration &+= 1
        let generation = quotaFetchGeneration
        let noticeGeneration = quotaNoticeGeneration
        isQuotaRefreshing = true
        let keyRevision = apiKeyStateRevision
        service.fetchQuota(
            profiles: accountProfiles,
            customProviders: quotaSettings.customProviders,
            customProviderEnvVars: quotaSettings.customProviderEnvVars,
            ignoreBackoff: ignoreBackoff
        ) { [weak self] result, keyState in
            DispatchQueue.main.async {
                guard let self, self.quotaFetchGeneration == generation else { return }
                self.isQuotaRefreshing = false
                self.lastQuotaFetch = self.now()
                self.applyAPIKeyState(keyState, ifRevisionMatches: keyRevision)
                self.applyQuotaFetchResult(result)
                if self.quotaNoticeGeneration == noticeGeneration {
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
                                message: Self.conciseQuotaErrorMessage(
                                    from: underlying,
                                    apiKeySource: self.apiKeySource
                                )
                            )
                        }
                    }
                }
                self.persistSnapshotCache()
                self.syncWidgetSnapshot(immediateReload: immediateWidgetReload)
                self.onUpdate?()
            }
        }
    }

    func persistSnapshotCache(
        at now: Date? = nil,
        context: QuotaDefaultContext? = nil,
        statusBarProviderKeys: [String]? = nil,
        reusedCachedSnapshot: CachedSnapshot? = nil
    ) {
        guard snapshot != nil || !quotas.isEmpty else { return }
        let timestamp = now ?? self.now()
        let cached: CachedSnapshot
        if let reused = reusedCachedSnapshot {
            cached = CachedSnapshot(
                schemaVersion: reused.schemaVersion,
                generatedAt: timestamp,
                quotaUpdatedAt: reused.quotaUpdatedAt,
                isQuotaStale: reused.isQuotaStale,
                activeDays: reused.activeDays,
                today: reused.today,
                week: reused.week,
                month: reused.month,
                all: reused.all,
                agents: reused.agents,
                liveAgents: reused.liveAgents,
                quotas: reused.quotas,
                statusBarProviderKeys: reused.statusBarProviderKeys,
                periodProjects: reused.periodProjects,
                localRuntimes: []
            )
        } else {
            cachedSnapshotBuildCount += 1
            let resolvedKeys = statusBarProviderKeys
                ?? statusBarQuotas(using: context ?? quotaDefaultContext).map(\.accountKey)
            cached = CachedSnapshot.from(
                snapshot: snapshot,
                quotas: quotas,
                quotaUpdatedAt: lastSuccessfulQuotaFetch,
                isQuotaStale: quotaHealth.isDegraded,
                liveAgents: liveAgents,
                statusBarProviderKeys: resolvedKeys,
                generatedAt: timestamp
            )
        }
        if let last = lastPersistedCachedSnapshot, last.hasSameSemanticContent(as: cached) {
            let elapsed = timestamp.timeIntervalSince(last.generatedAt)
            if elapsed >= 0, elapsed < Self.snapshotCacheHeartbeatInterval {
                return
            }
        }
        lastPersistedCachedSnapshot = cached
        snapshotCache.writeAsync(cached)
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
            setPortablePreferencesNotice(
                kind: .success,
                message: String(format: L("Exported to %@"), url.lastPathComponent),
                autoDismissAfter: 5
            )
            return .success(bundle)
        } catch {
            showPortablePreferencesError(error)
            return .failure(error)
        }
    }

    func importPortablePreferences() {
        let selectedURL: URL? = ModalPanelCoordinator.runModal {
            let panel = NSOpenPanel()
            panel.title = L("Import Portable Preferences")
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.allowedContentTypes = [.json]
            return panel.runModal() == .OK ? panel.url : nil
        }
        guard let url = selectedURL else { return }
        _ = stagePortablePreferencesImport(from: url)
    }

    @discardableResult
    func stagePortablePreferencesImport(
        from url: URL
    ) -> Result<PortablePreferencesImportPreview, Error> {
        do {
            let bundle = try PortablePreferencesStore.readBundle(from: url)
            let preview = PortablePreferencesImportPreview(
                fileURL: url,
                bundle: bundle,
                currentSettings: quotaSettings,
                currentSubscriptions: subscriptions
            )
            dismissPortablePreferencesNotice()
            stagedPortablePreferencesImport = preview
            return .success(preview)
        } catch {
            stagedPortablePreferencesImport = nil
            showPortablePreferencesError(error)
            return .failure(error)
        }
    }

    func cancelStagedPortablePreferencesImport() {
        stagedPortablePreferencesImport = nil
    }

    @discardableResult
    func applyStagedPortablePreferencesImport() -> Result<PortablePreferencesBundle, Error> {
        guard let preview = stagedPortablePreferencesImport else {
            return .failure(PortablePreferencesError.emptyInput)
        }
        return commitPortablePreferencesBundle(preview.bundle, fileName: preview.fileName)
    }

    func undoLastPortablePreferencesImport() {
        guard let previous = lastImportUndoSnapshot else { return }
        lastImportUndoSnapshot = nil
        stagedPortablePreferencesImport = nil
        do {
            _ = try PortablePreferencesStore.applyBundle(previous, into: defaults)
            reloadAfterPortablePreferencesChange()
            setPortablePreferencesNotice(
                kind: .success,
                message: L("Previous preferences restored"),
                autoDismissAfter: 5
            )
        } catch {
            showPortablePreferencesError(error)
        }
    }

    func dismissPortablePreferencesNotice() {
        portablePreferencesNoticeWorkItem?.cancel()
        portablePreferencesNoticeWorkItem = nil
        portablePreferencesNotice = nil
    }

    private func reloadAfterPortablePreferencesChange() {
        let reloadedSettings = QuotaDisplayPersistence.load(from: defaults)
        let languageChanged = reloadedSettings.appLanguage != quotaSettings.appLanguage
        let keychainAccessChanged = reloadedSettings.disableKeychainAccess != quotaSettings.disableKeychainAccess
        AppLanguage.setUserPreference(reloadedSettings.appLanguage)
        KeychainAccessPolicy.setUserPreferenceDisabled(reloadedSettings.disableKeychainAccess)
        NetworkProxyConfiguration.setActiveProxyURL(reloadedSettings.networkProxyURL)
        if languageChanged {
            SharedDateFormatter.invalidateFormatterCache()
        }
        quotaSettings = reloadedSettings
        subscriptions = SubscriptionPersistence.load(from: defaults)
        if keychainAccessChanged {
            refreshAllKeychainBackedStates()
        }
        syncKeepAwake()
        scheduleNextRefresh()
        updateReadoutCountdownTimer()
        dispatchHotkeyReload(for: .global)
        dispatchHotkeyReload(for: .cycleProvider)
        persistSnapshotCache()
        syncWidgetSnapshot()
        onUpdate?()
    }

    private func commitPortablePreferencesBundle(
        _ bundle: PortablePreferencesBundle,
        fileName: String
    ) -> Result<PortablePreferencesBundle, Error> {
        let previousBundle = PortablePreferencesBundle(
            quotaSettings: quotaSettings,
            subscriptions: subscriptions
        )
        do {
            let applied = try PortablePreferencesStore.applyBundle(bundle, into: defaults)
            lastImportUndoSnapshot = previousBundle
            stagedPortablePreferencesImport = nil
            reloadAfterPortablePreferencesChange()
            setPortablePreferencesNotice(
                kind: .success,
                message: String(format: L("Imported from %@"), fileName),
                canUndo: true
            )
            return .success(applied)
        } catch {
            showPortablePreferencesError(error)
            return .failure(error)
        }
    }

    private func showPortablePreferencesError(_ error: Error) {
        setPortablePreferencesNotice(
            kind: .error,
            message: portablePreferencesErrorMessage(error)
        )
    }

    private func setPortablePreferencesNotice(
        kind: QuotaStatusNotice.Kind,
        message: String,
        canUndo: Bool = false,
        autoDismissAfter delay: TimeInterval? = nil
    ) {
        portablePreferencesNoticeWorkItem?.cancel()
        portablePreferencesNoticeWorkItem = nil
        let notice = PortablePreferencesNotice(kind: kind, message: message, canUndo: canUndo)
        portablePreferencesNotice = notice
        guard kind == .success, !canUndo, let delay, delay > 0 else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self, portablePreferencesNotice?.id == notice.id else { return }
            portablePreferencesNotice = nil
            portablePreferencesNoticeWorkItem = nil
        }
        portablePreferencesNoticeWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func portablePreferencesErrorMessage(_ error: Error) -> String {
        if let prefError = error as? PortablePreferencesError {
            return prefError.userFacingMessage()
        }
        return ZMeterLogger.redact(error.localizedDescription)
    }

    func applyQuotaFetchResult(_ result: Result<QuotaFetchResult, Error>, at now: Date = Date()) {
        performBatchedQuotaUpdates {
            switch result {
            case let .success(payload):
                applyQuotaFetchSuccess(payload, at: now)
            case let .failure(error):
                applyQuotaFetchFailure(error, at: now)
            }
        }
    }

    private func applyQuotaFetchSuccess(_ payload: QuotaFetchResult, at now: Date) {
        let pausedKeys = Set(accountProfiles.filter(\.isPaused).map(\.accountKey))
        let filteredPayload = QuotaFetchResult(
            quotas: payload.quotas.filter { !pausedKeys.contains($0.accountKey) },
            unavailableProviders: payload.unavailableProviders,
            sourceHealth: payload.sourceHealth
        )
        let activeCached = quotas.filter { !pausedKeys.contains($0.accountKey) }
        let merged = DegradedQuotaMerger.merge(
            payload: filteredPayload,
            cachedQuotas: activeCached,
            cachedUpdatedAt: lastSuccessfulQuotaFetch,
            now: now
        )
        if quotas != merged.quotas {
            quotas = merged.quotas
        }
        if unavailableQuotaProviders != payload.unavailableProviders {
            unavailableQuotaProviders = payload.unavailableProviders
        }
        if lastSuccessfulQuotaFetch != merged.quotaUpdatedAt {
            lastSuccessfulQuotaFetch = merged.quotaUpdatedAt
        }
        let nextHealth = QuotaHealthState(
            sources: payload.sourceHealth,
            isStale: merged.isStale,
            isDismissed: false
        )
        if quotaHealth != nextHealth {
            quotaHealth = nextHealth
        }
        recordQuotaHistory(for: payload.quotas, at: now)
        if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
            logQuotaFetchDebug(payload: payload, isStale: merged.isStale)
        }
    }

    private func applyQuotaFetchFailure(_ error: Error, at now: Date) {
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
        let nextHealth = QuotaHealthState(
            sources: health,
            isStale: true,
            isDismissed: false
        )
        if quotaHealth != nextHealth {
            quotaHealth = nextHealth
        }
        if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
            print("[ZMeter] quota fetch failed: \(ZMeterLogger.redact(String(describing: error)))")
        }
    }

    private func logQuotaFetchDebug(payload: QuotaFetchResult, isStale: Bool) {
        if payload.quotas.isEmpty {
            print("[ZMeter] quota: none")
        } else {
            for quota in payload.quotas {
                let summary = quota.metrics.map { metric in
                    let val = metric.remainingPercent
                        .flatMap(SafeNumerics.clampedRoundedPercent)
                        .map { "\($0)%" } ?? (metric.remainingLabel ?? "-")
                    return "\(metric.label)=\(val)"
                }.joined(separator: " ")
                print("[ZMeter] quota \(quota.provider): \(summary)")
            }
        }
        if !payload.unavailableProviders.isEmpty {
            print(
                "[ZMeter] quota unavailable (omp oauth): \(payload.unavailableProviders.joined(separator: ", "))"
            )
        }
        if isStale {
            print("[ZMeter] quota degraded: \(quotaHealth.failureSummary(chinese: false))")
        }
    }

    func quotaHistorySeries(providerKey: String, window: QuotaHistoryWindow) -> QuotaWindowSeries? {
        guard var series = quotaHistory.series(for: providerKey, window: window) else { return nil }
        let key = QuotaHistorySnapshot.seriesKey(providerKey: providerKey, window: window)
        guard let latestCapturedAt = latestQuotaCaptureTimestamps[key], var active = series.activeCycle else {
            return series
        }
        if latestCapturedAt > active.lastCapturedAt {
            active.lastCapturedAt = latestCapturedAt
            series.activeCycle = active
        }
        return series
    }

    private func hydrateQuotaHistoryOnStartup() {
        quotaHistoryStore.loadAsync { [weak self] loaded in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isQuotaHistoryHydrated = true
                let hadEarlyWrite = self.wroteQuotaHistoryBeforeHydration
                self.wroteQuotaHistoryBeforeHydration = false
                let bufferedRecords = self.pendingPreHydrationQuotaRecords
                self.pendingPreHydrationQuotaRecords.removeAll()
                guard !loaded.series.isEmpty else { return }

                var merged = loaded
                var hadMergedStructuralChange = false
                for record in bufferedRecords {
                    let outcome = merged.recordDetailed(quotas: record.quotas, at: record.at)
                    for (seriesKey, capturedAt) in outcome.capturedAtBySeriesKey {
                        if let existing = self.latestQuotaCaptureTimestamps[seriesKey], existing >= capturedAt {
                            continue
                        }
                        self.latestQuotaCaptureTimestamps[seriesKey] = capturedAt
                    }
                    if outcome.hasStructuralChange {
                        hadMergedStructuralChange = true
                    }
                }
                if self.quotaHistory != merged {
                    self.quotaHistory = merged
                }
                if hadEarlyWrite || (!bufferedRecords.isEmpty && hadMergedStructuralChange) {
                    self.quotaHistoryStore.writeAsync(merged)
                }
            }
        }
    }

    func recordQuotaHistory(for fetchedQuotas: [ProviderQuota], at now: Date) {
        if !isQuotaHistoryHydrated {
            pendingPreHydrationQuotaRecords.append((quotas: fetchedQuotas, at: now))
        }
        var nextHistory = quotaHistory
        let outcome = nextHistory.recordDetailed(quotas: fetchedQuotas, at: now)
        for (seriesKey, capturedAt) in outcome.capturedAtBySeriesKey {
            if let existing = latestQuotaCaptureTimestamps[seriesKey], existing >= capturedAt {
                continue
            }
            latestQuotaCaptureTimestamps[seriesKey] = capturedAt
        }
        guard outcome.hasStructuralChange else { return }
        if !isQuotaHistoryHydrated {
            wroteQuotaHistoryBeforeHydration = true
        }
        quotaHistory = nextHistory
        quotaHistoryStore.writeAsync(nextHistory)
    }

    func toggleLaunchAtLogin() {
        launchAtLoginRevision &+= 1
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
        launchAtLoginRevision &+= 1
        let revision = launchAtLoginRevision
        let manager = launchAtLoginManager
        utilityQueue.async { [weak self] in
            let liveState = LaunchAtLoginState(serviceStatus: manager.status)
            DispatchQueue.main.async {
                guard let self, revision == self.launchAtLoginRevision else { return }
                self.applyRefreshedLaunchAtLoginState(liveState)
            }
        }
    }

    private func applyRefreshedLaunchAtLoginState(_ liveState: LaunchAtLoginState) {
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
        launchAtLoginRevision &+= 1
        launchAtLoginStatusAtFailure = nil
        launchAtLoginState = LaunchAtLoginState(serviceStatus: launchAtLoginManager.status)
    }

    static let allowedTerminalCommands: Set<String> = Set(
        [QuotaSource.omp, .agy, .tokscale].compactMap(\.reauthCommand) + [tokscaleInstallCommand]
    )

    static func canRunInTerminal(_ command: String) -> Bool {
        normalizedAllowedTerminalCommand(command) != nil
    }

    private static func normalizedAllowedTerminalCommand(_ command: String) -> String? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard allowedTerminalCommands.contains(trimmed) else { return nil }
        return trimmed
    }

    func openTUI() {
        runInTerminal("tokscale tui")
    }

    @discardableResult
    func runAllowedCommandInTerminal(_ command: String) -> Bool {
        guard let normalized = Self.normalizedAllowedTerminalCommand(command) else { return false }
        runInTerminal(normalized)
        return true
    }

    private func runInTerminal(_ command: String) {
        executeRunInTerminal(command)
    }
}
