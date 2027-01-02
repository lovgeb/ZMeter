import AppKit
import Combine
import Foundation
import SwiftUI
import ZMeterCore

/// Domain-scoped observable state for usage snapshots, scan loading/errors,
/// custom pricing, exchange rates, and export notices.
@MainActor
final class UsageStore: ObservableObject {
    @Published var snapshot: UsageSnapshot? {
        didSet { onSnapshotDidSet?() }
    }

    @Published var loading = false
    @Published var lastRefresh: Date?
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

    @Published var localPricingResolver: LocalPricingResolver
    @Published var customPricingFileNotice: Store.CustomPricingFileNotice?
    @Published var modelPricingCatalog: ModelPricingCatalog?
    @Published var autoSyncPricingCatalog: Bool
    @Published var isSyncingPricingCatalog = false
    @Published var pricingCatalogSyncFailure: ModelPricingCatalogSyncFailure?
    @Published var exchangeRates: ExchangeRateTable
    @Published var isRefreshingExchangeRates = false
    @Published var exchangeRateRefreshError: ExchangeRateRefreshFailure?
    @Published var exportNotice: Store.ExportNotice?
    @Published var isExporting = false

    var customPricingFileRevealer: ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }
    var onSnapshotDidSet: (() -> Void)?
    private var isSyncingError = false

    init(
        localPricingResolver: LocalPricingResolver,
        autoSyncPricingCatalog: Bool = true,
        exchangeRates: ExchangeRateTable = .fallback
    ) {
        self.localPricingResolver = localPricingResolver
        self.autoSyncPricingCatalog = autoSyncPricingCatalog
        self.exchangeRates = exchangeRates
    }
}

/// Domain-scoped observable state for provider quotas, quota health,
/// service status incidents, quota history, and display settings.
@MainActor
final class QuotaStore: ObservableObject {
    @Published var quotas: [ProviderQuota] = [] {
        didSet { onQuotasDidSet?() }
    }

    @Published var unavailableQuotaProviders: [String] = []
    @Published var quotaHealth = QuotaHealthState() {
        didSet { onQuotaHealthDidSet?() }
    }

    @Published var lastSuccessfulQuotaFetch: Date? {
        didSet { onLastSuccessfulQuotaFetchDidSet?() }
    }

    @Published var providerStatuses: [String: ProviderServiceStatus] = [:] {
        didSet { onProviderStatusesDidSet?() }
    }

    @Published var providerStatusFailureCounts: [String: Int] = [:]
    @Published var providerStatusInflight = false
    @Published var lastProviderStatusFetch: Date?
    @Published var providerStatusLastFailedKeys: Set<String> = []
    @Published var dismissedProviderIncidents: [String: DismissedProviderIncident]
    @Published var dismissedSpendBudgetAlerts: Set<String>
    @Published var spendBudgetNotificationsEnabled: Bool
    @Published var spendBudgetNotificationAuthStatus: SpendBudgetNotificationAuthStatus
    @Published var quotaHistory: QuotaHistorySnapshot {
        didSet { onQuotaHistoryDidSet?() }
    }

    @Published var quotaSettings: QuotaDisplaySettings {
        didSet { onQuotaSettingsDidSet?(oldValue) }
    }

    @Published var limitingQuotaSelection: LimitingQuotaSelection?
    @Published var isQuotaRefreshing = false
    @Published var quotaStatusNotice: Store.QuotaStatusNotice?
    @Published var providerOrderUndoSnapshot: ProviderOrderUndoSnapshot?
    @Published var autoRefreshConstraintReason: AutoRefreshConstraintReason?
    @Published var isAutoRefreshConstraintBannerDismissed = false

    var onQuotasDidSet: (() -> Void)?
    var onQuotaHealthDidSet: (() -> Void)?
    var onLastSuccessfulQuotaFetchDidSet: (() -> Void)?
    var onProviderStatusesDidSet: (() -> Void)?
    var onQuotaHistoryDidSet: (() -> Void)?
    var onQuotaSettingsDidSet: ((QuotaDisplaySettings) -> Void)?

    init(
        quotaSettings: QuotaDisplaySettings,
        dismissedProviderIncidents: [String: DismissedProviderIncident] = [:],
        dismissedSpendBudgetAlerts: Set<String> = [],
        spendBudgetNotificationsEnabled: Bool = true,
        spendBudgetNotificationAuthStatus: SpendBudgetNotificationAuthStatus = .notDetermined,
        quotaHistory: QuotaHistorySnapshot
    ) {
        self.quotaSettings = quotaSettings
        self.dismissedProviderIncidents = dismissedProviderIncidents
        self.dismissedSpendBudgetAlerts = dismissedSpendBudgetAlerts
        self.spendBudgetNotificationsEnabled = spendBudgetNotificationsEnabled
        self.spendBudgetNotificationAuthStatus = spendBudgetNotificationAuthStatus
        self.quotaHistory = quotaHistory
    }
}

/// Domain-scoped observable state for live agent processes, local model runtimes,
/// installed agent inventory, keep-awake status, and popover visibility.
@MainActor
final class LiveActivityStore: ObservableObject {
    @Published var liveAgents: [LiveAgent] = []
    @Published var localRuntimes: [LocalRuntimeSnapshot] = []
    @Published var installedAgentInventory: InstalledAgentInventory?
    @Published var keepAwakeStatus: KeepAwakeStatus = .inactive
    @Published var isPopoverOpen = false {
        didSet { onPopoverOpenDidSet?(oldValue) }
    }

    var onPopoverOpenDidSet: ((Bool) -> Void)?
}

/// Domain-scoped observable state for subscription ledger entries and summary cache.
@MainActor
final class SubscriptionStore: ObservableObject {
    @Published var subscriptions: [String: [AgentSubscription]] {
        didSet {
            periodSubscriptionSummaryCache.invalidate()
            onSubscriptionsDidSet?()
        }
    }

    let periodSubscriptionSummaryCache = PeriodSubscriptionSummaryCache()
    var onSubscriptionsDidSet: (() -> Void)?

    init(subscriptions: [String: [AgentSubscription]] = [:]) {
        self.subscriptions = subscriptions
    }
}

/// Domain-scoped observable state for the detached Session Explorer window.
@MainActor
final class SessionExplorerStore: ObservableObject {
    @Published var indexedSessions: [IndexedSession] = []
    @Published var isRefreshingSessionIndex = false
}

/// Domain-scoped observable state for settings navigation, credential drafts,
/// OAuth flows, account profiles, extensions, onboarding, hotkeys, and local API status.
@MainActor
final class SettingsStore: ObservableObject {
    @Published var isBinaryMissing: Bool
    @Published var prerequisites: PrerequisiteStatus?
    @Published var isCheckingPrerequisites = false
    @Published var setupNotice: String?
    @Published var terminalLaunchNotice: Store.TerminalLaunchNotice?
    @Published var isOnboardingDismissed: Bool
    @Published var apiKeySource: APIKeySource = .none
    @Published var hasKeychainAPIKey = false
    @Published var isTestingAPIKey = false
    @Published var accountProfiles: [AccountProfile]
    @Published var accountProfileKeychainPresence: [String: Bool] = [:]
    @Published var isAddingAccountProfile = false
    @Published var savingProfileKeyIDs: Set<String> = []
    @Published var testingProfileID: String?
    @Published var profileStatusNotices: [String: Store.QuotaStatusNotice] = [:]
    @Published var providerKeySources: [String: APIKeySource] = [:]
    @Published var providerKeychainPresence: [String: Bool] = [:]
    @Published var providerWebCredentialPresence: [String: ProviderKeychainPresence] = [:]
    @Published var providerAuthModes: [String: ProviderAuthMode] = [:]
    @Published var providerSessionKeyDrafts: [String: String] = [:]
    @Published var oauthCallbackURLDrafts: [String: String] = [:]
    @Published var activeOAuthProviderKey: String?
    @Published var activeOAuthPort: Int?
    @Published var activeOAuthAuthorizeURL: URL?
    @Published var activeOAuthBrowserLaunchFailed = false
    @Published var isExchangingOAuthToken = false
    @Published var claudeOrganizations: [ClaudeOrganization] = []
    @Published var isLoadingClaudeOrganizations = false
    @Published var claudeOAuthOrganizationID: String?
    @Published var providerStatusNotices: [String: Store.QuotaStatusNotice] = [:]
    @Published var testingKeyTargetID: String?
    @Published var discoveredExtensions: [DiscoveredExtension] = []
    @Published var extensionSecretSources: [String: APIKeySource] = [:]
    @Published var extensionSecretKeychainPresence: [String: Bool] = [:]
    @Published var extensionStatusNotices: [String: Store.QuotaStatusNotice] = [:]
    @Published var portablePreferencesNotice: Store.PortablePreferencesNotice?
    @Published var stagedPortablePreferencesImport: PortablePreferencesImportPreview?
    @Published var launchAtLoginState: LaunchAtLoginState
    @Published var globalHotkeyState: GlobalHotkeyRegistrationState = .disabled
    @Published var cycleProviderHotkeyState: GlobalHotkeyRegistrationState = .disabled
    @Published var isRecordingGlobalHotkey = false
    @Published var isShowingSettings = false
    @Published var selectedSettingsTab: SettingsTab = .general
    @Published var pendingSettingsSectionAnchor: SettingsSectionAnchor?
    @Published var settingsSearchQuery = ""
    @Published var settingsSearchFocusRequestID = 0
    @Published var settingsAPIKeyInput = "" {
        didSet {
            guard !isSyncingSettingsAPIKeyDraft else { return }
            isSyncingSettingsAPIKeyDraft = true
            if settingsAPIKeyInput.isEmpty {
                settingsProviderKeyDrafts.removeValue(forKey: "z.ai")
            } else if settingsProviderKeyDrafts["z.ai"] != settingsAPIKeyInput {
                settingsProviderKeyDrafts["z.ai"] = settingsAPIKeyInput
            }
            isSyncingSettingsAPIKeyDraft = false
        }
    }

    @Published var settingsProviderKeyDrafts: [String: String] = [:] {
        didSet {
            guard !isSyncingSettingsAPIKeyDraft else { return }
            let zAiDraft = settingsProviderKeyDrafts["z.ai"] ?? ""
            if settingsAPIKeyInput != zAiDraft {
                isSyncingSettingsAPIKeyDraft = true
                settingsAPIKeyInput = zAiDraft
                isSyncingSettingsAPIKeyDraft = false
            }
        }
    }

    @Published var settingsExtensionSecretDrafts: [String: String] = [:]
    @Published var settingsCustomEndpointDrafts: [String: CustomProviderEndpointDraft] = [:]
    @Published var settingsProviderEnvVarDrafts: [String: String] = [:]
    @Published var settingsNetworkProxyDraft: String?
    @Published var networkProxyProbeState: NetworkProxyProbeState = .idle
    @Published var settingsExpandedProviderKey: String?
    @Published var localAPIServerStatus: LocalAPIServerStatus = .stopped

    var terminalScriptRunner: @Sendable (String) -> Store.TerminalCommandOutput = { script in
        Store.defaultRunAppleScript(script)
    }

    var automationSettingsOpener: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    var spendBudgetNotificationSettingsOpener: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    var pasteboardCopier: ((String) -> Void)?

    private var isSyncingSettingsAPIKeyDraft = false

    init(
        isBinaryMissing: Bool = ProcessInfo.processInfo.environment["ZMETER_SETUP"] == "1",
        isOnboardingDismissed: Bool = false,
        accountProfiles: [AccountProfile] = [],
        launchAtLoginState: LaunchAtLoginState
    ) {
        self.isBinaryMissing = isBinaryMissing
        self.isOnboardingDismissed = isOnboardingDismissed
        self.accountProfiles = accountProfiles
        self.launchAtLoginState = launchAtLoginState
    }
}

/// Lightweight SwiftUI wrapper that subscribes only to a single `ObservableObject`
/// from the environment so parent views do not re-evaluate when that domain mutates.
struct StoreObserverView<Observed: ObservableObject, Content: View>: View {
    @EnvironmentObject var observed: Observed
    @ViewBuilder let content: () -> Content

    var body: some View {
        _ = observed
        return content()
    }
}

/// Lightweight SwiftUI wrapper that subscribes to two `ObservableObject` sub-stores
/// from the environment so parent views remain isolated from both domains.
struct DualStoreObserverView<
    Primary: ObservableObject,
    Secondary: ObservableObject,
    Content: View
>: View {
    @EnvironmentObject var primary: Primary
    @EnvironmentObject var secondary: Secondary
    @ViewBuilder let content: () -> Content

    var body: some View {
        _ = primary
        _ = secondary
        return content()
    }
}

/// Reactively injects `StatusColorPreferences` from `QuotaStore` without
/// subscribing parent views to unrelated quota polling updates.
private struct StatusColorPreferencesInjector<Content: View>: View {
    let quotaStore: QuotaStore
    @State private var statusColors: StatusColorPreferences
    let content: Content

    init(quotaStore: QuotaStore, content: Content) {
        self.quotaStore = quotaStore
        _statusColors = State(initialValue: quotaStore.quotaSettings.statusColors)
        self.content = content
    }

    var body: some View {
        content
            .statusColorPreferences(statusColors)
            .onReceive(
                quotaStore.$quotaSettings
                    .map(\.statusColors)
                    .removeDuplicates()
            ) { next in
                if statusColors != next {
                    statusColors = next
                }
            }
    }
}

@MainActor
extension View {
    /// Injects `Store`, all domain-scoped `ObservableObject` sub-stores, and reactive
    /// `StatusColorPreferences` into the SwiftUI environment.
    func environmentObjects(from store: Store) -> some View {
        StatusColorPreferencesInjector(
            quotaStore: store.quotaStore,
            content: environmentObject(store)
                .environmentObject(store.usageStore)
                .environmentObject(store.quotaStore)
                .environmentObject(store.liveActivityStore)
                .environmentObject(store.subscriptionStore)
                .environmentObject(store.sessionExplorerStore)
                .environmentObject(store.settingsStore)
        )
    }
}
