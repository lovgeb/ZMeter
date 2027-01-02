import AppKit
import Combine
import SwiftUI
import ZMeterCore

struct DashboardView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var usageStore: UsageStore
    @ObservedObject var state: DashboardViewState
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.colorSchemeContrast) var colorSchemeContrast
    @Environment(\.statusColorPreferences) var statusColorPreferences
    @State private var scrollToAgentTrigger: Int = 0
    @State private var scrollToSubscriptionsTrigger: Int = 0
    @State private var highlightedSettingsAnchor: SettingsSectionAnchor?
    @State private var highlightClearTask: Task<Void, Never>?
    @State private var observedShowingSettings: Bool?
    @State private var observedPreferredCurrency: PreferredCurrency?

    private let unclipped: Bool
    private let isSnapshot: Bool
    private let overrideLiveAgents: [LiveAgent]?
    let overrideQuotas: [ProviderQuota]?
    private let initialEditingSubs: Bool
    private let previewHoveredTimeModel: String?
    private let onBodyEvaluation: (@MainActor () -> Void)?

    init(
        state: DashboardViewState? = nil,
        unclipped: Bool = ProcessInfo.processInfo.environment["ZMETER_UNCLIPPED"] == "1",
        isSnapshot: Bool = false,
        initialPeriod: TimePeriod = TimePeriod.fromEnv(ProcessInfo.processInfo.environment["ZMETER_PERIOD"]),
        initialPeriodOffset: Int = 0,
        initialSelectedAgent: String? = DashboardViewState.defaultSelectedAgent(),
        overrideLiveAgents: [LiveAgent]? = nil,
        overrideQuotas: [ProviderQuota]? = nil,
        initialEditingSubs: Bool = ProcessInfo.processInfo.environment["ZMETER_SUBS"] == "1",
        previewHoveredTimeModel: String? = nil,
        onBodyEvaluation: (@MainActor () -> Void)? = nil
    ) {
        self.state = state ?? DashboardViewState(
            selectedPeriod: initialPeriod,
            periodOffset: initialPeriodOffset,
            selectedModelAgent: initialSelectedAgent
        )
        self.unclipped = unclipped
        self.isSnapshot = isSnapshot
        self.overrideLiveAgents = overrideLiveAgents
        self.overrideQuotas = overrideQuotas
        self.initialEditingSubs = initialEditingSubs
        self.previewHoveredTimeModel = previewHoveredTimeModel
        self.onBodyEvaluation = onBodyEvaluation
    }

    private static let integerFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        return formatter
    }()

    static func countString(_ value: Int) -> String {
        integerFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    static func shareText(_ part: Int, of total: Int) -> String {
        guard total > 0, part > 0 else { return "0%" }
        let pct = Double(part) / Double(total) * 100
        return pct < 1 ? "<1%" : "\(Int(pct.rounded()))%"
    }

    var body: some View {
        onBodyEvaluation?()
        let isShowingSettings = observedShowingSettings ?? store.isShowingSettings
        _ = observedPreferredCurrency
        let activePeriod = activePeriodSnapshot
        let pinnedHeaderHeight: CGFloat = state.headerHeight > 0 ? ceil(state.headerHeight + 0.5) : 0
        let pinnedFooterHeight: CGFloat = (!isShowingSettings && state.footerHeight > 0)
            ? ceil(state.footerHeight + 0.5)
            : 0
        let pinnedHeight = pinnedHeaderHeight + pinnedFooterHeight

        return VStack(spacing: 0) {
            Group {
                if isShowingSettings {
                    StoreObserverView<SettingsStore, _> {
                        SettingsNavigationHeader(
                            selectedTab: Binding(
                                get: { store.selectedSettingsTab },
                                set: { store.selectedSettingsTab = $0 }
                            ),
                            searchQuery: Binding(
                                get: { store.settingsSearchQuery },
                                set: { store.settingsSearchQuery = $0 }
                            ),
                            searchFocusRequestID: store.settingsSearchFocusRequestID,
                            isRecordingShortcut: store.isRecordingGlobalHotkey,
                            hasUnsavedGeneralDrafts: store.hasUnsavedGeneralDrafts,
                            hasUnsavedProviderDrafts: store.hasUnsavedProviderDrafts,
                            hasUnsavedAdvancedDrafts: store.hasUnsavedExtensionSecretDrafts,
                            onBack: {
                                withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
                                    store.closeSettings()
                                }
                            },
                            onSubmitSearch: {
                                let results = SettingsSearchIndex.search(
                                    query: store.settingsSearchQuery,
                                    customProviders: store.quotaSettings.customProviders,
                                    detectedQuotas: store.quotas,
                                    hasHiddenProviders: !store.quotaSettings.hiddenProviderKeys.isEmpty
                                )
                                if let first = results.first {
                                    navigateToSettingsSearchResult(first)
                                }
                            }
                        )
                    }
                } else {
                    DualStoreObserverView<QuotaStore, UsageStore, _> {
                        let overviewEnabled = store.quotaSettings.popoverOverviewEnabled
                        let extraQuotas = overviewEnabled ? [] : resolvedExtraQuotas
                        VStack(spacing: 0) {
                            if overviewEnabled {
                                allProvidersOverviewSection
                                CardHairline()
                            } else if !extraQuotas.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(extraQuotas) { other in
                                        otherQuotaRow(other)
                                    }
                                }
                                .padding(.horizontal, ZMetrics.contentPadding)
                                .padding(.top, 10)
                                .padding(.bottom, 8)
                                CardHairline()
                            }
                            topPeriodNavigator(
                                period: activePeriod,
                                extraTopEmpty: !overviewEnabled && extraQuotas.isEmpty
                            )
                        }
                        .onChange(of: store.quotas) { updatedQuotas in
                            state.pruneRestingOverrides(quotas: updatedQuotas, settings: store.quotaSettings)
                        }
                        .onChange(of: store.quotaSettings.restWhenEmptyProviderKeys) { _ in
                            state.pruneRestingOverrides(quotas: store.quotas, settings: store.quotaSettings)
                        }
                    }
                }
            }
            .background {
                GeometryReader { geo in
                    Color.clear.preference(key: HeaderHeightKey.self, value: geo.size.height)
                }
            }
            CardHairline()

            Group {
                if isSnapshot, unclipped, !isShowingSettings {
                    scrollableBody(period: activePeriod)
                } else {
                    ScrollViewReader { scrollProxy in
                        ScrollView {
                            VStack(spacing: 0) {
                                Color.clear
                                    .frame(height: 0)
                                    .id("dashboard-top")
                                if isShowingSettings {
                                    StoreObserverView<SettingsStore, _> {
                                        QuotaSettingsView(
                                            selectedTab: store.selectedSettingsTab,
                                            highlightedSection: highlightedSettingsAnchor,
                                            searchQuery: store.settingsSearchQuery,
                                            onSelectSearchResult: navigateToSettingsSearchResult
                                        )
                                        .padding(.horizontal, ZMetrics.contentPadding)
                                        .padding(.top, 10)
                                        .padding(.bottom, 14)
                                        .frame(maxWidth: .infinity, alignment: .topLeading)
                                        .onAppear {
                                            store.refreshLaunchAtLoginStatus()
                                            if let anchor = store.pendingSettingsSectionAnchor {
                                                scheduleScrollToSettingsAnchor(anchor, using: scrollProxy)
                                            }
                                        }
                                        .onChange(of: store.selectedSettingsTab) { _ in
                                            guard store.isShowingSettings else { return }
                                            if let anchor = store.pendingSettingsSectionAnchor {
                                                scheduleScrollToSettingsAnchor(anchor, using: scrollProxy)
                                            } else {
                                                clearHighlightedSettingsAnchor()
                                                scrollProxy.scrollTo("dashboard-top", anchor: .top)
                                            }
                                        }
                                        .onChange(of: store.pendingSettingsSectionAnchor) { anchor in
                                            guard store.isShowingSettings, let anchor else { return }
                                            scheduleScrollToSettingsAnchor(anchor, using: scrollProxy)
                                        }
                                    }
                                } else {
                                    scrollableBody(period: activePeriod)
                                }
                            }
                            .background {
                                GeometryReader { geo in
                                    Color.clear.preference(key: ContentHeightKey.self, value: geo.size.height)
                                }
                            }
                        }
                        .onChange(of: isShowingSettings) { isShowing in
                            switch Self.resolveSettingsScrollTarget(
                                isShowingSettings: isShowing,
                                pendingAnchor: store.pendingSettingsSectionAnchor
                            ) {
                            case let .section(anchor):
                                scheduleScrollToSettingsAnchor(anchor, using: scrollProxy)
                            case .top:
                                clearHighlightedSettingsAnchor()
                                scrollProxy.scrollTo("dashboard-top", anchor: .top)
                            }
                        }
                        .onDisappear {
                            clearHighlightedSettingsAnchor()
                        }
                        .onChange(of: scrollToAgentTrigger) { _ in
                            withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
                                scrollProxy.scrollTo("card-by-agent", anchor: .top)
                            }
                        }
                        .onChange(of: scrollToSubscriptionsTrigger) { _ in
                            withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
                                scrollProxy.scrollTo("card-subscriptions", anchor: .top)
                            }
                        }
                    }
                }
            }
            .overlay(alignment: .bottom) {
                DashboardBottomNoticeOverlay(isShowingSettings: isShowingSettings)
            }

            if !isShowingSettings {
                CardHairline()
                BottomDockBarView(
                    activePeriod: activePeriod,
                    periodSummary: nil,
                    selectedPeriod: state.selectedPeriod,
                    periodOffset: state.periodOffset,
                    selectedModelAgent: state.selectedModelAgent,
                    overrideLiveAgents: overrideLiveAgents,
                    onFocusAgentFromLive: { agentID, target in
                        focusAgentFromLive(agentID, target: target)
                    },
                    onScrollToSubscriptions: {
                        scrollToSubscriptionsTrigger += 1
                    }
                )
                .background {
                    GeometryReader { geo in
                        Color.clear.preference(key: FooterHeightKey.self, value: geo.size.height)
                    }
                }
                .zIndex(10)
            }
        }
        .frame(width: ZMetrics.popoverWidth)
        .frame(
            height: (isSnapshot && unclipped && !isShowingSettings)
                ? nil
                :
                (min(max(state.scrollContentHeight, ZMetrics.minScrollHeight), ZMetrics.maxScrollHeight) +
                    pinnedHeight)
        )
        .onPreferenceChange(ContentHeightKey.self) {
            if $0 > 0, state.scrollContentHeight != $0 {
                state.scrollContentHeight = $0
            }
        }
        .onPreferenceChange(HeaderHeightKey.self) {
            if $0 > 0, state.headerHeight != $0 {
                state.headerHeight = $0
            }
        }
        .onPreferenceChange(FooterHeightKey.self) {
            if $0 > 0, state.footerHeight != $0 {
                state.footerHeight = $0
            }
        }
        .onChange(of: state.selectedPeriod) { newPeriod in
            resetSelectionsAfterPeriodChange(period: newPeriod, offset: state.periodOffset)
        }
        .onChange(of: state.periodOffset) { newOffset in
            resetSelectionsAfterPeriodChange(period: state.selectedPeriod, offset: newOffset)
        }
        .onReceive(store.settingsStore.$isShowingSettings.dropFirst().removeDuplicates()) { isShowing in
            if observedShowingSettings != isShowing {
                observedShowingSettings = isShowing
            }
        }
        .onReceive(
            store.quotaStore.$quotaSettings
                .map(\.preferredCurrency)
                .dropFirst()
                .removeDuplicates()
        ) { currency in
            if observedPreferredCurrency != currency {
                observedPreferredCurrency = currency
            }
        }
        .onReceive(store.liveActivityStore.$installedAgentInventory.dropFirst().removeDuplicates()) { inventory in
            if let agent = state.selectedModelAgent,
               let inventory,
               !inventory.isInstalled(agent)
            {
                state.selectedModelAgent = nil
            }
        }
        .onExitCommand {
            handleEscapeCommand()
        }
    }

    enum SettingsScrollTarget: Equatable {
        case top
        case section(SettingsSectionAnchor)
    }

    static func resolveSettingsScrollTarget(
        isShowingSettings: Bool,
        pendingAnchor: SettingsSectionAnchor?
    ) -> SettingsScrollTarget {
        if isShowingSettings, let pendingAnchor {
            return .section(pendingAnchor)
        }
        return .top
    }

    private func scheduleScrollToSettingsAnchor(
        _ anchor: SettingsSectionAnchor,
        using scrollProxy: ScrollViewProxy
    ) {
        Task { @MainActor in
            guard store.isShowingSettings,
                  let pending = store.consumePendingSettingsSectionAnchor(),
                  pending == anchor else { return }
            if let animation = ZMotion.state(reduceMotion: reduceMotion) {
                withAnimation(animation) {
                    scrollProxy.scrollTo(pending.id, anchor: .top)
                }
            } else {
                scrollProxy.scrollTo(pending.id, anchor: .top)
            }
            highlightSettingsAnchor(pending)
        }
    }

    private func highlightSettingsAnchor(_ anchor: SettingsSectionAnchor) {
        highlightClearTask?.cancel()
        if let animation = ZMotion.micro(reduceMotion: reduceMotion) {
            withAnimation(animation) {
                highlightedSettingsAnchor = anchor
            }
        } else {
            highlightedSettingsAnchor = anchor
        }
        highlightClearTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            if let animation = ZMotion.state(reduceMotion: reduceMotion) {
                withAnimation(animation) {
                    highlightedSettingsAnchor = nil
                }
            } else {
                highlightedSettingsAnchor = nil
            }
        }
    }

    private func clearHighlightedSettingsAnchor() {
        highlightClearTask?.cancel()
        highlightClearTask = nil
        highlightedSettingsAnchor = nil
    }

    private func navigateToSettingsSearchResult(_ result: SettingsSearchResult) {
        if let providerKey = result.providerKey {
            store.settingsExpandedProviderKey = providerKey
        }
        store.clearSettingsSearch()
        store.selectedSettingsTab = result.tab
        store.pendingSettingsSectionAnchor = result.anchor
    }

    private func handleEscapeCommand() {
        switch Self.resolveEscapeAction(
            isRecordingGlobalHotkey: store.isRecordingGlobalHotkey,
            isTextInputActive: KeyboardShortcutGuard.isTextInputActive(),
            isShowingSettings: store.isShowingSettings,
            hasPinnedSankeyFocus: state.hasPinnedSankeyFocus
        ) {
        case .ignore:
            return
        case .closeSettings:
            withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
                store.closeSettings()
            }
        case .clearSankeyFocus:
            withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
                state.clearSankeyFocus()
            }
        case .dismissPopover:
            store.dismissPopover()
        }
    }

    private func selectPeriodFromShortcut(_ period: TimePeriod) {
        guard !store.isShowingSettings, !store.isRecordingGlobalHotkey,
              !KeyboardShortcutGuard.isTextInputActive() else { return }
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            state.selectedPeriod = period
            state.periodOffset = 0
        }
    }

    private func resetSelectionsAfterPeriodChange(period: TimePeriod, offset: Int) {
        state.sankeyPinnedTarget = nil
        state.sankeyAnchorNode = nil
        if let agent = state.selectedModelAgent,
           let snapshot = store.snapshot,
           snapshot.period(period, offset: offset).modelsByAgent[agent] == nil
        {
            state.selectedModelAgent = nil
        }
    }

    private var activePeriodSnapshot: PeriodSnapshot {
        if let snapshot = store.snapshot {
            return snapshot.period(state.selectedPeriod, offset: state.periodOffset)
        }
        return SnapshotBuilder.buildPeriodSnapshot(period: state.selectedPeriod, offset: state.periodOffset, days: [])
    }

    private func topPeriodNavigator(period: PeriodSnapshot, extraTopEmpty: Bool) -> some View {
        let canGoBack = canStepBackward(from: period)
        let canGoForward = state.periodOffset < 0

        return HStack(alignment: .center, spacing: 6) {
            allOverviewToggleButton()

            Button {
                stepPeriod(-1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .buttonStyle(ChromeIconButtonStyle())
            .disabled(!canGoBack)
            .help(L("Previous period"))
            .accessibilityLabel(L("Previous period"))

            CapsuleSegmentedPicker(
                options: TimePeriod.allCases,
                title: \.shortLabel,
                selection: $state.selectedPeriod,
                expandEqually: true,
                onSelect: { _ in
                    jumpToCurrentPeriod()
                }
            )

            Button {
                stepPeriod(1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .buttonStyle(ChromeIconButtonStyle())
            .disabled(!canGoForward)
            .help(L("Next period"))
            .accessibilityLabel(L("Next period"))

            Button {
                store.openSessionExplorerCompare()
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(ChromeIconButtonStyle())
            .help(L("Compare periods"))
            .accessibilityLabel(L("Compare periods"))
        }
        .padding(.horizontal, ZMetrics.contentPadding)
        .padding(.top, extraTopEmpty ? 9 : 7)
        .padding(.bottom, 8)
        .background {
            periodKeyboardShortcuts(canGoBack: canGoBack, canGoForward: canGoForward)
        }
    }

    private func periodKeyboardShortcuts(canGoBack: Bool, canGoForward: Bool) -> some View {
        let recording = store.isRecordingGlobalHotkey
        return ZStack {
            PopoverShortcutTrigger("1", isDisabled: recording) { selectPeriodFromShortcut(.day) }
            PopoverShortcutTrigger("2", isDisabled: recording) { selectPeriodFromShortcut(.week) }
            PopoverShortcutTrigger("3", isDisabled: recording) { selectPeriodFromShortcut(.month) }
            PopoverShortcutTrigger("4", isDisabled: recording) { selectPeriodFromShortcut(.year) }
            PopoverShortcutTrigger("[", isDisabled: !canGoBack || recording) {
                guard !KeyboardShortcutGuard.isTextInputActive() else { return }
                stepPeriod(-1)
            }
            PopoverShortcutTrigger("]", isDisabled: !canGoForward || recording) {
                guard !KeyboardShortcutGuard.isTextInputActive() else { return }
                stepPeriod(1)
            }
            PopoverShortcutTrigger("0", isDisabled: recording) {
                guard !KeyboardShortcutGuard.isTextInputActive() else { return }
                if state.periodOffset != 0 {
                    jumpToCurrentPeriod()
                } else {
                    withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                        store.togglePopoverOverview()
                    }
                }
            }
        }
    }

    private func canStepBackward(from period: PeriodSnapshot) -> Bool {
        let cal = store.snapshot?.calendar ?? .current
        let minYear = 2020
        let prevStart: Date? = switch period.period {
        case .day: cal.date(byAdding: .day, value: -1, to: period.calendarStartDate)
        case .week: cal.date(byAdding: .day, value: -7, to: period.calendarStartDate)
        case .month: cal.date(byAdding: .month, value: -1, to: period.calendarStartDate)
        case .year: cal.date(byAdding: .year, value: -1, to: period.calendarStartDate)
        }
        guard let prevStart else { return false }
        return cal.component(.year, from: prevStart) >= minYear
    }

    private func stepPeriod(_ delta: Int) {
        let next = min(0, state.periodOffset + delta)
        guard next != state.periodOffset else { return }
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            state.periodOffset = next
        }
    }

    private func jumpToCurrentPeriod() {
        guard state.periodOffset != 0 else { return }
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            state.periodOffset = 0
        }
    }

    private func scrollableBody(
        period: PeriodSnapshot
    ) -> some View {
        VStack(spacing: 0) {
            cardStack(period: period)
                .padding(.horizontal, ZMetrics.contentPadding)
                .padding(.top, 9)
                .padding(.bottom, 10)
        }
    }

    enum EmptySnapshotCardState: Equatable {
        case setupChecklist
        case dismissedEmptyState(isBinaryMissing: Bool)
        case initialLoadRecovery
        case loading
    }

    static func resolveEmptySnapshotCardState(
        isBinaryMissing: Bool,
        isOnboardingDismissed: Bool,
        hasError: Bool,
        isLoading: Bool
    ) -> EmptySnapshotCardState {
        if isBinaryMissing {
            if isOnboardingDismissed {
                return isLoading ? .loading : .dismissedEmptyState(isBinaryMissing: true)
            }
            return .setupChecklist
        }
        if hasError {
            return .initialLoadRecovery
        }
        if isLoading {
            return .loading
        }
        return isOnboardingDismissed
            ? .dismissedEmptyState(isBinaryMissing: false)
            : .setupChecklist
    }

    private func cardStack(
        period: PeriodSnapshot
    ) -> some View {
        VStack(spacing: ZMetrics.sectionSpacing) {
            if usageStore.snapshot != nil, store.isBinaryMissing, !store.isOnboardingDismissed {
                SetupCardView()
            } else if usageStore.snapshot != nil, let error = usageStore.lastError {
                CachedErrorBanner(
                    error: error,
                    loading: usageStore.loading,
                    onRetry: { store.refresh(force: true) },
                    onDismiss: { store.dismissError() },
                    onRunInTerminal: terminalAction(for: error.remediationCommand)
                )
            }
            StoreObserverView<QuotaStore, _> {
                autoRefreshConstraintBanner()
                if !store.visibleProviderIncidents.isEmpty {
                    ProviderOutageBannerListView()
                }
                if store.quotaHealth.isDegraded, !store.quotaHealth.isDismissed {
                    quotaHealthBanner()
                }
            }
            DualStoreObserverView<UsageStore, QuotaStore, _> {
                spendBudgetBanner()
            }
            if let snapshot = usageStore.snapshot {
                UsageFlowCardView(
                    snapshot: snapshot,
                    period: period,
                    installedAgentInventory: store.installedAgentInventory,
                    previewHoveredTimeModel: previewHoveredTimeModel,
                    selectedModelAgent: $state.selectedModelAgent,
                    sankeyPinnedTarget: $state.sankeyPinnedTarget,
                    sankeyAnchorNode: $state.sankeyAnchorNode,
                    onJumpToCurrentPeriod: { jumpToCurrentPeriod() },
                    currencyContext: store.currencyDisplayContext
                )
                .id("card-by-agent")
                RecapCardView(snapshot: snapshot)
                    .id("card-recap")
                if !snapshot.agentRecentDays.isEmpty {
                    DailySpikeBarStripView(
                        days: snapshot.agentRecentDays,
                        onSelectDay: { day in
                            store.openSessionExplorer(dayKey: day.date)
                        },
                        onOpenExplorer: {
                            store.openSessionExplorer()
                        }
                    )
                    .id("card-daily-spikes")
                }
                if !period.projectTotals.isEmpty {
                    ProjectsBreakdownCardView(
                        period: period,
                        currencyContext: store.currencyDisplayContext,
                        hidePersonalInfo: store.quotaSettings.hidePersonalInfo,
                        onOpenProjectExplorer: { projectKey, projectName in
                            store.openSessionExplorer(projectKey: projectKey, projectName: projectName)
                        }
                    )
                    .id("card-by-project")
                }
                localRuntimesCardSection()
                SubscriptionSectionView(
                    snapshot: snapshot,
                    period: period,
                    initialEditing: initialEditingSubs,
                    periodSummary: nil
                )
                .id("card-subscriptions")
            } else {
                localRuntimesCardSection()
                DualStoreObserverView<UsageStore, SettingsStore, _> {
                    emptySnapshotCard
                }
            }
        }
        .animation(ZMotion.state(reduceMotion: reduceMotion), value: store.isOnboardingDismissed)
    }

    @ViewBuilder
    private var emptySnapshotCard: some View {
        switch Self.resolveEmptySnapshotCardState(
            isBinaryMissing: store.isBinaryMissing,
            isOnboardingDismissed: store.isOnboardingDismissed,
            hasError: store.lastError != nil,
            isLoading: store.loading
        ) {
        case .setupChecklist:
            SetupCardView()
        case let .dismissedEmptyState(isBinaryMissing):
            DismissedEmptyStateCard(
                isBinaryMissing: isBinaryMissing,
                onScan: { store.refresh(force: true) },
                onShowSetup: {
                    withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
                        store.resetOnboardingDismissal()
                    }
                }
            )
        case .initialLoadRecovery:
            if let error = store.lastError {
                InitialLoadRecoveryCard(
                    error: error,
                    loading: store.loading,
                    onRetry: { store.refresh(force: true) },
                    onRunInTerminal: terminalAction(for: error.remediationCommand)
                )
            }
        case .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L("Scanning agent sessions…"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
        }
    }

    private func localRuntimesCardSection() -> some View {
        DualStoreObserverView<LiveActivityStore, QuotaStore, _> {
            if store.shouldShowLocalRuntimesCard {
                LocalRuntimesCardView()
                    .id("card-local-runtimes")
            }
        }
    }

    // MARK: - Bottom Dock Cost & Activity Formatting Helpers

    struct DockPeriodCostSummary {
        let tag: String
        let amount: String
        let isNetIncome: Bool
        let isZero: Bool
        let isEstimatedAPI: Bool
        let estimatedCostUSD: Double
        let hasPartialCostCoverage: Bool
        let entries: [(key: String, items: [AllocatedSubscription])]
        let dailyAvg: String?
    }

    private static let shortEnglishMonths = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"
    ]

    static func dockCostPeriodTag(
        for period: PeriodSnapshot,
        calendar: Calendar = .current,
        chinese: Bool = prefersChinese
    ) -> String {
        if period.offset == 0 {
            switch period.period {
            case .day: return chinese ? "今日" : "Today"
            case .week: return chinese ? "本周" : "Wk"
            case .month: return chinese ? "本月" : "Mo"
            case .year: return chinese ? "今年" : "Yr"
            }
        }
        switch period.period {
        case .day:
            return formatDayKey(period.endKey, includeYear: false)
        case .week:
            return chinese ? "当周" : "Wk"
        case .month:
            let month = calendar.component(.month, from: period.calendarStartDate)
            return chinese ? "\(month)月" : shortEnglishMonths[max(0, min(11, month - 1))]
        case .year:
            return "\(calendar.component(.year, from: period.calendarStartDate))"
        }
    }

    static func fallbackZeroCurrency(
        for subscriptions: [String: [AgentSubscription]]
    ) -> SubscriptionCurrency {
        let currencies = Set(subscriptions.values.joined().filter(\.isValid).map(\.currency))
        if currencies.count == 1, let only = currencies.first {
            return only
        }
        return .defaultForLocale
    }

    struct PrecomputedPeriodAllocation {
        let activeEntries: [(key: String, items: [AllocatedSubscription])]
        let periodTotal: String?
        let dailyAvg: String?
        let isNetIncome: Bool
    }

    static func dockPeriodCostSummary(
        _ subscriptions: [String: [AgentSubscription]],
        in period: PeriodSnapshot,
        calendar: Calendar = .current,
        chinese: Bool = prefersChinese
    ) -> DockPeriodCostSummary {
        let entries = SubscriptionFmt.activeEntries(subscriptions, in: period, calendar: calendar)
        let allocated = entries.flatMap(\.items)
        let total = SubscriptionFmt.periodTotal(for: allocated)
        let dailyAvg = (total != nil && period.period != .day)
            ? SubscriptionFmt.periodDailyAverage(for: allocated, in: period, calendar: calendar)
            : nil
        let isNetIncome = total != nil ? SubscriptionFmt.isNetIncome(for: allocated) : false
        let precomputed = PrecomputedPeriodAllocation(
            activeEntries: entries,
            periodTotal: total,
            dailyAvg: dailyAvg,
            isNetIncome: isNetIncome
        )
        return dockPeriodCostSummary(
            subscriptions,
            precomputed: precomputed,
            in: period,
            calendar: calendar,
            chinese: chinese
        )
    }

    static func dockPeriodCostSummary(
        _ subscriptions: [String: [AgentSubscription]],
        precomputed: PrecomputedPeriodAllocation,
        in period: PeriodSnapshot,
        calendar: Calendar = .current,
        chinese: Bool = prefersChinese,
        currencyContext: CurrencyDisplayContext = .usdFallback
    ) -> DockPeriodCostSummary {
        let tag = dockCostPeriodTag(for: period, calendar: calendar, chinese: chinese)
        if let total = precomputed.periodTotal {
            return DockPeriodCostSummary(
                tag: tag,
                amount: total,
                isNetIncome: precomputed.isNetIncome,
                isZero: false,
                isEstimatedAPI: false,
                estimatedCostUSD: period.estimatedCostUSD,
                hasPartialCostCoverage: period.hasPartialCostCoverage,
                entries: precomputed.activeEntries,
                dailyAvg: period.period == .day ? nil : precomputed.dailyAvg
            )
        }
        if period.hasEstimatedCost || period.hasPricedUsage {
            return DockPeriodCostSummary(
                tag: tag,
                amount: Fmt.currency(
                    period.estimatedCostUSD,
                    currency: currencyContext.currency,
                    exchangeRates: currencyContext.exchangeRates
                ),
                isNetIncome: false,
                isZero: false,
                isEstimatedAPI: true,
                estimatedCostUSD: period.estimatedCostUSD,
                hasPartialCostCoverage: period.hasPartialCostCoverage,
                entries: [],
                dailyAvg: nil
            )
        }
        return DockPeriodCostSummary(
            tag: tag,
            amount: SubscriptionFmt.amount(0, currency: fallbackZeroCurrency(for: subscriptions)),
            isNetIncome: false,
            isZero: true,
            isEstimatedAPI: false,
            estimatedCostUSD: 0,
            hasPartialCostCoverage: false,
            entries: [],
            dailyAvg: nil
        )
    }

    static func formatDockCostTooltip(
        _ summary: DockPeriodCostSummary,
        activePeriod: PeriodSnapshot,
        rangeLabel: String,
        chinese: Bool = prefersChinese,
        currencyContext: CurrencyDisplayContext = .usdFallback
    ) -> String {
        formatDockCostTooltip(
            summary,
            activePeriod: activePeriod,
            rangeLabel: rangeLabel,
            roi: nil,
            chinese: chinese,
            currencyContext: currencyContext
        )
    }

    static func formatDockCostTooltip(
        _ summary: DockPeriodCostSummary,
        activePeriod: PeriodSnapshot,
        rangeLabel: String,
        roi precomputedROI: SubscriptionROI?,
        chinese: Bool = prefersChinese,
        currencyContext: CurrencyDisplayContext = .usdFallback
    ) -> String {
        var lines = ["\(L("Subscriptions", chinese: chinese)) · \(rangeLabel)"]
        if summary.isEstimatedAPI {
            var apiLine = "\(L("Est. API Value", chinese: chinese)) \(summary.amount)"
            if let partial = SubscriptionSectionView.partialCoverageText(for: activePeriod, chinese: chinese) {
                apiLine += " · \(partial)"
            }
            lines.append(apiLine)
            lines.append(L("No subscriptions in this period", chinese: chinese))
        } else if summary.isZero {
            lines.append(L("No subscriptions in this period", chinese: chinese))
        } else {
            lines.append(contentsOf: activeCostTooltipLines(
                summary: summary,
                activePeriod: activePeriod,
                precomputedROI: precomputedROI,
                chinese: chinese,
                currencyContext: currencyContext
            ))
        }
        lines.append(L("Click to view Subscriptions", chinese: chinese))
        return lines.joined(separator: "\n")
    }

    private static func activeCostTooltipLines(
        summary: DockPeriodCostSummary,
        activePeriod: PeriodSnapshot,
        precomputedROI: SubscriptionROI?,
        chinese: Bool,
        currencyContext: CurrencyDisplayContext
    ) -> [String] {
        var lines: [String] = []
        let kindLabel = summary.isNetIncome
            ? L("Net income", chinese: chinese)
            : L("Total cost", chinese: chinese)
        var totalLine = "\(kindLabel) \(summary.amount)"
        if let dailyAvg = summary.dailyAvg {
            totalLine += " · \(L("Daily avg", chinese: chinese)) \(dailyAvg)"
        }
        lines.append(totalLine)
        if summary.estimatedCostUSD > 0.0001 || activePeriod.hasPricedUsage {
            let roi = precomputedROI ?? SubscriptionROI.evaluate(
                items: summary.entries.flatMap(\.items),
                estimatedAPIUSD: summary.estimatedCostUSD,
                exchangeRates: currencyContext.exchangeRates
            )
            let formattedAPI = Fmt.currency(
                summary.estimatedCostUSD,
                currency: currencyContext.currency,
                exchangeRates: currencyContext.exchangeRates
            )
            var apiLine = "\(L("Est. API Value", chinese: chinese)) \(formattedAPI)"
            if roi.isComparable,
               let subtitle = roi.headerSubtitle(
                   currency: currencyContext.currency,
                   exchangeRates: currencyContext.exchangeRates,
                   chinese: chinese
               )
            {
                apiLine += " · \(subtitle.text)"
            }
            if let partial = SubscriptionSectionView.partialCoverageText(for: activePeriod, chinese: chinese) {
                apiLine += " · \(partial)"
            }
            lines.append(apiLine)
        }
        let agentLines = summary.entries.prefix(6).compactMap { entry -> String? in
            guard let total = SubscriptionFmt.periodTotal(
                for: entry.items,
                preferredCurrency: currencyContext.currency
            ) else { return nil }
            return "\(AgentStyle.displayName(for: entry.key)) \(total)"
        }
        if !agentLines.isEmpty {
            lines.append(agentLines.joined(separator: " · "))
        }
        return lines
    }

    private func focusAgentFromLive(_ agentID: String, target: (TimePeriod, Int)) {
        withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
            state.selectedPeriod = target.0
            state.periodOffset = target.1
            state.selectedModelAgent = agentID
            state.sankeyPinnedTarget = nil
            state.sankeyAnchorNode = nil
            scrollToAgentTrigger += 1
        }
    }

    private func liveTooltip(_ live: LiveAgent, todayTotal: Int, clickable: Bool) -> String {
        Self.liveTooltip(live, todayTotal: todayTotal, clickable: clickable, chinese: prefersChinese)
    }

    static func liveTooltip(
        _ live: LiveAgent,
        todayTotal: Int,
        clickable: Bool,
        chinese: Bool = prefersChinese,
        now: Date = Date()
    ) -> String {
        var lines = [AgentStyle.displayName(for: live.id)]
        var todayLine = "\(L("today", chinese: chinese)) \(Fmt.tokens(live.today.tokens))"
        if todayTotal > 0, live.today.tokens > 0 {
            let share = Self.shareText(live.today.tokens, of: todayTotal)
            todayLine += chinese ? "（占今日 \(share)）" : " (\(share) of today)"
        }
        lines.append(todayLine)
        if let hour = live.hour {
            lines
                .append(
                    "\(L("this hour", chinese: chinese)) \(Fmt.tokens(hour.tokens)) · \(hour.messages) \(L("msgs", chinese: chinese))"
                )
        }
        if let last = live.lastActivity {
            lines.append(Self.activityAge(last, now: now, chinese: chinese))
        }
        if !live.models.isEmpty {
            lines.append(live.models.joined(separator: " · "))
        }
        if clickable {
            lines.append(L("Click to inspect in By Agent", chinese: chinese))
        } else {
            lines.append(L("No recorded usage in available periods", chinese: chinese))
        }
        return lines.joined(separator: "\n")
    }

    static func activityAge(_ date: Date, now: Date = Date(), chinese: Bool = prefersChinese) -> String {
        let minutes = SafeNumerics.safeSaturatingRoundedInt(floor(now.timeIntervalSince(date) / 60)) ?? 0
        if minutes < 1 { return chinese ? "刚刚活跃" : "active just now" }
        return chinese ? "\(minutes) 分钟前活跃" : "active \(minutes) min ago"
    }

    private var resolvedExtraQuotas: [ProviderQuota] {
        let settings = store.quotaSettings
        if let overrideQuotas {
            let shownKeys = Set(store.statusBarQuotas.map(\.accountKey))
            return overrideQuotas.filter {
                !shownKeys.contains($0.accountKey)
                    && !settings.isProviderHidden($0.accountKey)
                    && !settings.visibleMetrics(for: $0).isEmpty
            }
        }
        return store.todayCardQuotas.filter { !settings.visibleMetrics(for: $0).isEmpty }
    }

    static func quotaStaleTitle(
        lastSuccessfulQuotaFetch: Date?,
        now: Date = Date(),
        chinese: Bool = prefersChinese
    ) -> String {
        let base = L("Quota stale", chinese: chinese)
        if let age = QuotaHealthState.staleAgeLabel(since: lastSuccessfulQuotaFetch, now: now, chinese: chinese) {
            return "\(base) · \(age)"
        }
        return base
    }

    static func quotaAuthExpiredTitle(
        lastSuccessfulQuotaFetch: Date?,
        now: Date = Date(),
        chinese: Bool = prefersChinese
    ) -> String {
        let base = L("Credentials expired", chinese: chinese)
        if let age = QuotaHealthState.staleAgeLabel(since: lastSuccessfulQuotaFetch, now: now, chinese: chinese) {
            return "\(base) · \(age)"
        }
        return base
    }

    static func quotaAuthExpiredDetail(
        sources: [SourceHealth],
        chinese: Bool = prefersChinese
    ) -> String {
        var seen: Set<String> = []
        let names = sources
            .map { $0.source.displayName(chinese: chinese) }
            .filter { seen.insert($0).inserted }
        let label = names.joined(separator: chinese ? "、" : ", ")
        if label.isEmpty {
            return chinese
                ? "登录会话已过期。请重新登录以恢复实时配额跟踪。"
                : "Session expired. Sign in again to resume live quota tracking."
        }
        return chinese
            ? "\(label) 登录会话已过期。请重新登录以恢复实时配额跟踪。"
            : "\(label) session expired. Sign in again to resume live quota tracking."
    }

    struct ExpiredProviderRecoveryItem: Identifiable, Equatable {
        let id: String
        let providerKey: String
        let providerDisplayName: String
        let sourceDisplayName: String
        let iconClientID: String
        let supportsBrowserOAuth: Bool
    }

    static func quotaAuthExpiredCommands(sources: [SourceHealth]) -> [String] {
        var seen: Set<String> = []
        return sources.compactMap(\.source.reauthCommand).filter { seen.insert($0).inserted }
    }

    static func quotaAuthExpiredProviderRecoveries(
        sources: [SourceHealth],
        chinese: Bool = prefersChinese
    ) -> [ExpiredProviderRecoveryItem] {
        var itemsByProvider: [String: ExpiredProviderRecoveryItem] = [:]
        var orderedKeys: [String] = []

        for health in sources {
            guard health.source.reauthCommand == nil else { continue }
            let rawProvider: String
            let isWebSession: Bool
            switch health.source {
            case let .webSession(provider):
                rawProvider = provider
                isWebSession = true
            case let .directAPI(provider):
                rawProvider = provider
                isWebSession = false
            default:
                continue
            }

            let providerKey = ProviderCatalog.normalizeProviderKey(rawProvider)
            guard !providerKey.isEmpty else { continue }
            let entry = ProviderCatalog.entry(for: providerKey)
            let providerDisplayName = entry?.displayName(chinese: chinese)
                ?? QuotaParser.displayName(forProvider: providerKey)
            let iconClientID = entry?.iconClientID ?? providerKey
            let supportsBrowserOAuth = isWebSession && ProviderAuthMode.supportsBrowserOAuth(for: providerKey)
            let item = ExpiredProviderRecoveryItem(
                id: providerKey,
                providerKey: providerKey,
                providerDisplayName: providerDisplayName,
                sourceDisplayName: health.source.displayName(chinese: chinese),
                iconClientID: iconClientID,
                supportsBrowserOAuth: supportsBrowserOAuth
            )

            if let existing = itemsByProvider[providerKey] {
                if !existing.supportsBrowserOAuth, item.supportsBrowserOAuth {
                    itemsByProvider[providerKey] = item
                }
            } else {
                orderedKeys.append(providerKey)
                itemsByProvider[providerKey] = item
            }
        }

        return orderedKeys.compactMap { itemsByProvider[$0] }
    }

    @ViewBuilder
    private func quotaHealthBanner() -> some View {
        let expiredSources = store.quotaHealth.authExpiredSources
        if store.isPopoverOpen {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                quotaHealthBannerContent(expiredSources: expiredSources, now: context.date)
            }
        } else {
            quotaHealthBannerContent(expiredSources: expiredSources, now: Date())
        }
    }

    @ViewBuilder
    private func quotaHealthBannerContent(expiredSources: [SourceHealth], now: Date) -> some View {
        if !expiredSources.isEmpty {
            authExpiredBanner(
                sources: expiredSources,
                title: Self.quotaAuthExpiredTitle(
                    lastSuccessfulQuotaFetch: store.lastSuccessfulQuotaFetch,
                    now: now
                )
            )
        } else {
            healthBanner(
                title: Self.quotaStaleTitle(
                    lastSuccessfulQuotaFetch: store.lastSuccessfulQuotaFetch,
                    now: now
                ),
                detail: store.quotaHealth.failureSummary(),
                isRetrying: store.isQuotaRefreshing,
                onRetry: { store.refresh(force: true) },
                onDismiss: { store.dismissQuotaWarning() }
            )
        }
    }

    private func authExpiredBanner(sources: [SourceHealth], title: String) -> some View {
        let warningColor = ZColor.warning(
            for: colorScheme,
            contrast: colorSchemeContrast,
            preferences: statusColorPreferences
        )
        let commands = Self.quotaAuthExpiredCommands(sources: sources)
        let providerRecoveries = Self.quotaAuthExpiredProviderRecoveries(sources: sources)
        return PopoverAlertBannerCard(
            iconName: "exclamationmark.triangle",
            title: title,
            detail: Self.quotaAuthExpiredDetail(sources: sources),
            accentColor: warningColor,
            onDismiss: { store.dismissQuotaWarning() },
            content: {
                if !commands.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(commands, id: \.self) { command in
                            authExpiredCommandChip(command: command)
                        }
                    }
                    TerminalRecoveryNoticeSlot(commands: commands)
                }

                if !providerRecoveries.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(providerRecoveries) { item in
                            authExpiredProviderRecoveryRow(item: item)
                        }
                    }
                }

                BannerPillFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    healthBannerRetryButton(
                        warningColor: warningColor,
                        isRetrying: store.isQuotaRefreshing,
                        onRetry: { store.refresh(force: true) }
                    )
                    if providerRecoveries.isEmpty {
                        BannerSecondaryPillButton(title: L("Providers & Keys")) {
                            store.openSettings(tab: .providers)
                        }
                    }
                    BannerSecondaryPillButton(title: L("Open Log")) {
                        store.openLogs()
                    }
                    BannerSecondaryPillButton(title: L("Copy Diagnostics")) {
                        store.copyDiagnostics()
                    }
                }
            }
        )
    }

    private func authExpiredProviderRecoveryRow(item: ExpiredProviderRecoveryItem) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(alignment: .center, spacing: 6) {
            HStack(spacing: 5) {
                AgentIconView(clientID: item.iconClientID, size: 16)
                Text(item.sourceDisplayName)
                    .font(ZType.microMedium)
                    .foregroundStyle(Color.primary.opacity(colorScheme == .dark ? 0.92 : 0.88))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(minWidth: 0, alignment: .leading)
            Spacer(minLength: 4)
            if item.supportsBrowserOAuth {
                Button {
                    store.openProviderSetup(forProvider: item.providerKey)
                    if !store.isKeychainAccessDisabled {
                        store.startBrowserOAuthSignIn(forProvider: item.providerKey)
                    }
                } label: {
                    Text(L("Sign In Again"))
                        .font(ZType.microSemibold)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.92), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            BannerSecondaryPillButton(
                title: String(format: L("Open %@ Settings"), item.providerDisplayName)
            ) {
                store.openProviderSetup(forProvider: item.providerKey)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.045), in: shape)
        .overlay {
            shape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 0.5)
        }
    }

    private func authExpiredCommandChip(command: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(alignment: .center, spacing: 6) {
            HStack(spacing: 5) {
                Text("$")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                Text(command)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.primary.opacity(colorScheme == .dark ? 0.92 : 0.88))
                    .textSelection(.enabled)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if Store.canRunInTerminal(command) {
                RunInTerminalPillButton {
                    store.runAllowedCommandInTerminal(command)
                }
            }
            TimedCopyPillButton(text: command, resetKey: command)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            colorScheme == .dark ? Color.black.opacity(0.32) : Color.black.opacity(0.045),
            in: shape
        )
        .overlay {
            shape.strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.09),
                lineWidth: 0.5
            )
        }
    }

    private func terminalAction(for command: String?) -> (() -> Void)? {
        guard let command, Store.canRunInTerminal(command) else { return nil }
        return { store.runAllowedCommandInTerminal(command) }
    }

    private func healthBanner(
        title: String,
        detail: String,
        isRetrying: Bool,
        onRetry: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) -> some View {
        let warningColor = ZColor.warning(
            for: colorScheme,
            contrast: colorSchemeContrast,
            preferences: statusColorPreferences
        )
        return PopoverAlertBannerCard(
            iconName: "exclamationmark.triangle",
            title: title,
            detail: detail,
            accentColor: warningColor,
            onDismiss: onDismiss
        ) {
            BannerPillFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                healthBannerRetryButton(
                    warningColor: warningColor,
                    isRetrying: isRetrying,
                    onRetry: onRetry
                )

                BannerSecondaryPillButton(title: L("Open Log")) {
                    store.openLogs()
                }

                BannerSecondaryPillButton(title: L("Copy Diagnostics")) {
                    store.copyDiagnostics()
                }

                BannerSecondaryPillButton(title: L("Help")) {
                    store.openTroubleshootingGuide()
                }
            }
        }
    }

    private func healthBannerRetryButton(
        warningColor: Color,
        isRetrying: Bool,
        onRetry: @escaping () -> Void
    ) -> some View {
        Button(action: onRetry) {
            Group {
                if isRetrying {
                    HStack(spacing: 4) {
                        ProgressView()
                            .controlSize(.mini)
                        Text(L("Refreshing…"))
                    }
                } else {
                    Text(L("Retry"))
                }
            }
            .font(ZType.microSemibold)
            .foregroundStyle(warningColor)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(
                warningColor.opacity(colorScheme == .dark ? 0.20 : 0.14),
                in: Capsule()
            )
            .overlay {
                Capsule().strokeBorder(
                    warningColor.opacity(colorScheme == .dark ? 0.36 : 0.30),
                    lineWidth: 0.5
                )
            }
            .opacity(isRetrying ? 0.72 : 1.0)
        }
        .buttonStyle(.plain)
        .disabled(isRetrying)
    }

    private struct InitialLoadRecoveryCard: View {
        let error: ScanError
        let loading: Bool
        let onRetry: () -> Void
        let onRunInTerminal: (() -> Void)?

        @State private var detailsExpanded: Bool
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.colorSchemeContrast) private var colorSchemeContrast
        @Environment(\.statusColorPreferences) private var statusColorPreferences
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        init(
            error: ScanError,
            loading: Bool,
            initialDetailsExpanded: Bool = false,
            onRetry: @escaping () -> Void,
            onRunInTerminal: (() -> Void)? = nil
        ) {
            self.error = error
            self.loading = loading
            _detailsExpanded = State(initialValue: initialDetailsExpanded)
            self.onRetry = onRetry
            self.onRunInTerminal = onRunInTerminal
        }

        var body: some View {
            let warningColor = ZColor.warning(
                for: colorScheme,
                contrast: colorSchemeContrast,
                preferences: statusColorPreferences
            )
            let badgeShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            let buttonShape = RoundedRectangle(cornerRadius: 8, style: .continuous)

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    ZStack {
                        badgeShape
                            .fill(warningColor.opacity(colorScheme == .dark ? 0.16 : 0.12))
                        badgeShape
                            .strokeBorder(warningColor.opacity(0.32), lineWidth: 0.75)
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(warningColor)
                    }
                    .frame(width: 28, height: 28)
                    .padding(.top, 1)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(error.title)
                            .font(ZType.title)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(error.summary)
                            .font(ZType.rowTitle)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let command = error.remediationCommand, !command.isEmpty {
                    RemediationCommandView(
                        command: command,
                        error: error,
                        style: .card,
                        onRunInTerminal: onRunInTerminal
                    )
                    TerminalRecoveryNoticeSlot(commands: [command])
                }

                if let details = error.technicalDetails, !details.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 6) {
                            Button {
                                withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
                                    detailsExpanded.toggle()
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .rotationEffect(.degrees(detailsExpanded ? 0 : -90))
                                    Text(L("Technical details"))
                                        .font(ZType.captionMedium)
                                }
                                .foregroundStyle(.secondary)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L("Technical details"))

                            Spacer(minLength: 4)

                            TimedCopyPillButton(text: details, resetKey: error)
                        }

                        if detailsExpanded {
                            ErrorLogWell(text: details, maxHeight: 160)
                                .transition(.opacity)
                        }
                    }
                }

                Button(action: onRetry) {
                    HStack(spacing: 6) {
                        if loading {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.75)
                            Text(L("Scanning…"))
                                .font(ZType.rowTitleBold)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 12, weight: .semibold))
                            Text(L("Retry scan"))
                                .font(ZType.rowTitleBold)
                        }
                    }
                    .foregroundStyle(colorScheme == .dark ? Color(red: 0.17, green: 0.09, blue: 0.0) : .white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(
                        warningColor.opacity(loading ? 0.65 : 1.0),
                        in: buttonShape
                    )
                    .contentShape(buttonShape)
                }
                .buttonStyle(.plain)
                .disabled(loading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface()
        }
    }

    private struct CachedErrorBanner: View {
        let error: ScanError
        let loading: Bool
        let onRetry: () -> Void
        let onDismiss: () -> Void
        var onRunInTerminal: (() -> Void)?

        @State private var detailsExpanded = false
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.colorSchemeContrast) private var colorSchemeContrast
        @Environment(\.statusColorPreferences) private var statusColorPreferences
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var hasExpandableContent: Bool {
            let hasDetails = error.technicalDetails.map { !$0.isEmpty } ?? false
            let hasCommand = error.remediationCommand.map { !$0.isEmpty } ?? false
            return hasDetails || hasCommand
        }

        var body: some View {
            let warningColor = ZColor.warning(
                for: colorScheme,
                contrast: colorSchemeContrast,
                preferences: statusColorPreferences
            )

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(warningColor)

                    Text(error.summary)
                        .font(ZType.captionMedium)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 4)

                    if hasExpandableContent {
                        Button {
                            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                                detailsExpanded.toggle()
                            }
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.secondary)
                                .rotationEffect(.degrees(detailsExpanded ? 0 : -90))
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(HoverPillButtonStyle(
                            horizontalPadding: 0,
                            verticalPadding: 0,
                            cornerRadius: 4,
                            baseOpacity: 0
                        ))
                        .accessibleIconButton(detailsExpanded ? L("Hide details") : L("Show details"))
                    }

                    Button(action: onRetry) {
                        if loading {
                            HStack(spacing: 4) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text(L("Scanning…"))
                            }
                        } else {
                            Text(L("Retry"))
                        }
                    }
                    .font(ZType.microSemibold)
                    .foregroundStyle(warningColor)
                    .buttonStyle(HoverPillButtonStyle(
                        horizontalPadding: 6,
                        verticalPadding: 2,
                        cornerRadius: 4,
                        baseOpacity: 0.10
                    ))
                    .disabled(loading)

                    BannerDismissButton(action: onDismiss)
                }

                if detailsExpanded {
                    if let command = error.remediationCommand, !command.isEmpty {
                        RemediationCommandView(
                            command: command,
                            error: error,
                            style: .compact,
                            onRunInTerminal: onRunInTerminal
                        )
                        TerminalRecoveryNoticeSlot(commands: [command])
                    }

                    if let details = error.technicalDetails, !details.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .center, spacing: 6) {
                                Text(L("Technical details"))
                                    .font(ZType.microMedium)
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 4)
                                TimedCopyPillButton(text: details, resetKey: error)
                            }
                            ErrorLogWell(text: details, maxHeight: 120)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(warningColor.opacity(colorScheme == .dark ? 0.14 : 0.10), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(warningColor.opacity(colorScheme == .dark ? 0.28 : 0.24), lineWidth: 0.5)
            }
        }
    }

    private struct DismissedEmptyStateCard: View {
        let isBinaryMissing: Bool
        let onScan: () -> Void
        let onShowSetup: () -> Void

        var body: some View {
            VStack(spacing: 8) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.secondary)
                VStack(spacing: 3) {
                    Text(L("No usage data yet"))
                        .font(ZType.rowTitleBold)
                        .foregroundStyle(.primary)
                    Text(
                        isBinaryMissing
                            ? L("tokscale CLI is not installed. Reopen the setup checklist to install it later.")
                            : L("Run a scan to inspect your local agent sessions.")
                    )
                    .font(ZType.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Button(action: onScan) {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(L("Scan now"))
                                .font(ZType.captionSemibold)
                        }
                        .foregroundStyle(.primary)
                    }
                    .buttonStyle(HoverPillButtonStyle(
                        horizontalPadding: 12,
                        verticalPadding: 5,
                        cornerRadius: 6,
                        baseOpacity: 0.12
                    ))

                    Button(action: onShowSetup) {
                        Text(L("Show setup checklist"))
                            .font(ZType.captionMedium)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .cardSurface()
        }
    }

    struct QuotaRowMetricItem {
        let label: String
        let value: String
        let percent: Double?
        let resetsAt: Date?
        let windowDuration: TimeInterval?
        let window: QuotaHistoryWindow?
        let pace: QuotaPaceAssessment?
        let isSpendOverage: Bool
    }

    @ViewBuilder
    private func otherQuotaRow(_ quota: ProviderQuota) -> some View {
        let orientation = store.quotaSettings.quotaOrientation
        let paceSchedule = store.quotaSettings.paceSchedule
        let now = Date()
        let visibleMetrics = store.quotaSettings.visibleMetrics(for: quota)
        let items: [QuotaRowMetricItem] = visibleMetrics.compactMap { metric in
            Self.quotaRowMetricItem(
                for: metric,
                orientation: orientation,
                paceSchedule: paceSchedule,
                spendOverageLabel: quota.spendOverage?.label,
                now: now
            )
        }
        if !items.isEmpty {
            let resetStyle = store.quotaSettings.resetTimeDisplayStyle
            let tooltip = Self.otherQuotaTooltip(
                quota,
                allQuotas: store.quotas,
                hidePersonalInfo: store.quotaSettings.hidePersonalInfo,
                hiddenMetricLabels: store.quotaSettings.hiddenMetricLabels,
                orientation: orientation,
                paceSchedule: paceSchedule,
                resetTimeDisplayStyle: resetStyle,
                now: now
            )
            let hasWindowBar = items.contains { $0.percent != nil && ($0.pace != nil || $0.resetsAt != nil) }
            if hasWindowBar {
                windowQuotaPaceStrip(quota: quota, items: items, orientation: orientation, now: now).help(tooltip)
            } else {
                compactQuotaRow(quota: quota, items: items, orientation: orientation).help(tooltip)
            }
        }
    }

    static func quotaRowMetricItem(
        for metric: QuotaMetricItem,
        orientation: StatusBarQuotaOrientation,
        paceSchedule: QuotaPaceSchedule,
        spendOverageLabel: String? = nil,
        now: Date
    ) -> QuotaRowMetricItem? {
        let pace = QuotaPaceCalculator.evaluate(metric: metric, now: now, schedule: paceSchedule)
        let window = QuotaHistoryWindow.from(metricLabel: metric.label)
        let clampedPercent = metric.remainingPercent.flatMap(SafeNumerics.clampedPercent)
        let isSpendOverage = spendOverageLabel.map {
            metric.label.caseInsensitiveCompare($0) == .orderedSame
        } ?? false
        if window == nil, let label = metric.remainingLabel, !label.isEmpty {
            return QuotaRowMetricItem(
                label: DirectAPIMetricLabel.localizedLabel(for: metric.label),
                value: label,
                percent: clampedPercent,
                resetsAt: metric.resetsAt,
                windowDuration: metric.windowDuration,
                window: window,
                pace: nil,
                isSpendOverage: isSpendOverage
            )
        }
        if let pct = clampedPercent,
           let displayedText = QuotaOrientationFormatter.percentText(
               fromRemaining: pct,
               orientation: orientation
           )
        {
            return QuotaRowMetricItem(
                label: DirectAPIMetricLabel.localizedLabel(for: metric.label),
                value: displayedText,
                percent: pct,
                resetsAt: metric.resetsAt,
                windowDuration: metric.windowDuration,
                window: window,
                pace: pace,
                isSpendOverage: isSpendOverage
            )
        }
        if let label = metric.remainingLabel, !label.isEmpty {
            return QuotaRowMetricItem(
                label: DirectAPIMetricLabel.localizedLabel(for: metric.label),
                value: label,
                percent: nil,
                resetsAt: metric.resetsAt,
                windowDuration: metric.windowDuration,
                window: window,
                pace: nil,
                isSpendOverage: isSpendOverage
            )
        }
        return nil
    }

    private func toggleQuotaBurndown(for providerKey: String) {
        withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
            if state.expandedQuotaProviders.contains(providerKey) {
                state.expandedQuotaProviders.remove(providerKey)
            } else {
                state.expandedQuotaProviders.insert(providerKey)
            }
        }
    }

    private func windowQuotaPaceStrip(
        quota: ProviderQuota,
        items: [QuotaRowMetricItem],
        orientation: StatusBarQuotaOrientation,
        now: Date
    ) -> some View {
        let dominantTier = QuotaPaceCalculator.dominantTier(
            for: quota,
            now: now,
            schedule: store.quotaSettings.paceSchedule
        )
        let isExpanded = state.expandedQuotaProviders.contains(quota.canonicalKey)
        let isDetailsExpanded = state.expandedQuotaDetailsProviders.contains(quota.accountKey)
        let primaryItems = items.filter { $0.window != nil }
        let visiblePrimary = primaryItems.isEmpty ? items : primaryItems
        let extraItems = primaryItems.isEmpty ? [] : items.filter { $0.window == nil }
        let hasBurndownWindow = visiblePrimary.contains { $0.window != nil && $0.percent != nil }
        let hideInfo = store.quotaSettings.hidePersonalInfo
        let providerTitle = quota.displayTitle(in: store.quotas, hidePersonalInfo: hideInfo)
        return VStack(alignment: .leading, spacing: 6) {
            windowQuotaHeaderView(
                providerTitle: providerTitle,
                providerKey: quota.canonicalKey,
                isExpanded: isExpanded,
                hasBurndownWindow: hasBurndownWindow,
                dominantTier: dominantTier
            )

            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(visiblePrimary.enumerated()), id: \.offset) { _, item in
                    windowQuotaMetricRow(
                        item,
                        orientation: orientation,
                        providerKey: quota.canonicalKey,
                        isExpanded: isExpanded,
                        now: now
                    )
                }
            }

            if !extraItems.isEmpty {
                extraQuotaDisclosureSection(
                    quota: quota,
                    extraItems: extraItems,
                    orientation: orientation,
                    isExpanded: isDetailsExpanded
                )
            }
        }
    }

    @ViewBuilder
    private func quotaProviderHeaderButton(
        provider: String,
        providerKey: String,
        isExpanded: Bool,
        hasBurndownWindow: Bool
    ) -> some View {
        if hasBurndownWindow {
            Button {
                toggleQuotaBurndown(for: providerKey)
            } label: {
                HStack(alignment: .center, spacing: 4) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 9, alignment: .center)
                    Text(provider)
                        .font(ZType.rowTitleBold)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibleQuotaHeader(provider: provider, isExpanded: isExpanded)
        } else {
            Text(provider)
                .font(ZType.rowTitleBold)
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func windowQuotaMetricRow(
        _ item: QuotaRowMetricItem,
        orientation: StatusBarQuotaOrientation,
        providerKey: String,
        isExpanded: Bool,
        now: Date
    ) -> some View {
        let healthColor = quotaHealthColor(percent: item.percent, pace: item.pace)
        let statusText = QuotaOrientationFormatter.labeledPercent(fromRemaining: item.percent, orientation: orientation)
        if let pct = item.percent, let statusText {
            let rowContent = windowQuotaBarContent(
                item,
                percent: pct,
                orientation: orientation,
                statusText: statusText,
                healthColor: healthColor
            )
            VStack(alignment: .leading, spacing: 4) {
                if let window = item.window {
                    Button {
                        toggleQuotaBurndown(for: providerKey)
                    } label: {
                        rowContent
                    }
                    .buttonStyle(.plain)
                    .hoverRowHighlight()
                    .accessibilityHint(isExpanded ? L("Hide burndown chart") : L("Show burndown chart"))

                    if isExpanded {
                        QuotaBurndownSparkline(
                            series: store.quotaHistorySeries(providerKey: providerKey, window: window),
                            resetsAt: item.resetsAt,
                            windowDuration: item.windowDuration ?? window.defaultDuration,
                            accentColor: healthColor,
                            orientation: orientation,
                            paceSchedule: store.quotaSettings.paceSchedule,
                            now: now
                        )
                        .padding(.leading, 54)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                    }
                } else {
                    rowContent
                }
            }
        } else {
            HStack(alignment: .center, spacing: 6) {
                Circle().fill(healthColor).frame(width: 5, height: 5)
                Text(item.label).font(ZType.micro).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 6)
                Text(item.value)
                    .font(ZType.microSemibold.monospacedDigit())
                    .foregroundStyle(Color.primary.opacity(0.85))
                    .lineLimit(1)
            }
        }
    }

    private func windowQuotaBarContent(
        _ item: QuotaRowMetricItem,
        percent: Double,
        orientation: StatusBarQuotaOrientation,
        statusText: String,
        healthColor: Color
    ) -> some View {
        let subtitle = quotaMetricSubtitle(item)
        let isLow = isQuotaLow(item.percent, pace: item.pace)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center, spacing: 8) {
                Text(item.label)
                    .font(ZType.microMedium)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: 46, alignment: .leading)
                quotaPaceBar(percent: percent, orientation: orientation, pace: item.pace, healthColor: healthColor)
                Text(statusText)
                    .font(ZType.microSemibold.monospacedDigit())
                    .foregroundStyle(isLow ? healthColor : Color.primary.opacity(0.88))
                    .lineLimit(1)
                    .fixedSize()
            }
            if let subtitle {
                Text(subtitle)
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, 54)
            }
        }
        .contentShape(Rectangle())
    }

    func quotaPaceBar(
        percent: Double,
        orientation: StatusBarQuotaOrientation,
        pace: QuotaPaceAssessment?,
        healthColor: Color
    ) -> some View {
        let fillFraction = QuotaOrientationFormatter.barFillFraction(
            fromRemaining: percent,
            orientation: orientation
        ) ?? 0
        let trackFill = Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
        let tickFill = colorScheme == .dark ? Color.white.opacity(0.92) : Color.black.opacity(0.78)
        return GeometryReader { geo in
            let width = max(0, geo.size.width)
            let fillWidth = fillFraction > 0 ? min(width, max(3, width * CGFloat(fillFraction))) : 0
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(trackFill)
                    .frame(height: 5)
                if fillWidth > 0 {
                    Capsule()
                        .fill(healthColor)
                        .frame(width: fillWidth, height: 5)
                }
                if let pace, pace.hasElapsedMarker, width > 2 {
                    let tickX = min(max(1, width * CGFloat(pace.elapsedFraction)), width - 1)
                    Capsule()
                        .fill(tickFill)
                        .frame(width: 1.5, height: 9)
                        .offset(x: tickX - 0.75)
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: 10)
    }

    private func quotaPaceBadge(_ tier: QuotaPaceTier) -> some View {
        let tone = paceTierColor(tier)
        return HStack(alignment: .center, spacing: 4) {
            Circle()
                .fill(tone)
                .frame(width: 5, height: 5)
            Text(tier.label())
                .font(ZType.microSemibold)
                .foregroundStyle(tone)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(
            tone.opacity(colorScheme == .dark ? 0.16 : 0.11),
            in: Capsule()
        )
        .overlay {
            Capsule().strokeBorder(tone.opacity(colorScheme == .dark ? 0.34 : 0.24), lineWidth: 0.5)
        }
    }

    private func quotaMetricSubtitle(_ item: QuotaRowMetricItem) -> String? {
        var parts: [String] = []
        if item.window == nil, item.percent != nil, !item.value.isEmpty, !item.value.hasSuffix("%") {
            parts.append(item.value)
        }
        if let pace = item.pace, let forecast = QuotaPaceFormatter.forecastLine(for: pace) {
            parts.append(forecast)
        }
        if let label = SharedDateFormatter.resetsLabel(
            for: item.resetsAt,
            style: store.quotaSettings.resetTimeDisplayStyle,
            detailed: true,
            capitalized: true
        ) {
            parts.append(label)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func compactQuotaRow(
        quota: ProviderQuota,
        items: [QuotaRowMetricItem],
        orientation: StatusBarQuotaOrientation
    ) -> some View {
        let hasPct = items.contains { $0.percent != nil && $0.value.hasSuffix("%") }
        let suffix = QuotaOrientationFormatter.suffixLabel(orientation: orientation)
        let baseTitle = quota.displayTitle(
            in: store.quotas,
            hidePersonalInfo: store.quotaSettings.hidePersonalInfo
        )
        let providerTitle = hasPct ? "\(baseTitle) · \(suffix)" : baseTitle
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 8) {
                Text(providerTitle)
                    .font(ZType.microSemibold)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Spacer(minLength: 8)
                quotaMetricsCluster(items)
                    .fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(providerTitle)
                    .font(ZType.microSemibold)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                quotaMetricsCluster(items)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(providerTitle)
                    .font(ZType.microSemibold)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                compactQuotaStackedList(items)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func compactQuotaStackedList(_ items: [QuotaRowMetricItem]) -> some View {
        VStack(alignment: .leading, spacing: 2.5) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                let healthColor = quotaHealthColor(percent: item.percent, pace: item.pace)
                HStack(alignment: .center, spacing: 6) {
                    HStack(alignment: .center, spacing: 4) {
                        Circle()
                            .fill(healthColor)
                            .frame(width: 5, height: 5)
                        Text(item.label)
                            .font(ZType.micro)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Text(item.value)
                        .font(ZType.microSemibold.monospacedDigit())
                        .foregroundStyle(isQuotaLow(item.percent, pace: item.pace) ? healthColor : Color.primary
                            .opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
    }

    private func quotaMetricsCluster(_ items: [QuotaRowMetricItem]) -> some View {
        HStack(alignment: .center, spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                let healthColor = quotaHealthColor(percent: item.percent, pace: item.pace)
                HStack(alignment: .center, spacing: 3.5) {
                    Circle()
                        .fill(healthColor)
                        .frame(width: 5, height: 5)
                    Text(item.label)
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(item.value)
                        .font(ZType.microSemibold.monospacedDigit())
                        .foregroundStyle(isQuotaLow(item.percent, pace: item.pace) ? healthColor : Color.primary
                            .opacity(0.85))
                        .lineLimit(1)
                }
                .fixedSize()
            }
        }
    }

    func isQuotaLow(_ percent: Double?, pace: QuotaPaceAssessment? = nil) -> Bool {
        if let tier = pace?.tier {
            return tier == .runningHot
        }
        guard let percent else { return false }
        return percent < 15
    }

    private func paceTierColor(_ tier: QuotaPaceTier) -> Color {
        switch tier {
        case .runningHot:
            ZColor.critical(
                for: colorScheme,
                contrast: colorSchemeContrast,
                preferences: statusColorPreferences
            )
        case .onTrack:
            ZColor.positiveSubtle(
                for: colorScheme,
                contrast: colorSchemeContrast,
                preferences: statusColorPreferences
            )
        case .roomToSpare:
            ZColor.positive(
                for: colorScheme,
                contrast: colorSchemeContrast,
                preferences: statusColorPreferences
            )
        }
    }

    func quotaHealthColor(percent: Double?, pace: QuotaPaceAssessment? = nil) -> Color {
        guard percent != nil || pace?.tier != nil else { return .secondary }
        return SharedQuotaColors.healthColor(
            remainingPercent: percent,
            pace: pace,
            isWeekly: false,
            isFullColor: true,
            colorScheme: colorScheme,
            highContrast: statusColorPreferences.effectiveHighContrast(for: colorSchemeContrast),
            overrides: statusColorPreferences.overrides
        )
    }

    static func otherQuotaTooltip(
        _ quota: ProviderQuota,
        allQuotas: [ProviderQuota] = [],
        hidePersonalInfo: Bool = false,
        hiddenMetricLabels: [String: [String]] = [:],
        orientation: StatusBarQuotaOrientation = .remaining,
        paceSchedule: QuotaPaceSchedule = .default,
        resetTimeDisplayStyle: ResetTimeDisplayStyle = .clockTime,
        now: Date = Date(),
        chinese: Bool = prefersChinese,
        calendar: Calendar = .current,
        locale: Locale? = nil
    ) -> String {
        let visibleMetrics = QuotaDisplaySettings.visibleMetrics(
            for: quota,
            hiddenMetricLabels: hiddenMetricLabels
        )
        guard !visibleMetrics.isEmpty else { return "" }
        let resolvedAllQuotas = allQuotas.isEmpty ? [quota] : allQuotas
        var lines = [quota.headerTitle(in: resolvedAllQuotas, hidePersonalInfo: hidePersonalInfo)]
        var usedSchedule = false
        let tooltipContext = OtherQuotaTooltipContext(
            orientation: orientation,
            paceSchedule: paceSchedule,
            resetTimeDisplayStyle: resetTimeDisplayStyle,
            now: now,
            chinese: chinese,
            calendar: calendar,
            locale: locale
        )
        for metric in visibleMetrics {
            let (text, usesWorkSchedule) = otherQuotaTooltipMetricText(metric, context: tooltipContext)
            if usesWorkSchedule {
                usedSchedule = true
            }
            lines.append(text)
        }
        if usedSchedule {
            let label = L("Pace schedule", chinese: chinese)
            let sep = chinese ? "：" : ": "
            lines.append("\(label)\(sep)\(paceSchedule.compactSummary(chinese: chinese))")
        }
        return lines.joined(separator: "\n")
    }

    private struct OtherQuotaTooltipContext {
        let orientation: StatusBarQuotaOrientation
        let paceSchedule: QuotaPaceSchedule
        let resetTimeDisplayStyle: ResetTimeDisplayStyle
        let now: Date
        let chinese: Bool
        let calendar: Calendar
        let locale: Locale?
    }

    private static func otherQuotaTooltipMetricText(
        _ metric: QuotaMetricItem,
        context: OtherQuotaTooltipContext
    ) -> (text: String, usesWorkSchedule: Bool) {
        var pieces: [String] = [
            DirectAPIMetricLabel.localizedLabel(for: metric.label, chinese: context.chinese)
        ]
        if let pctText = QuotaOrientationFormatter.labeledPercent(
            fromRemaining: metric.remainingPercent,
            orientation: context.orientation,
            chinese: context.chinese
        ) {
            pieces.append(pctText)
        }
        if let label = metric.remainingLabel, !label.isEmpty {
            pieces.append("(\(label))")
        }
        var usesWorkSchedule = false
        if let pace = QuotaPaceCalculator.evaluate(
               metric: metric,
               now: context.now,
               schedule: context.paceSchedule,
               calendar: context.calendar
           ),
           let summary = QuotaPaceFormatter.summaryFragment(for: pace, chinese: context.chinese)
        {
            if pace.usesWorkSchedule {
                usesWorkSchedule = true
            }
            pieces.append("· \(summary)")
        }
        if let resetText = SharedDateFormatter.resetsLabel(
            for: metric.resetsAt,
            style: context.resetTimeDisplayStyle,
            now: context.now,
            detailed: true,
            capitalized: false,
            calendar: context.calendar,
            locale: context.locale,
            chinese: context.chinese
        ) {
            pieces.append("· \(resetText)")
        }
        return (pieces.joined(separator: " "), usesWorkSchedule)
    }

    struct TimeFooterMetrics: Equatable {
        struct Stat: Equatable {
            let label: String
            let value: String
        }

        let leading: Stat
        let trailing: Stat?
        let secondaryHint: String
        let secondaryTrailing: String?
    }

    static func timeIdleFooterMetrics(
        period: PeriodSnapshot,
        snapshot: UsageSnapshot,
        shortDay: (String) -> String,
        chinese: Bool
    ) -> TimeFooterMetrics {
        let hint = L("Hover or select model for cache/in/out", chinese: chinese)
        if period.period == .day {
            if period.offset < 0 {
                let prevLabel = L("Prev day", chinese: chinese)
                if period.previousTokens > 0 {
                    let topTrailing = period.modelTotals.first.map {
                        TimeFooterMetrics.Stat(
                            label: L("Top model", chinese: chinese),
                            value: "\($0.model) (\(shareText($0.tokens, of: period.bucket.tokens)))"
                        )
                    }
                    return TimeFooterMetrics(
                        leading: .init(label: prevLabel, value: Fmt.tokens(period.previousTokens)),
                        trailing: topTrailing,
                        secondaryHint: hint,
                        secondaryTrailing: period.bucket.messages > 0
                            ? "\(countString(period.bucket.messages)) \(L("msgs", chinese: chinese))"
                            : nil
                    )
                }
                let leading: TimeFooterMetrics.Stat = period.modelTotals.first.map {
                    .init(
                        label: L("Top model", chinese: chinese),
                        value: "\($0.model) (\(shareText($0.tokens, of: period.bucket.tokens)))"
                    )
                } ?? .init(label: shortDay(period.startKey), value: Fmt.tokens(period.bucket.tokens))
                return TimeFooterMetrics(
                    leading: leading,
                    trailing: nil,
                    secondaryHint: hint,
                    secondaryTrailing: period.bucket.messages > 0
                        ? "\(countString(period.bucket.messages)) \(L("msgs", chinese: chinese))"
                        : nil
                )
            }

            let avg30d = snapshot.recent30DailyAverageTokens
            let peak30d = snapshot.recent30PeakDay
            let leading: TimeFooterMetrics.Stat
            let trailing: TimeFooterMetrics.Stat?

            if period.previousTokens > 0, avg30d > 0 {
                leading = .init(label: L("Yesterday", chinese: chinese), value: Fmt.tokens(period.previousTokens))
                trailing = .init(label: L("30D avg", chinese: chinese), value: Fmt.tokens(avg30d))
            } else if avg30d > 0 {
                leading = .init(label: L("30D avg", chinese: chinese), value: Fmt.tokens(avg30d))
                trailing = peak30d.map {
                    .init(
                        label: L("30D peak", chinese: chinese),
                        value: "\(Fmt.tokens($0.tokens)) (\(shortDay($0.date)))"
                    )
                }
            } else if period.previousTokens > 0 {
                leading = .init(label: L("Yesterday", chinese: chinese), value: Fmt.tokens(period.previousTokens))
                trailing = nil
            } else if let top = period.modelTotals.first {
                leading = .init(
                    label: L("Top model", chinese: chinese),
                    value: "\(top.model) (\(shareText(top.tokens, of: period.bucket.tokens)))"
                )
                trailing = nil
            } else {
                leading = .init(label: L("Today", chinese: chinese), value: Fmt.tokens(period.bucket.tokens))
                trailing = nil
            }
            return TimeFooterMetrics(
                leading: leading,
                trailing: trailing,
                secondaryHint: hint,
                secondaryTrailing: nil
            )
        }

        let leading = TimeFooterMetrics.Stat(
            label: L("Daily avg", chinese: chinese),
            value: Fmt.tokens(period.dailyAverageTokens)
        )
        let trailing = period.peakDay.map {
            TimeFooterMetrics.Stat(
                label: L("Peak", chinese: chinese),
                value: "\(Fmt.tokens($0.tokens)) (\(shortDay($0.date)))"
            )
        }
        let secondaryTrailing = period.bucket.messages > 0
            ? "\(countString(period.bucket.messages)) \(L("msgs", chinese: chinese))"
            : nil
        return TimeFooterMetrics(
            leading: leading,
            trailing: trailing,
            secondaryHint: hint,
            secondaryTrailing: secondaryTrailing
        )
    }

    private static let enShortMonths = ["Jan", "Feb", "Mar", "Apr", "May", "Jun",
                                        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    static func formattedMonthLabel(year: Int, month: Int, chinese: Bool) -> String {
        if chinese {
            return "\(year)年\(month)月"
        }
        let mName = (1 ... 12).contains(month) ? enShortMonths[month - 1] : "\(month)"
        return "\(mName) \(year)"
    }

    static func formatDayKey(_ key: String, includeYear: Bool = false) -> String {
        Fmt.shortDay(key, includeYear: includeYear)
    }

    static func formatPeriodRangeLabel(
        _ period: PeriodSnapshot,
        referenceDate: Date,
        calendar: Calendar,
        chinese: Bool
    ) -> String {
        let currentYear = calendar.component(.year, from: referenceDate)
        let targetYear = calendar.component(.year, from: period.calendarStartDate)
        let targetMonth = calendar.component(.month, from: period.calendarStartDate)

        switch period.period {
        case .day:
            return formatDayKey(period.endKey, includeYear: targetYear != currentYear)
        case .week:
            if period.startKey == period.endKey {
                return formatDayKey(period.startKey, includeYear: targetYear != currentYear)
            }
            let endYear = calendar.component(.year, from: period.calendarEndDate)
            let startText = formatDayKey(period.startKey, includeYear: targetYear != currentYear)
            let endText = formatDayKey(period.endKey, includeYear: endYear != currentYear && endYear != targetYear)
            return "\(startText) – \(endText)"
        case .month:
            if period.offset < 0 {
                return formattedMonthLabel(year: targetYear, month: targetMonth, chinese: chinese)
            }
            if period.startKey == period.endKey {
                return formatDayKey(period.startKey, includeYear: false)
            }
            return "\(formatDayKey(period.startKey, includeYear: false)) – \(formatDayKey(period.endKey, includeYear: false))"
        case .year:
            if period.offset < 0 {
                return chinese ? "\(targetYear)年" : "\(targetYear)"
            }
            if period.startKey == period.endKey {
                return formatDayKey(period.startKey, includeYear: false)
            }
            return "\(formatDayKey(period.startKey, includeYear: false)) – \(formatDayKey(period.endKey, includeYear: false))"
        }
    }

    static func formatTokenBreakdownTooltip(
        total: Int,
        input: Int,
        output: Int,
        cacheRead: Int,
        cacheWrite: Int,
        reasoning: Int,
        chinese: Bool
    ) -> String {
        guard total > 0 else {
            return "\(Fmt.tokens(0)) \(L("tok", chinese: chinese))"
        }
        var lines = ["\(Fmt.tokens(total)) \(L("tok", chinese: chinese))"]
        var primaryParts = [
            "\(L("cache", chinese: chinese)) \(Fmt.tokens(cacheRead)) (\(shareText(cacheRead, of: total)))",
            "\(L("in", chinese: chinese)) \(Fmt.tokens(input)) (\(shareText(input, of: total)))"
        ]
        if reasoning > 0 {
            primaryParts
                .append(
                    "\(L("reason (legend)", chinese: chinese)) \(Fmt.tokens(reasoning)) (\(shareText(reasoning, of: total)))"
                )
        }
        primaryParts.append("\(L("out", chinese: chinese)) \(Fmt.tokens(output)) (\(shareText(output, of: total)))")
        lines.append(primaryParts.joined(separator: " · "))
        if cacheWrite > 0 {
            lines
                .append(
                    "\(L("cacheW (legend)", chinese: chinese)) \(Fmt.tokens(cacheWrite)) (\(shareText(cacheWrite, of: total)))"
                )
        }
        return lines.joined(separator: "\n")
    }

    static func periodDeltaPrefix(_ period: PeriodSnapshot, chinese: Bool = prefersChinese) -> String {
        let isCurrent = period.offset == 0
        switch period.period {
        case .day: return isCurrent ? L("vs yest", chinese: chinese) : L("vs prev day", chinese: chinese)
        case .week: return isCurrent ? L("vs last wk", chinese: chinese) : L("vs prev wk", chinese: chinese)
        case .month: return isCurrent ? L("vs last mo", chinese: chinese) : L("vs prev mo", chinese: chinese)
        case .year: return isCurrent ? L("vs last yr", chinese: chinese) : L("vs prev yr", chinese: chinese)
        }
    }

    static func formatPeriodDeltaTooltip(
        prefix: String,
        range: String,
        previousTokens: Int,
        currentTokens: Int,
        deltaText: String,
        chinese: Bool
    ) -> String {
        let transition = "\(Fmt.tokens(previousTokens)) → \(Fmt.tokens(currentTokens))"
        if chinese {
            return "\(prefix)（\(range)）：\(transition)（\(deltaText)）"
        }
        return "\(prefix) (\(range)): \(transition) (\(deltaText))"
    }
}

// MARK: - Card 1: By Model (Isolated Hover State)

struct TreemapUnpinButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 2.5) {
                Text(L("Unpin"))
                    .font(ZType.microMedium)
                Image(systemName: "xmark")
                    .font(.system(size: 7.5, weight: .bold))
            }
            .foregroundStyle(.secondary)
        }
        .buttonStyle(HoverPillButtonStyle(
            horizontalPadding: 5,
            verticalPadding: 1.5,
            cornerRadius: 4,
            baseOpacity: 0.09
        ))
        .fixedSize()
        .accessibilityLabel(L("Unpin"))
    }
}

// MARK: - Bottom Dock Bar (Isolated Hover State)

struct BottomDockBarView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var liveActivityStore: LiveActivityStore
    @EnvironmentObject var usageStore: UsageStore
    @EnvironmentObject var subscriptionStore: SubscriptionStore
    @EnvironmentObject var quotaStore: QuotaStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let activePeriod: PeriodSnapshot
    var periodSummary: PeriodSubscriptionSummary?
    let selectedPeriod: TimePeriod
    let periodOffset: Int
    let selectedModelAgent: String?
    let overrideLiveAgents: [LiveAgent]?
    let onFocusAgentFromLive: (String, (TimePeriod, Int)) -> Void
    let onScrollToSubscriptions: () -> Void

    var body: some View {
        let live = overrideLiveAgents ?? store.liveAgents
        let snapshot = store.snapshot
        let summary = periodSummary ?? store.periodSubscriptionSummary(for: activePeriod)
        let costSummary = summary.dockSummary
        let todayActiveAgents = snapshot?.agents.filter { $0.isActiveToday && store.isAgentInstalled($0.id) } ?? []
        let maxIcons = costSummary.amount.count > 9 ? 3 : 4

        HStack(alignment: .center, spacing: 6) {
            if live.isEmpty {
                BottomDockIdleTrayView(
                    idleTooltip: idleLiveTooltip(snapshot: snapshot, activeAgents: todayActiveAgents),
                    onOpenSessionExplorer: { store.openSessionExplorer() }
                )
            } else {
                BottomDockLiveTrayView(
                    live: live,
                    snapshot: snapshot,
                    activePeriod: activePeriod,
                    selectedPeriod: selectedPeriod,
                    periodOffset: periodOffset,
                    selectedModelAgent: selectedModelAgent,
                    maxIcons: maxIcons,
                    isPopoverOpen: store.isPopoverOpen,
                    onFocusAgentFromLive: onFocusAgentFromLive,
                    onOpenSessionExplorer: { store.openSessionExplorer() }
                )
            }

            Spacer(minLength: 4)

            DockPeriodCostButton(
                summary: costSummary,
                tooltip: summary.dockTooltip,
                currencyContext: store.currencyDisplayContext,
                onTap: onScrollToSubscriptions
            )
            .layoutPriority(1)

            KeepAwakeDockButton()

            if let snapshot {
                exportMenu(snapshot, activePeriod: activePeriod)
            }
            Button {
                store.openSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: ZMetrics.dockIconFontSize, weight: .medium))
            }
            .buttonStyle(ChromeIconButtonStyle())
            .help(Self.settingsTooltip())
            .accessibilityLabel(L("Settings"))
        }
        .padding(.horizontal, ZMetrics.contentPadding)
        .padding(.vertical, 6.5)
        .background {
            ZStack {
                PopoverShortcutTrigger("r", isDisabled: store.isRecordingGlobalHotkey) {
                    guard !KeyboardShortcutGuard.isTextInputActive() else { return }
                    store.refresh(force: true)
                }
                PopoverShortcutTrigger(",", isDisabled: store.isRecordingGlobalHotkey) {
                    guard !KeyboardShortcutGuard.isTextInputActive() else { return }
                    store.openSettings()
                }
            }
        }
    }

    private func idleLiveTooltip(snapshot: UsageSnapshot?, activeAgents: [AgentUsage]) -> String {
        var lines: [String] = [L("All agents idle")]
        if let lastRefresh = store.lastRefresh {
            lines.append("\(L("Last refreshed")) \(SharedDateFormatter.timeOfDay(for: lastRefresh))")
        }
        if !activeAgents.isEmpty {
            let names = activeAgents.prefix(6)
                .map { "\(AgentStyle.displayName(for: $0.id)) \(Fmt.tokens($0.today.tokens))" }
            lines.append(names.joined(separator: " · "))
        } else if let snapshot, snapshot.today.tokens > 0 {
            lines.append("\(L("today")) \(Fmt.tokens(snapshot.today.tokens))")
        } else {
            lines.append(L("No usage today"))
        }
        return lines.joined(separator: "\n")
    }

    nonisolated static func settingsTooltip(chinese: Bool = prefersChinese) -> String {
        ZChromeInteraction.shortcutTooltip(L("Settings", chinese: chinese), shortcut: "⌘,")
    }

    struct ExportMenuAvailability: Equatable {
        let showMonthlyImage: Bool
        let showYearlyImage: Bool
        let showHTMLReport: Bool
        let showWeeklyHTML: Bool
        let showMonthlyHTML: Bool
        let showCSVDetail: Bool
        let showMonthlyCSV: Bool
        let showYearlyCSV: Bool
        let showJSONData: Bool
        let showMonthlyJSON: Bool
        let showYearlyJSON: Bool
        let showCopyImage: Bool
        let showSubscriptionLedger: Bool
        let isDisabled: Bool
    }

    static func exportMenuAvailability(
        weeksCount: Int = 0,
        monthsCount: Int,
        yearsCount: Int,
        hasSubscriptions: Bool,
        isExporting: Bool
    ) -> ExportMenuAvailability {
        let hasWeeks = weeksCount > 0
        let hasMonths = monthsCount > 0
        let hasYears = yearsCount > 0
        let hasHTML = hasWeeks || hasMonths
        let hasUsageHistory = hasMonths || hasYears
        let hasAnyExportableData = hasUsageHistory || hasWeeks || hasSubscriptions
        return ExportMenuAvailability(
            showMonthlyImage: hasMonths,
            showYearlyImage: hasYears,
            showHTMLReport: hasHTML,
            showWeeklyHTML: hasWeeks,
            showMonthlyHTML: hasMonths,
            showCSVDetail: hasUsageHistory,
            showMonthlyCSV: hasMonths,
            showYearlyCSV: hasYears,
            showJSONData: hasUsageHistory,
            showMonthlyJSON: hasMonths,
            showYearlyJSON: hasYears,
            showCopyImage: hasUsageHistory || hasSubscriptions,
            showSubscriptionLedger: hasSubscriptions,
            isDisabled: !hasAnyExportableData || isExporting
        )
    }

    private func exportMenu(_ snapshot: UsageSnapshot, activePeriod: PeriodSnapshot) -> some View {
        let activeYear = snapshot.calendar.component(.year, from: activePeriod.calendarStartDate)
        let availability = Self.exportMenuAvailability(
            weeksCount: snapshot.weeks.count,
            monthsCount: snapshot.months.count,
            yearsCount: snapshot.years.count,
            hasSubscriptions: !store.subscriptions.isEmpty,
            isExporting: store.isExporting
        )
        return ChromeIconMenuContainer { isHovering in
            if store.isExporting {
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: ZMetrics.iconButtonSize, height: ZMetrics.iconButtonSize)
                    .help(L("Export reports"))
                    .accessibilityLabel(L("Export reports"))
            } else {
                Menu {
                    exportHTMLMenuSection(snapshot, availability: availability)
                    exportImageMenuSections(snapshot, availability: availability)
                    exportCopyImageSection(snapshot, activeYear: activeYear, availability: availability)
                    exportDataMenuSections(snapshot, availability: availability)
                    exportLedgerMenuSection(snapshot, activeYear: activeYear, availability: availability)
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: ZMetrics.dockIconFontSize, weight: .medium))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .controlSize(.small)
                .tint(isHovering ? .primary : .secondary)
                .foregroundStyle(isHovering ? .primary : .secondary)
                .frame(width: ZMetrics.iconButtonSize, height: ZMetrics.iconButtonSize)
                .help(L("Export reports"))
                .accessibilityLabel(L("Export reports"))
                .disabled(availability.isDisabled)
            }
        }
        .disabled(availability.isDisabled && !store.isExporting)
    }
}

private extension BottomDockBarView {
    @ViewBuilder
    func exportImageMenuSections(
        _ snapshot: UsageSnapshot,
        availability: ExportMenuAvailability
    ) -> some View {
        if availability.showMonthlyImage {
            Section(L("Monthly image")) {
                ForEach(Array(snapshot.months.prefix(12))) { month in
                    Button(month.title) {
                        let subscriptions = store.subscriptions
                        let currencyContext = store.currencyDisplayContext
                        runSaveImageTask {
                            await ReportExporter.saveImage(
                                month,
                                subscriptions: subscriptions,
                                currencyContext: currencyContext,
                                onExportStateChange: $0
                            )
                        }
                    }
                }
            }
        }
        if availability.showYearlyImage {
            Section(L("Yearly image")) {
                ForEach(Array(snapshot.years.prefix(5))) { year in
                    Button(year.title) {
                        let subscriptions = store.subscriptions
                        let currencyContext = store.currencyDisplayContext
                        runSaveImageTask {
                            await ReportExporter.saveImage(
                                year,
                                subscriptions: subscriptions,
                                currencyContext: currencyContext,
                                onExportStateChange: $0
                            )
                        }
                    }
                }
            }
        }
    }

    func runSaveImageTask(operation: @escaping @MainActor (@escaping (Bool) -> Void) async -> URL?) {
        guard !store.isExporting else { return }
        Task {
            if let url = await operation({ store.setExporting($0) }) {
                store.notifyExported(url: url)
            }
        }
    }

    func runCopyImageTask(label: String, operation: @escaping @MainActor () async -> Bool) {
        guard !store.isExporting else { return }
        Task {
            store.beginExport()
            defer { store.endExport() }
            if await operation() {
                store.notifyCopiedImage(label: label)
            }
        }
    }

    @ViewBuilder
    func exportCopyImageSection(
        _ snapshot: UsageSnapshot,
        activeYear: Int,
        availability: ExportMenuAvailability
    ) -> some View {
        if availability.showCopyImage {
            let currencyContext = store.currencyDisplayContext
            Section(L("Copy image")) {
                if availability.showMonthlyImage {
                    Menu(L("Monthly image")) {
                        ForEach(Array(snapshot.months.prefix(12))) { month in
                            Button(month.title) {
                                let subs = store.subscriptions
                                runCopyImageTask(label: month.title) {
                                    await ReportExporter.copyImage(
                                        month, subscriptions: subs, currencyContext: currencyContext
                                    )
                                }
                            }
                        }
                    }
                }
                if availability.showYearlyImage {
                    Menu(L("Yearly image")) {
                        ForEach(Array(snapshot.years.prefix(5))) { year in
                            Button(year.title) {
                                let subs = store.subscriptions
                                runCopyImageTask(label: year.title) {
                                    await ReportExporter.copyImage(
                                        year, subscriptions: subs, currencyContext: currencyContext
                                    )
                                }
                            }
                        }
                    }
                }
                if availability.showSubscriptionLedger {
                    let ledgerLabel = prefersChinese
                        ? "\(activeYear)年 " + L("Subscription ledger")
                        : "\(activeYear) " + L("Subscription ledger")
                    Button(ledgerLabel) {
                        let subs = store.subscriptions
                        let cal = snapshot.calendar
                        runCopyImageTask(label: ledgerLabel) {
                            await SubscriptionLedgerExporter.copyImage(
                                year: activeYear, subscriptions: subs, calendar: cal, currencyContext: currencyContext
                            )
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    func exportDataMenuSections(
        _ snapshot: UsageSnapshot,
        availability: ExportMenuAvailability
    ) -> some View {
        if availability.showCSVDetail {
            Section(L("CSV detail")) {
                if availability.showMonthlyCSV {
                    Button(L("All months")) {
                        if let url = ReportExporter.saveCSV(snapshot.months, subscriptions: store.subscriptions) {
                            store.notifyExported(url: url)
                        }
                    }
                }
                if availability.showYearlyCSV {
                    Button(L("All years")) {
                        if let url = ReportExporter.saveYearCSV(snapshot.years, subscriptions: store.subscriptions) {
                            store.notifyExported(url: url)
                        }
                    }
                }
            }
        }
        if availability.showJSONData {
            Section(L("JSON data")) {
                if availability.showMonthlyJSON {
                    Button(L("All months")) {
                        if let url = ReportExporter.saveJSON(snapshot.months, subscriptions: store.subscriptions) {
                            store.notifyExported(url: url)
                        }
                    }
                }
                if availability.showYearlyJSON {
                    Button(L("All years")) {
                        if let url = ReportExporter.saveYearJSON(snapshot.years, subscriptions: store.subscriptions) {
                            store.notifyExported(url: url)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    func exportLedgerMenuSection(
        _ snapshot: UsageSnapshot,
        activeYear: Int,
        availability: ExportMenuAvailability
    ) -> some View {
        if availability.showSubscriptionLedger {
            Section(L("Subscription ledger")) {
                let imageTitle = prefersChinese
                    ? "\(activeYear)年 " + L("Cost heatmap image (PNG)")
                    : "\(activeYear) " + L("Cost heatmap image (PNG)")
                Button(imageTitle) {
                    let subscriptions = store.subscriptions
                    let calendar = snapshot.calendar
                    let currencyContext = store.currencyDisplayContext
                    runSaveImageTask {
                        await SubscriptionLedgerExporter.saveImage(
                            year: activeYear, subscriptions: subscriptions, calendar: calendar,
                            currencyContext: currencyContext, onExportStateChange: $0
                        )
                    }
                }
                Button(L("Cost table (CSV)")) {
                    if let url = SubscriptionLedgerExporter.saveCSV(
                        year: nil,
                        subscriptions: store.subscriptions,
                        calendar: snapshot.calendar
                    ) {
                        store.notifyExported(url: url)
                    }
                }
            }
        }
    }
}

private struct BottomDockLiveTrayView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let live: [LiveAgent]
    let snapshot: UsageSnapshot?
    let activePeriod: PeriodSnapshot
    let selectedPeriod: TimePeriod
    let periodOffset: Int
    let selectedModelAgent: String?
    let maxIcons: Int
    let isPopoverOpen: Bool
    let onFocusAgentFromLive: (String, (TimePeriod, Int)) -> Void
    let onOpenSessionExplorer: () -> Void

    @State private var hoveredDockAgent: LiveAgent?

    var body: some View {
        let shownLive = Array(live.prefix(maxIcons))
        let overflowLive = Array(live.dropFirst(maxIcons))
        let activeHoverAgent = hoveredDockAgent.flatMap { hovered in
            live.first(where: { $0.id == hovered.id })
        }
        let trayFill = Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045)
        let trayBorder = Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07)
        let summaryTooltip = liveSummaryTooltip(live)

        HStack(alignment: .center, spacing: 4.5) {
            SessionExplorerDockButton(
                isActive: true,
                isAnimating: isPopoverOpen,
                reduceMotion: reduceMotion,
                tooltip: "\(L("Open Session Explorer"))\n\(summaryTooltip)",
                accessibilityHintText: summaryTooltip,
                action: onOpenSessionExplorer
            )

            Rectangle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.11))
                .frame(width: 0.5, height: 11)

            HStack(alignment: .center, spacing: 4) {
                ForEach(shownLive) { agent in
                    let target = snapshot.flatMap {
                        resolveAgentTarget(for: agent.id, snapshot: $0, activePeriod: activePeriod)
                    }
                    DockAgentLogoButton(
                        clientID: agent.id,
                        isSelected: selectedModelAgent == agent.id,
                        isClickable: target != nil,
                        tooltip: liveTooltip(
                            agent,
                            todayTotal: snapshot?.today.tokens ?? 0,
                            clickable: target != nil
                        ),
                        onTap: target.map { resolved in
                            { onFocusAgentFromLive(agent.id, resolved) }
                        },
                        onHoverChanged: { inside in
                            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                                if inside {
                                    hoveredDockAgent = agent
                                } else if hoveredDockAgent?.id == agent.id {
                                    hoveredDockAgent = nil
                                }
                            }
                        }
                    )
                }
            }

            if !overflowLive.isEmpty {
                dockOverflowMenu(
                    overflow: overflowLive,
                    snapshot: snapshot,
                    activePeriod: activePeriod
                )
            }
        }
        .padding(.leading, 3)
        .padding(.trailing, 3)
        .frame(height: 26)
        .background(trayFill, in: Capsule())
        .overlay { Capsule().strokeBorder(trayBorder, lineWidth: 0.5) }
        .overlay(alignment: .topLeading) {
            if let hovered = activeHoverAgent {
                dockHoverCallout(for: hovered)
                    .offset(y: -30)
                    .allowsHitTesting(false)
                    .transition(
                        ZMotion.shouldReduce(reduceMotion)
                            ? .identity
                            : .opacity.combined(with: .offset(y: 3))
                    )
            }
        }
    }

    private func dockOverflowMenu(
        overflow: [LiveAgent],
        snapshot: UsageSnapshot?,
        activePeriod: PeriodSnapshot
    ) -> some View {
        let overflowSelected = selectedModelAgent.map { id in overflow.contains(where: { $0.id == id }) } ?? false
        return Menu {
            ForEach(overflow) { agent in
                let target = snapshot.flatMap {
                    resolveAgentTarget(for: agent.id, snapshot: $0, activePeriod: activePeriod)
                }
                let name = AgentStyle.displayName(for: agent.id)
                let label = agent.today.tokens > 0 ? "\(name) · \(Fmt.tokens(agent.today.tokens))" : name
                Button {
                    if let target { onFocusAgentFromLive(agent.id, target) }
                } label: {
                    if selectedModelAgent == agent.id {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Text(label)
                    }
                }
                .disabled(target == nil)
            }
        } label: {
            HStack(spacing: 2) {
                Text("+\(overflow.count)").font(ZType.microMedium.monospacedDigit())
                Image(systemName: "chevron.down").font(.system(size: 6.5, weight: .bold)).opacity(0.75)
            }
            .foregroundStyle(overflowSelected ? Color.white : Color.secondary)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .background(
                overflowSelected
                    ? Color.accentColor.opacity(0.92)
                    : Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.065),
                in: Capsule()
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(overflow.map { AgentStyle.displayName(for: $0.id) }.joined(separator: " · "))
    }

    private func liveSummaryTooltip(_ live: [LiveAgent]) -> String {
        let activeText = prefersChinese ? "\(live.count) 个活跃" : "\(live.count) \(L("active"))"
        let hourTokens = live.compactMap(\.hour?.tokens).reduce(0, +)
        if hourTokens > 0 {
            return "\(L("WORKING NOW")) · \(activeText) · \(L("this hour")) \(Fmt.tokens(hourTokens))"
        }
        return "\(L("WORKING NOW")) · \(activeText)"
    }

    private func resolveAgentTarget(
        for agentID: String,
        snapshot: UsageSnapshot,
        activePeriod: PeriodSnapshot
    ) -> (TimePeriod, Int)? {
        if activePeriod.modelsByAgent[agentID] != nil {
            return (selectedPeriod, periodOffset)
        }
        for period in TimePeriod.allCases where snapshot.period(period, offset: 0).modelsByAgent[agentID] != nil {
            return (period, 0)
        }
        return nil
    }

    private func dockHoverCallout(for hovered: LiveAgent) -> some View {
        let fill: Color = colorScheme == .dark
            ? Color(nsColor: .windowBackgroundColor).opacity(0.96)
            : Color.white.opacity(0.97)
        let border = Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.12)

        return HStack(alignment: .center, spacing: 4) {
            Text(AgentStyle.displayName(for: hovered.id))
                .font(ZType.microSemibold)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            if hovered.today.tokens > 0 {
                Text("· \(Fmt.tokens(hovered.today.tokens))")
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(fill, in: Capsule())
        .overlay { Capsule().strokeBorder(border, lineWidth: 0.6) }
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.14), radius: 6, y: 2)
        .fixedSize()
    }

    private func liveTooltip(_ live: LiveAgent, todayTotal: Int, clickable: Bool) -> String {
        DashboardView.liveTooltip(live, todayTotal: todayTotal, clickable: clickable, chinese: prefersChinese)
    }
}

// MARK: - Shared Card Helper Views

struct TokenBreakdownStripView: View {
    let total: Int
    let input: Int
    let output: Int
    let cacheRead: Int
    var reasoning: Int = 0
    let other: Int

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let cacheShare = total > 0 ? DashboardView.shareText(cacheRead, of: total) : nil
        let inShare = total > 0 ? DashboardView.shareText(input, of: total) : nil
        let reasonShare = (total > 0 && reasoning > 0) ? DashboardView.shareText(reasoning, of: total) : nil
        let outShare = total > 0 ? DashboardView.shareText(output, of: total) : nil
        let otherShare = (total > 0 && other > 0) ? DashboardView.shareText(other, of: total) : nil
        let otherColor = Color.secondary.opacity(colorScheme == .dark ? 0.55 : 0.45)

        let allKinds: [(id: String, color: Color, label: String, value: String, share: String?)] = {
            var list: [(id: String, color: Color, label: String, value: String, share: String?)] = [
                ("cache", ModelColor.cacheRead, L("cache"), Fmt.tokens(cacheRead), cacheShare),
                ("in", ModelColor.input, L("in"), Fmt.tokens(input), inShare)
            ]
            if reasoning > 0 {
                list.append(("reason", ModelColor.reasoning, L("reason (legend)"), Fmt.tokens(reasoning), reasonShare))
            }
            list.append(("out", ModelColor.output, L("out"), Fmt.tokens(output), outShare))
            if other > 0 {
                list.append(("other", otherColor, L("other (legend)"), Fmt.tokens(other), otherShare))
            }
            return list
        }()

        let coreKinds: [(id: String, color: Color, label: String, value: String, share: String?)] = {
            var list: [(id: String, color: Color, label: String, value: String, share: String?)] = [
                ("cache", ModelColor.cacheRead, L("cache"), Fmt.tokens(cacheRead), cacheShare),
                ("in", ModelColor.input, L("in"), Fmt.tokens(input), inShare)
            ]
            if reasoning > 0 {
                list.append(("reason", ModelColor.reasoning, L("reason (legend)"), Fmt.tokens(reasoning), reasonShare))
            }
            list.append(("out", ModelColor.output, L("out"), Fmt.tokens(output), outShare))
            return list
        }()

        ViewThatFits(in: .horizontal) {
            tokenBreakdownRow(allKinds, showShare: true, spacing: allKinds.count > 3 ? 4 : 6)
            tokenBreakdownRow(allKinds, showShare: false, spacing: allKinds.count > 3 ? 4 : 6)
            if other > 0 {
                tokenBreakdownRow(coreKinds, showShare: true, spacing: coreKinds.count > 3 ? 4 : 6)
                tokenBreakdownRow(coreKinds, showShare: false, spacing: coreKinds.count > 3 ? 4 : 6)
            }
        }
    }

    private func tokenBreakdownRow(
        _ items: [(id: String, color: Color, label: String, value: String, share: String?)],
        showShare: Bool,
        spacing: CGFloat
    ) -> some View {
        HStack(alignment: .center, spacing: spacing) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    Spacer(minLength: 3)
                }
                compactTokenKind(item.color, item.label, item.value, share: showShare ? item.share : nil)
            }
        }
    }

    private func compactTokenKind(_ color: Color, _ label: String, _ value: String, share: String? = nil) -> some View {
        HStack(alignment: .center, spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 5.5, height: 5.5)
            Text(label)
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(ZType.captionSemibold.monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
            if let share {
                Text(share)
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(Color.secondary.opacity(0.88))
                    .lineLimit(1)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct EmptyPeriodWellView: View {
    let icon: String
    let title: String
    var subtitle: String?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        MetricWell(horizontalPadding: 11, verticalPadding: 12, cornerRadius: 9) {
            HStack(alignment: .center, spacing: 9) {
                ZStack {
                    Circle()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06))
                        .frame(width: 24, height: 24)
                    Image(systemName: icon)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(ZType.rowTitle)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(ZType.micro.monospacedDigit())
                            .foregroundStyle(Color.secondary.opacity(0.75))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

private struct DockAgentLogoButton: View {
    let clientID: String
    let isSelected: Bool
    let isClickable: Bool
    let tooltip: String
    let onTap: (() -> Void)?
    let onHoverChanged: (Bool) -> Void

    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let ringColor = Color.primary.opacity(colorScheme == .dark ? 0.22 : 0.14)
        let hoverRing = Color.primary.opacity(colorScheme == .dark ? 0.42 : 0.26)
        let disabledBorder = Color.primary.opacity(
            colorScheme == .dark
                ? (hovering ? 0.34 : 0.22)
                : (hovering ? 0.28 : 0.18)
        )
        let shouldScale = hovering && isClickable && !ZMotion.shouldReduce(reduceMotion)
        let badge = ZStack {
            AgentIconView(clientID: clientID, size: 18, ringColor: isClickable ? ringColor : nil)
                .opacity(isClickable ? 1.0 : 0.45)
                .shadow(
                    color: isClickable ? .black.opacity(colorScheme == .dark ? 0.28 : 0.10) : .clear,
                    radius: 1.2,
                    y: 0.5
                )

            if !isClickable {
                Circle()
                    .strokeBorder(
                        disabledBorder,
                        style: StrokeStyle(lineWidth: 1.0, dash: [2.5, 2.0])
                    )
                    .frame(width: 20, height: 20)
            } else if isSelected {
                Circle()
                    .strokeBorder(Color.accentColor, lineWidth: 1.4)
                    .frame(width: 20, height: 20)
            } else if hovering {
                Circle()
                    .strokeBorder(hoverRing, lineWidth: 1.1)
                    .frame(width: 20, height: 20)
            }
        }
        .frame(width: 20, height: 20)
        .scaleEffect(shouldScale ? 1.09 : 1.0)
        .contentShape(Circle())
        .onHover { inside in
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                hovering = inside
            }
            onHoverChanged(inside)
        }

        Group {
            if let onTap, isClickable {
                Button(action: onTap) {
                    badge
                }
                .buttonStyle(.plain)
            } else {
                badge
            }
        }
        .help(tooltip)
        .accessibilityLabel(AgentStyle.displayName(for: clientID))
    }
}

private struct DockPeriodCostButton: View {
    let summary: DashboardView.DockPeriodCostSummary
    let tooltip: String
    var currencyContext: CurrencyDisplayContext = .usdFallback
    let onTap: () -> Void

    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.statusColorPreferences) private var statusColorPreferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let fill = Color.primary.opacity(
            colorScheme == .dark
                ? (hovering ? 0.11 : 0.065)
                : (hovering ? 0.08 : 0.045)
        )
        let border = Color.primary.opacity(
            colorScheme == .dark
                ? (hovering ? 0.16 : 0.10)
                : (hovering ? 0.12 : 0.07)
        )
        return Button(action: onTap) {
            Group {
                if summary.isEstimatedAPI {
                    ViewThatFits(in: .horizontal) {
                        taggedAmountRow(tag: "\(summary.tag) API")
                        taggedAmountRow(tag: "API", spacing: 3)
                        scaledAmountText
                    }
                } else if !summary.isZero, summary.estimatedCostUSD >= 0.005 {
                    let compactAPI = Fmt.currencyCompact(
                        summary.estimatedCostUSD,
                        currency: currencyContext.currency,
                        exchangeRates: currencyContext.exchangeRates
                    )
                    ViewThatFits(in: .horizontal) {
                        taggedAmountRow(
                            tag: summary.tag,
                            suffix: "· API \(compactAPI)"
                        )
                        taggedAmountRow(tag: summary.tag)
                        scaledAmountText
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        taggedAmountRow(tag: summary.tag)
                        scaledAmountText
                    }
                }
            }
            .padding(.horizontal, 7.5)
            .frame(height: 22)
            .background(fill, in: Capsule())
            .overlay { Capsule().strokeBorder(border, lineWidth: 0.5) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                hovering = inside
            }
        }
        .help(tooltip)
        .accessibilityLabel(
            summary.isEstimatedAPI
                ? "\(L("Est. API Value")) \(summary.tag) \(summary.amount)"
                : "\(L("Total cost")) \(summary.tag) \(summary.amount)"
        )
    }

    private var amountColor: Color {
        summary.isZero
            ? .secondary
            : (
                summary.isNetIncome
                    ? ZColor.positive(
                        for: colorScheme,
                        contrast: colorSchemeContrast,
                        preferences: statusColorPreferences
                    )
                    : .primary.opacity(0.9)
            )
    }

    private func tagText(_ text: String, monospacedDigit: Bool = false) -> some View {
        Text(text)
            .font(monospacedDigit ? ZType.micro.monospacedDigit() : ZType.micro)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
    }

    private var baseAmountText: some View {
        Text(summary.amount)
            .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundStyle(amountColor)
            .lineLimit(1)
    }

    private var fixedAmountText: some View {
        baseAmountText
            .fixedSize()
    }

    private var scaledAmountText: some View {
        baseAmountText
            .minimumScaleFactor(0.8)
            .allowsTightening(true)
    }

    private func taggedAmountRow(
        tag: String,
        spacing: CGFloat = 3.5,
        suffix: String? = nil
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: spacing) {
            tagText(tag)
            fixedAmountText
            if let suffix {
                tagText(suffix, monospacedDigit: true)
            }
        }
    }
}

struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct HeaderHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct FooterHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

extension DashboardView {
    private func toggleQuotaDetails(for accountKey: String) {
        withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
            if state.expandedQuotaDetailsProviders.contains(accountKey) {
                state.expandedQuotaDetailsProviders.remove(accountKey)
            } else {
                state.expandedQuotaDetailsProviders.insert(accountKey)
            }
        }
    }

    private func extraQuotaSectionTitle(for quota: ProviderQuota) -> String {
        if quota.spendOverage != nil {
            return L("Models & Extra Usage")
        }
        if quota.creditBalance != nil {
            return L("Additional Limits & Credits")
        }
        if quota.modelQuotas != nil {
            return L("Model Limits")
        }
        return L("Additional Quotas")
    }

    private func windowQuotaHeaderView(
        providerTitle: String,
        providerKey: String,
        isExpanded: Bool,
        hasBurndownWindow: Bool,
        dominantTier: QuotaPaceTier?
    ) -> some View {
        let isLocalIDE = store.isLocalIDEProvider(providerKey)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 6) {
                quotaProviderHeaderButton(
                    provider: providerTitle,
                    providerKey: providerKey,
                    isExpanded: isExpanded,
                    hasBurndownWindow: hasBurndownWindow
                )
                .fixedSize()
                if isLocalIDE {
                    localIDEQuotaBadge
                        .fixedSize()
                }
                Spacer(minLength: 6)
                if let dominantTier {
                    quotaPaceBadge(dominantTier)
                        .fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 6) {
                    quotaProviderHeaderButton(
                        provider: providerTitle,
                        providerKey: providerKey,
                        isExpanded: isExpanded,
                        hasBurndownWindow: hasBurndownWindow
                    )
                    if isLocalIDE {
                        localIDEQuotaBadge
                    }
                }
                if let dominantTier {
                    quotaPaceBadge(dominantTier)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var localIDEQuotaBadge: some View {
        let positive = ZColor.positive(for: colorScheme)
        return Text(L("Local IDE"))
            .font(ZType.microMedium)
            .foregroundStyle(positive)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1)
            .background(positive.opacity(colorScheme == .dark ? 0.16 : 0.12), in: Capsule())
    }

    private func extraQuotaDisclosureSection(
        quota: ProviderQuota,
        extraItems: [QuotaRowMetricItem],
        orientation: StatusBarQuotaOrientation,
        isExpanded: Bool
    ) -> some View {
        let dividerColor = Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.07)
        let title = extraQuotaSectionTitle(for: quota)
        return VStack(alignment: .leading, spacing: 6) {
            Rectangle()
                .fill(dividerColor)
                .frame(height: 0.5)
                .padding(.top, 2)

            Button {
                toggleQuotaDetails(for: quota.accountKey)
            } label: {
                HStack(alignment: .center, spacing: 5) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 9, alignment: .center)
                    Text(title)
                        .font(ZType.microMedium)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if !isExpanded {
                        Text("+\(extraItems.count)")
                            .font(ZType.microSemibold.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? L("Hide extended quota details") : L("Show extended quota details"))

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(extraItems.enumerated()), id: \.offset) { _, item in
                        extraQuotaMetricRow(item, orientation: orientation)
                    }
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    @ViewBuilder
    private func extraQuotaMetricRow(
        _ item: QuotaRowMetricItem,
        orientation: StatusBarQuotaOrientation
    ) -> some View {
        if let pct = item.percent {
            let fillFraction: Double = if item.isSpendOverage {
                min(max((100 - pct) / 100, 0), 1)
            } else {
                QuotaOrientationFormatter.barFillFraction(fromRemaining: pct, orientation: orientation) ?? 0
            }
            let healthColor = item.isSpendOverage
                ? spendOverageColor(remainingPercent: pct)
                : quotaHealthColor(percent: pct, pace: nil)
            let valueText: String = if item.isSpendOverage {
                item.value
            } else {
                QuotaOrientationFormatter.labeledPercent(fromRemaining: pct, orientation: orientation) ?? item.value
            }
            let highlightValue = !item.isSpendOverage && pct < 45
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 6) {
                    Text(item.label)
                        .font(ZType.micro)
                        .foregroundStyle(Color.primary.opacity(0.84))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 6)
                    Text(valueText)
                        .font(
                            item.isSpendOverage
                                ? ZType.micro.monospaced()
                                : ZType.microMedium.monospacedDigit()
                        )
                        .foregroundStyle(highlightValue ? healthColor : Color.primary.opacity(0.88))
                        .lineLimit(1)
                        .fixedSize()
                }
                extraQuotaProgressBar(fillFraction: fillFraction, fillColor: healthColor)
            }
        } else {
            HStack(alignment: .center, spacing: 6) {
                Text(item.label)
                    .font(ZType.micro)
                    .foregroundStyle(Color.primary.opacity(0.84))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                Text(item.value)
                    .font(ZType.microSemibold.monospaced())
                    .foregroundStyle(Color.primary.opacity(0.92))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }

    private func spendOverageColor(remainingPercent: Double) -> Color {
        if remainingPercent < 15 {
            return ZColor.critical(
                for: colorScheme,
                contrast: colorSchemeContrast,
                preferences: statusColorPreferences
            )
        }
        return ZColor.warning(
            for: colorScheme,
            contrast: colorSchemeContrast,
            preferences: statusColorPreferences
        )
    }

    private func extraQuotaProgressBar(fillFraction: Double, fillColor: Color) -> some View {
        let clamped = min(max(fillFraction, 0), 1)
        let trackFill = Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08)
        return GeometryReader { geo in
            let width = max(0, geo.size.width)
            let fillWidth = clamped > 0 ? min(width, max(3, width * CGFloat(clamped))) : 0
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(trackFill)
                    .frame(height: 4.5)
                if fillWidth > 0 {
                    Capsule()
                        .fill(fillColor)
                        .frame(width: fillWidth, height: 4.5)
                }
            }
        }
        .frame(height: 5)
    }
}
