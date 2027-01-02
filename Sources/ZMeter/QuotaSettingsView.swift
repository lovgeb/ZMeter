import AppKit
import SwiftUI
import ZMeterCore

/// Tabbed settings content rendered inside the popover Settings view.
/// Organizes General, Menu Bar, Providers, and Advanced
/// while preserving live `Store` reactivity and existing layout helpers.
struct QuotaSettingsView: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.colorSchemeContrast) var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    var selectedTab: SettingsTab = .menuBar
    var highlightedSection: SettingsSectionAnchor?
    var searchQuery: String = ""
    var onSelectSearchResult: ((SettingsSearchResult) -> Void)?
    var onBodyEvaluation: (@MainActor () -> Void)?
    var onSearchEvaluation: (@MainActor () -> Void)?

    @State private var showAllMenuBarCandidates = false
    @State private var showAvailableTopBarProviders = false
    @State private var showHiddenProviders = false
    @State private var dropTargetMenuBarKey: String?
    @State private var dropTargetTodayCardKey: String?
    @State private var portablePreferencesExpandedOverride: Bool?

    static let maxInlineUnselectedMenuBarCandidates = 2

    private struct MenuBarCandidate: Identifiable {
        var id: String { key }
        let key: String
        let displayName: String
        let quota: ProviderQuota?
        let isSelected: Bool
    }

    private struct HiddenProviderItem: Identifiable {
        var id: String { key }
        let key: String
        let name: String
    }

    var body: some View {
        onBodyEvaluation?()
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 16) {
            if !trimmedQuery.isEmpty {
                DualStoreObserverView<SettingsStore, QuotaStore, _> {
                    QuotaSettingsSearchContentView(
                        input: SettingsSearchInputSnapshot(
                            trimmedQuery: trimmedQuery,
                            hasHiddenProviders: !store.quotaSettings.hiddenProviderKeys.isEmpty,
                            chinese: prefersChinese,
                            customProviders: store.quotaSettings.customProviders,
                            detectedQuotas: store.quotas
                        ),
                        customProviders: store.quotaSettings.customProviders,
                        detectedQuotas: store.quotas,
                        onSearchEvaluation: onSearchEvaluation,
                        onSelect: handleSearchResultSelection
                    )
                    .equatable()
                }
            } else {
                switch selectedTab {
                case .general:
                    DualStoreObserverView<SettingsStore, QuotaStore, _> {
                        generalTabContent
                    }
                case .menuBar:
                    StoreObserverView<QuotaStore, _> {
                        menuBarTabContent
                    }
                case .providers:
                    StoreObserverView<SettingsStore, _> {
                        providersTabContent
                    }
                case .advanced:
                    StoreObserverView<SettingsStore, _> {
                        advancedTabContent
                    }
                }
            }
        }
    }

    private func handleSearchResultSelection(_ result: SettingsSearchResult) {
        if let onSelectSearchResult {
            onSelectSearchResult(result)
        } else {
            if let providerKey = result.providerKey {
                store.settingsExpandedProviderKey = providerKey
            }
            store.selectedSettingsTab = result.tab
            store.pendingSettingsSectionAnchor = result.anchor
            store.clearSettingsSearch()
        }
    }

    private var generalTabContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsGroupCard(L("General").uppercased(), isHighlighted: highlightedSection == .general) {
                launchAtLoginSection()
                CardHairline()
                GlobalHotkeyRecorderRow(slot: .togglePopover)
                CardHairline()
                GlobalHotkeyRecorderRow(slot: .cycleProvider)
                CardHairline()
                languageSection()
                CardHairline()
                refreshCadenceSection()
                CardHairline()
                PreferredCurrencySettingsRow()
                CardHairline()
                providerStatusChecksSection()
                CardHairline()
                NetworkProxySettingsRow()
                CardHairline()
                hidePersonalInfoSection()
            }
            .id(SettingsSectionAnchor.general.id)
            PaceScheduleSettingsSection()
                .id(SettingsSectionAnchor.paceSchedule.id)
            SpendBudgetSettingsSection(isHighlighted: highlightedSection == .spendBudget)
                .id(SettingsSectionAnchor.spendBudget.id)
            KeepAwakeSettingsSection(isHighlighted: highlightedSection == .keepAwake)
                .id(SettingsSectionAnchor.keepAwake.id)
        }
    }

    private var providersTabContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            StoreObserverView<QuotaStore, _> {
                KeychainAccessSectionView()
            }
            .id(SettingsSectionAnchor.keychainAccess.id)
            providersAndKeysSection()
                .id(SettingsSectionAnchor.providersAndKeys.id)
            AccountProfilesSectionView()
                .id(SettingsSectionAnchor.accountProfiles.id)
            LocalRuntimesSettingsSection(isHighlighted: highlightedSection == .localRuntimes)
                .id(SettingsSectionAnchor.localRuntimes.id)
            StoreObserverView<QuotaStore, _> {
                let settings = store.quotaSettings
                let visibleUnavailable = store.unavailableQuotaProviders.filter { !settings.isProviderHidden($0) }
                diagnosticsFooterSection(visibleUnavailable: visibleUnavailable)
                    .padding(.horizontal, 4)
            }
            HStack(alignment: .center, spacing: 5) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(Color.secondary.opacity(0.75))
                Text(
                    store.isKeychainAccessDisabled
                        ? L(
                            "Keychain access is disabled. " +
                                "Credentials resolve from environment variables and local config."
                        )
                        : L("Keys are stored securely in macOS Keychain.")
                )
                .font(ZType.micro)
                .foregroundStyle(Color.secondary.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4)
        }
    }

    private var advancedTabContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            LocalAPISettingsSection(isHighlighted: highlightedSection == .localAPI)
                .id(SettingsSectionAnchor.localAPI.id)
            portablePreferencesSection()
                .id(SettingsSectionAnchor.portablePreferences.id)
            LocalExtensionsSectionView(isHighlighted: highlightedSection == .localExtensions)
                .id(SettingsSectionAnchor.localExtensions.id)
            CustomPricingSectionView(isHighlighted: highlightedSection == .customPricing)
                .id(SettingsSectionAnchor.customPricing.id)
        }
    }

    private var menuBarTabContent: some View {
        let detected = store.quotas
        let settings = store.quotaSettings
        let shownStatusBar = store.statusBarQuotas
        let shownStatusBarKeys = Set(shownStatusBar.map(\.accountKey))

        let detectedByKey = Dictionary(
            detected.map { ($0.accountKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let visibleDetected = detected.filter { !settings.isProviderHidden($0.accountKey) }
        let customizedSelectedKeys = settings.statusBarProviderKeys.filter { !settings.isProviderHidden($0) }
        let effectiveSelectedKeys: [String] = (settings.hasCustomized && !customizedSelectedKeys.isEmpty)
            ? customizedSelectedKeys
            : shownStatusBar.map(\.accountKey)

        let windowDetected = visibleDetected.filter(\.hasWindowQuota)
        let allDetectedWindowQuotas: [ProviderQuota] = {
            var seen = Set<String>()
            var result: [ProviderQuota] = []
            for quota in detected where quota.hasWindowQuota {
                if seen.insert(quota.accountKey).inserted {
                    result.append(quota)
                }
            }
            return result
        }()
        let hasAnyDetectedWindowQuota = !allDetectedWindowQuotas.isEmpty
        let windowByKey = Dictionary(
            windowDetected.map { ($0.accountKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        let hidePersonalInfo = settings.hidePersonalInfo
        let candidates: [MenuBarCandidate] = {
            var seen = Set<String>()
            var rows: [MenuBarCandidate] = []
            for key in effectiveSelectedKeys where seen.insert(key).inserted {
                let quota = windowByKey[key]
                let displayName = quota?.displayTitle(in: detected, hidePersonalInfo: hidePersonalInfo)
                    ?? PersonalInfoRedaction.displayName(
                        forAccountKey: key,
                        profiles: store.accountProfiles,
                        hidePersonalInfo: hidePersonalInfo
                    )
                rows.append(MenuBarCandidate(
                    key: key,
                    displayName: displayName,
                    quota: quota,
                    isSelected: true
                ))
            }
            for quota in windowDetected where seen.insert(quota.accountKey).inserted {
                rows.append(MenuBarCandidate(
                    key: quota.accountKey,
                    displayName: quota.displayTitle(in: detected, hidePersonalInfo: hidePersonalInfo),
                    quota: quota,
                    isSelected: false
                ))
            }
            return rows
        }()

        let selectedCandidates = candidates.filter(\.isSelected)
        let unselectedCandidates = candidates.filter { !$0.isSelected }
        let selectedCount = effectiveSelectedKeys.count
        let activeSelectedCount = effectiveSelectedKeys.filter { windowByKey[$0] != nil }.count
        let atMenuBarCapacity = selectedCount >= QuotaDisplaySettings.maxStatusBarProviders
        let inlineUnselectedLimit = atMenuBarCapacity ? 0 : Self.maxInlineUnselectedMenuBarCandidates
        let overflowUnselectedCount = max(0, unselectedCandidates.count - inlineUnselectedLimit)
        let visibleUnselectedCandidates = showAllMenuBarCandidates
            ? unselectedCandidates
            : Array(unselectedCandidates.prefix(inlineUnselectedLimit))

        let supplementaryCandidates = visibleDetected.filter {
            !$0.metrics.isEmpty && !shownStatusBarKeys.contains($0.accountKey)
        }
        let supplementaryByKey = Dictionary(
            supplementaryCandidates.map { ($0.accountKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let enabledSupplementary: [ProviderQuota] = settings.hasCustomized
            ? settings.todayCardProviderKeys.compactMap { supplementaryByKey[$0] }
            : []
        let enabledKeySet = Set(enabledSupplementary.map(\.accountKey))
        let availableSupplementary = supplementaryCandidates.filter { !enabledKeySet.contains($0.accountKey) }
        let hiddenProviderItems = settings.hiddenProviderKeys.map { key in
            HiddenProviderItem(
                key: key,
                name: detectedByKey[key]?.displayTitle(in: detected, hidePersonalInfo: hidePersonalInfo)
                    ?? PersonalInfoRedaction.displayName(
                        forAccountKey: key,
                        profiles: store.accountProfiles,
                        hidePersonalInfo: hidePersonalInfo
                    )
            )
        }
        let visibleUnavailable = store.unavailableQuotaProviders.filter { !settings.isProviderHidden($0) }
        let preview = Self.previewQuotaMode(
            shownStatusBar: shownStatusBar,
            hasAnyDetectedWindowQuota: hasAnyDetectedWindowQuota,
            hasVisibleWindowQuota: !windowDetected.isEmpty,
            settings: settings,
            now: store.statusBarNow
        )
        let previewMode = preview.mode
        let previewTokens = store.snapshot.map { Fmt.tokens($0.today.tokens) } ?? "123.5K"
        let previewSpend = SpendBudgetFormatter.menuBarReadout(
            todaySpendUSD: store.snapshot?.today.estimatedCostUSD ?? 12.40,
            monthSpendUSD: store.snapshot?.period(.month).estimatedCostUSD ?? 64.20,
            settings: settings,
            currencyContext: store.currencyDisplayContext
        )
        let statusColorPreferences = StatusColorPreferences(
            highContrast: settings.highContrastStatusColors,
            overrides: settings.statusColorOverrides
        )

        return VStack(alignment: .leading, spacing: 16) {
            if let undoSnapshot = store.providerOrderUndoSnapshot {
                ProviderOrderUndoBanner(
                    snapshot: undoSnapshot,
                    onUndo: {
                        performSettingsMicroAction(reduceMotion: reduceMotion) {
                            store.undoLastProviderReorder()
                        }
                    },
                    onDismiss: {
                        performSettingsMicroAction(reduceMotion: reduceMotion) {
                            store.dismissProviderOrderUndoBanner()
                        }
                    },
                    onTimeout: { id in
                        performSettingsMicroAction(reduceMotion: reduceMotion) {
                            store.dismissProviderOrderUndoBanner(matchingID: id)
                        }
                    }
                )
            }

            SettingsGroupCard(L("MENU BAR"), isHighlighted: highlightedSection == .menuBar) {
                if settings.statusBarSourceMode == .autoLimiting {
                    autoLimitingHeaderBadge(colorScheme: colorScheme)
                } else if settings.statusBarSourceMode == .frontmostApp {
                    frontmostAppHeaderBadge(colorScheme: colorScheme)
                } else {
                    Text("\(selectedCount)/\(QuotaDisplaySettings.maxStatusBarProviders)")
                        .font(ZType.microMedium.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 1.5)
                        .background(
                            Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055),
                            in: Capsule()
                        )
                }
            } content: {
                QuotaSettingsPreviewWell(
                    statusBarState: store.statusBarState,
                    shownStatusBar: shownStatusBar,
                    hasAnyDetectedWindowQuota: hasAnyDetectedWindowQuota,
                    hasVisibleWindowQuota: !windowDetected.isEmpty,
                    settings: settings,
                    tokens: previewTokens,
                    spend: previewSpend,
                    reduceMotion: reduceMotion,
                    tooltip: styleTooltip(
                        mode: previewMode,
                        orientation: settings.quotaOrientation,
                        isSample: preview.isSample
                    )
                )

                CardHairline()

                menuBarSourceRow(reduceMotion: reduceMotion)

                CardHairline()

                HStack(alignment: .center, spacing: 8) {
                    Text(L("Quota"))
                        .font(ZType.rowTitle)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 4)
                    CapsuleSegmentedToggle(
                        leftTitle: L("Remaining"),
                        rightTitle: L("Used"),
                        isRightSelected: Binding(
                            get: { store.quotaSettings.quotaOrientation == .used },
                            set: { isUsed in
                                store.setStatusBarQuotaOrientation(isUsed ? .used : .remaining)
                            }
                        )
                    )
                }

                CardHairline()

                menuBarLayoutSection(settings: settings, shownCount: shownStatusBar.count)

                CardHairline()

                StatusBarReadoutComposer(
                    layout: settings.effectiveReadoutLayout,
                    reduceMotion: reduceMotion,
                    onSelectPreset: { store.setStatusBarReadoutMode($0) },
                    onUpdateLayout: { store.setStatusBarReadoutLayout($0) }
                )

                CardHairline()

                VStack(alignment: .leading, spacing: 6) {
                    Text(L("Reset time"))
                        .font(ZType.rowTitle)
                        .foregroundStyle(.primary)
                    CapsuleSegmentedPicker(
                        options: ResetTimeDisplayStyle.allCases,
                        title: { $0.shortTitle },
                        selection: Binding(
                            get: { store.quotaSettings.resetTimeDisplayStyle },
                            set: { store.setResetTimeDisplayStyle($0) }
                        ),
                        expandEqually: true
                    )
                    Text(L("Applies to menu bar, popover, and widgets"))
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                }

                CardHairline()

                statusColorsSection(settings: settings)

                CardHairline()

                defaultStyleRow(settings: settings)

                CardHairline()

                if settings.statusBarSourceMode == .autoLimiting {
                    autoLimitingContent(
                        allDetectedWindowQuotas: allDetectedWindowQuotas,
                        colorScheme: colorScheme,
                        reduceMotion: reduceMotion
                    )
                } else {
                    if settings.statusBarSourceMode == .frontmostApp {
                        frontmostAppFallbackNotice(colorScheme: colorScheme)
                    }
                    styleLegendStrip(
                        mode: previewMode,
                        orientation: settings.quotaOrientation,
                        isSample: preview.isSample,
                        shownCount: max(shownStatusBar.count, 1)
                    )

                    if candidates.isEmpty {
                        Text(
                            hasAnyDetectedWindowQuota
                                ? L("All quota providers hidden")
                                : L("No 5h/weekly quota detected")
                        )
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 2)
                    } else {
                        let visibleRows = selectedCandidates + visibleUnselectedCandidates
                        VStack(spacing: 4) {
                            ForEach(Array(visibleRows.enumerated()), id: \.element.id) { index, item in
                                if index > 0 {
                                    CardHairline()
                                }
                                menuBarRow(
                                    item: item,
                                    settings: settings,
                                    selectedKeys: effectiveSelectedKeys,
                                    selectedCount: selectedCount,
                                    activeSelectedCount: activeSelectedCount
                                )
                            }
                            if overflowUnselectedCount > 0 {
                                CardHairline()
                                menuBarOverflowButton(
                                    count: overflowUnselectedCount,
                                    atCapacity: atMenuBarCapacity
                                )
                            }
                            if settings.isStatusBarOrderCustomized(
                                detected: detected,
                                context: store.quotaDefaultContext
                            ) {
                                CardHairline()
                                restoreDefaultOrderRow()
                            }
                        }
                    }
                }
            }
            .id(SettingsSectionAnchor.menuBar.id)

            topBarSection(
                enabledSupplementary: enabledSupplementary,
                availableSupplementary: availableSupplementary,
                hasMenuBarQuotas: !shownStatusBar.isEmpty
            )
            .id(SettingsSectionAnchor.popoverHeader.id)

            if !hiddenProviderItems.isEmpty {
                hiddenProvidersSection(
                    items: hiddenProviderItems,
                    detectedByKey: detectedByKey
                )
                .id(SettingsSectionAnchor.hiddenProviders.id)
            }
        }
        .statusColorPreferences(statusColorPreferences)
        .onChange(of: availableSupplementary.isEmpty) { isEmpty in
            if isEmpty {
                showAvailableTopBarProviders = false
            }
        }
        .onChange(of: settings.hiddenProviderKeys.isEmpty) { isEmpty in
            if isEmpty {
                showHiddenProviders = false
            }
        }
    }

    private func defaultStyleRow(settings: QuotaDisplaySettings) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(L("Default style"))
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                Text(L("Used for new providers and empty widgets"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 6)
            StatusBarStyleMenuButton(
                mode: .defaultStyle(
                    selectedStyle: settings.defaultProviderStyle,
                    onSelect: { chosen in
                        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                            store.setDefaultProviderStyle(chosen)
                        }
                    }
                )
            )
        }
        .hoverRowHighlight()
    }

    /// Language picker row synced across the main app and WidgetKit extension.
    private func languageSection() -> some View {
        SettingsLanguagePickerRow(
            title: L("Language"),
            subtitle: AppLanguage.hasEnvironmentOverride
                ? L("Overridden by ZMETER_LANG environment variable")
                : L("App & Widget synced · 8 languages"),
            selection: Binding(
                get: { store.quotaSettings.appLanguage },
                set: { store.setAppLanguage($0) }
            ),
            isOverridden: AppLanguage.hasEnvironmentOverride,
            detectedSystemLanguage: AppLanguage.resolvedSystemLanguage(),
            activeLanguage: AppLanguage.activeLanguage()
        )
    }

    private func refreshCadenceSection() -> some View {
        let cadenceFootnote = L(
            "Auto: 1 min on power, 3 min on battery (3× slower when idle, 30 min in Low Power Mode or thermal pressure)"
        )
        return VStack(alignment: .leading, spacing: 6) {
            SettingsMenuPickerRow(
                title: L("Refresh"),
                selection: Binding(
                    get: { store.quotaSettings.refreshInterval },
                    set: { store.setRefreshInterval($0) }
                ),
                footnote: cadenceFootnote
            ) {
                ForEach(RefreshInterval.allCases) { interval in
                    Text(interval.displayTitle()).tag(interval)
                }
            }

            if let reason = store.autoRefreshConstraintReason {
                let warningColor = ZColor.warning(for: colorScheme)
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: reason.settingsSymbolName)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(warningColor)
                        .padding(.top, 1)
                        .accessibilityHidden(true)
                    Text(reason.settingsNoticeText())
                        .font(ZType.microMedium)
                        .foregroundStyle(warningColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    warningColor.opacity(colorScheme == .dark ? 0.14 : 0.10),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(warningColor.opacity(colorScheme == .dark ? 0.28 : 0.22), lineWidth: 0.5)
                }
            }
        }
    }

    private func providerStatusChecksSection() -> some View {
        SettingsToggleRow(
            title: L("Provider status checks"),
            subtitle: L("Show outage badges for tracked providers"),
            isOn: Binding(
                get: { store.quotaSettings.providerStatusChecksEnabled },
                set: { store.setProviderStatusChecksEnabled($0) }
            ),
            subtitleBehavior: .singleLineTail
        )
    }

    private func hidePersonalInfoSection() -> some View {
        SettingsToggleRow(
            title: L("Hide personal info"),
            subtitle: L("Mask account names, plan tiers, projects, Git branches, folder paths, and desktop widgets"),
            isOn: Binding(
                get: { store.quotaSettings.hidePersonalInfo },
                set: { store.setHidePersonalInfo($0) }
            )
        )
    }

    private func diagnosticsFooterSection(visibleUnavailable: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 6) {
                Text(L("Subscriptions are detected automatically."))
                    .font(ZType.micro)
                    .foregroundStyle(Color.secondary.opacity(0.82))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                HStack(spacing: 6) {
                    diagnosticsFooterButton(iconName: "doc.text", title: L("Open Logs")) {
                        store.openLogs()
                    }
                    diagnosticsFooterButton(iconName: "doc.on.clipboard", title: L("Copy Diagnostics")) {
                        store.copyDiagnostics()
                    }
                }
            }
            if store.quotaHealth.hasFailure {
                Text(store.quotaHealth.failureSummary())
                    .font(ZType.micro)
                    .foregroundStyle(ZColor.warning(for: colorScheme))
                    .lineLimit(2)
            }
            if !visibleUnavailable.isEmpty {
                Text(Self.unavailableProvidersFooter(visibleUnavailable))
                    .font(ZType.micro)
                    .foregroundStyle(Color.secondary.opacity(0.76))
            }
            if !visibleUnavailable.isEmpty || store.quotaHealth.hasFailure {
                Text(L("Check CLI login or open logs for details"))
                    .font(ZType.micro)
                    .foregroundStyle(Color.secondary.opacity(0.76))
            }
        }
    }

    private func diagnosticsFooterButton(
        iconName: String,
        title: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: iconName)
                    .font(.system(size: 9, weight: .medium))
                Text(title)
                    .font(ZType.microSemibold)
                    .lineLimit(1)
            }
            .foregroundStyle(.primary)
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(HoverPillButtonStyle(
            horizontalPadding: 6,
            verticalPadding: 2.5,
            cornerRadius: 5,
            baseOpacity: 0.08
        ))
    }

    private func portablePreferencesSection() -> some View {
        let hasStagedImport = store.stagedPortablePreferencesImport != nil
        let hasErrorNotice = store.portablePreferencesNotice?.kind == .error
        let isHighlighted = highlightedSection == .portablePreferences
        let shouldAutoExpand = hasStagedImport || hasErrorNotice || isHighlighted
        let expandedBinding = Binding<Bool>(
            get: { portablePreferencesExpandedOverride ?? shouldAutoExpand },
            set: { portablePreferencesExpandedOverride = $0 }
        )

        return SettingsGroupCard(
            L("PORTABLE PREFERENCES"),
            isHighlighted: isHighlighted,
            isExpanded: expandedBinding
        ) {
            Text(L("Versioned JSON"))
                .font(ZType.micro)
                .foregroundStyle(hasErrorNotice ? ZColor.warning(for: colorScheme) : .secondary)
                .lineLimit(1)
        } content: {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Display & subscriptions"))
                        .font(ZType.rowTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(L("Excludes Keychain keys and local paths"))
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                portablePreferencesButtons()
            }
            .hoverRowHighlight()

            if let preview = store.stagedPortablePreferencesImport {
                portablePreferencesPreviewCard(preview)
                    .transition(ZMotion.shouldReduce(reduceMotion) ? .identity : .opacity)
            }

            if let notice = store.portablePreferencesNotice {
                portablePreferencesNoticeStrip(notice)
                    .transition(ZMotion.shouldReduce(reduceMotion) ? .identity : .opacity)
            }
        }
        .animation(ZMotion.state(reduceMotion: reduceMotion), value: store.stagedPortablePreferencesImport)
        .animation(ZMotion.state(reduceMotion: reduceMotion), value: store.portablePreferencesNotice)
        .onChange(of: shouldAutoExpand) { autoExpand in
            if autoExpand {
                portablePreferencesExpandedOverride = true
            }
        }
    }

    private func portablePreferencesPreviewCard(
        _ preview: PortablePreferencesImportPreview
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            portablePreferencesPreviewHeader(fileName: preview.fileName)

            VStack(alignment: .leading, spacing: 3) {
                Text(preview.settingsChangeSummary())
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(preview.subscriptionsSummary())
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let warning = preview.emptySubscriptionsWarning() {
                portablePreferencesEmptySubsWarning(warning)
            }

            ForEach(preview.securityWarnings(), id: \.self) { warning in
                portablePreferencesEmptySubsWarning(warning)
            }

            portablePreferencesPreviewActions()
        }
        .padding(10)
        .background(
            colorScheme == .dark
                ? Color.black.opacity(0.28)
                : Color.primary.opacity(0.04),
            in: shape
        )
        .overlay {
            shape.strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.09),
                lineWidth: 0.5
            )
        }
    }

    private func portablePreferencesPreviewHeader(fileName: String) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Image(systemName: "doc.text")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.accentColor)
            Text(String(format: L("Ready to import %@"), fileName))
                .font(ZType.rowTitleBold)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Button {
                store.cancelStagedPortablePreferencesImport()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
            }
            .buttonStyle(ChromeIconButtonStyle())
            .accessibleIconButton(L("Dismiss"))
        }
    }

    private func portablePreferencesPreviewActions() -> some View {
        HStack(alignment: .center, spacing: 6) {
            Spacer(minLength: 0)
            Button {
                store.cancelStagedPortablePreferencesImport()
            } label: {
                Text(L("Cancel"))
                    .font(ZType.microMedium)
                    .foregroundStyle(.primary)
            }
            .buttonStyle(
                HoverPillButtonStyle(
                    horizontalPadding: 10,
                    verticalPadding: 4,
                    cornerRadius: 999,
                    baseOpacity: 0.10
                )
            )

            Button {
                _ = store.applyStagedPortablePreferencesImport()
            } label: {
                Text(L("Apply Import"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.accentColor, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private func portablePreferencesEmptySubsWarning(_ message: String) -> some View {
        let warningColor = ZColor.warning(for: colorScheme)
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(warningColor)
                .padding(.top, 1)
            Text(message)
                .font(ZType.micro)
                .foregroundStyle(warningColor)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(warningColor.opacity(colorScheme == .dark ? 0.14 : 0.10), in: shape)
        .overlay {
            shape.strokeBorder(
                warningColor.opacity(colorScheme == .dark ? 0.30 : 0.24),
                lineWidth: 0.5
            )
        }
    }

    private func portablePreferencesButtons() -> some View {
        HStack(spacing: 6) {
            Button {
                store.exportPortablePreferences()
            } label: {
                Text(L("Export…"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(.primary)
            }
            .buttonStyle(
                HoverPillButtonStyle(
                    horizontalPadding: 9,
                    verticalPadding: 3.5,
                    cornerRadius: 999,
                    baseOpacity: 0.10
                )
            )

            Button {
                store.importPortablePreferences()
            } label: {
                Text(L("Import…"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(.primary)
            }
            .buttonStyle(
                HoverPillButtonStyle(
                    horizontalPadding: 9,
                    verticalPadding: 3.5,
                    cornerRadius: 999,
                    baseOpacity: 0.10
                )
            )
        }
        .fixedSize()
    }

    private func portablePreferencesNoticeStrip(_ notice: Store.PortablePreferencesNotice) -> some View {
        let tone: SettingsInlineNoticeTone = switch notice.kind {
        case .success:
            .positive
        case .info, .warning:
            .warning
        case .error:
            .critical
        }
        let iconName = switch notice.kind {
        case .success:
            "checkmark.circle.fill"
        case .info:
            "info.circle.fill"
        case .warning:
            "exclamationmark.triangle.fill"
        case .error:
            "exclamationmark.circle.fill"
        }
        return SettingsInlineNoticeStrip(
            tone: tone,
            iconName: iconName,
            title: notice.message,
            statusColors: store.quotaSettings.statusColors
        ) { tint in
            if notice.canUndo, store.canUndoPortablePreferencesImport {
                SettingsNoticePillButton(
                    title: L("Undo"),
                    font: ZType.microSemibold,
                    foreground: tint,
                    verticalPadding: 2,
                    baseOpacity: 0.12
                ) {
                    store.undoLastPortablePreferencesImport()
                }
            }
            BannerDismissButton {
                store.dismissPortablePreferencesNotice()
            }
        }
    }

    private func launchAtLoginSection() -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsToggleRow(
                title: L("Launch at Login"),
                isOn: Binding(
                    get: { store.launchAtLogin },
                    set: { _ in
                        let toggle = { store.toggleLaunchAtLogin() }
                        if let anim = ZMotion.state(reduceMotion: reduceMotion) {
                            withAnimation(anim, toggle)
                        } else {
                            toggle()
                        }
                    }
                )
            )

            switch store.launchAtLoginState {
            case .enabled, .disabled:
                EmptyView()
            case .requiresApproval:
                launchAtLoginApprovalStrip()
                    .transition(ZMotion.shouldReduce(reduceMotion) ? .identity : .opacity)
            case let .failed(message):
                launchAtLoginFailureStrip(message: message)
                    .transition(ZMotion.shouldReduce(reduceMotion) ? .identity : .opacity)
            }
        }
        .animation(ZMotion.state(reduceMotion: reduceMotion), value: store.launchAtLoginState)
    }

    private func launchAtLoginApprovalStrip() -> some View {
        SettingsInlineNoticeStrip(
            tone: .warning,
            iconName: "exclamationmark.triangle.fill",
            title: L("Approval required in System Settings › Login Items"),
            layout: .stacked,
            statusColors: store.quotaSettings.statusColors
        ) {
            SettingsNoticePillButton(title: L("Open Login Items")) {
                store.openLoginItemsSettings()
            }
            Spacer(minLength: 0)
        }
    }

    private func launchAtLoginFailureStrip(message: String) -> some View {
        SettingsInlineNoticeStrip(
            tone: .critical,
            iconName: "exclamationmark.triangle.fill",
            title: L("Launch at Login failed"),
            detail: message,
            layout: .stacked,
            statusColors: store.quotaSettings.statusColors
        ) {
            SettingsNoticePillButton(title: L("Retry")) {
                performSettingsMicroAction(reduceMotion: reduceMotion) {
                    store.toggleLaunchAtLogin()
                }
            }
            SettingsNoticePillButton(title: L("Open Login Items")) {
                store.openLoginItemsSettings()
            }
            Spacer(minLength: 4)
            SettingsNoticePillButton(
                title: L("Dismiss"),
                foreground: .secondary,
                baseOpacity: 0.06
            ) {
                performSettingsMicroAction(reduceMotion: reduceMotion) {
                    store.dismissLaunchAtLoginError()
                }
            }
        }
    }

    private enum EffectiveLegendState: Equatable {
        case uniform(StatusBarProviderStyle)
        case mixed
    }

    private func providersAndKeysSection() -> some View {
        ProvidersAndKeysSectionView()
    }

    private func styleLegendStrip(
        mode: StatusBarQuotaMode,
        orientation: StatusBarQuotaOrientation,
        isSample: Bool,
        shownCount: Int
    ) -> some View {
        let state: EffectiveLegendState = {
            if isSample || mode.items.isEmpty {
                return .uniform(mode.placeholderStyle)
            }
            if mode.hasMixedStyles {
                return .mixed
            }
            return .uniform(mode.items[0].style)
        }()
        let orderSuffix: String = shownCount > 1
            ? (prefersChinese ? " · 按下方顺序" : " · in list order")
            : ""
        return ZStack(alignment: .leading) {
            ForEach(StatusBarProviderStyle.allCases) { candidate in
                HStack(alignment: .center, spacing: 5) {
                    if candidate.quotaStyle == .bars {
                        HStack(alignment: .bottom, spacing: 1.5) {
                            RoundedRectangle(cornerRadius: 0.8)
                                .fill(Color.secondary)
                                .frame(width: 2.5, height: 9)
                            RoundedRectangle(cornerRadius: 0.8)
                                .fill(Color.secondary.opacity(0.65))
                                .frame(width: 2.5, height: 6)
                        }
                        .frame(width: 11, height: 10, alignment: .center)
                    } else {
                        Image(systemName: "circle.circle")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 11, alignment: .center)
                    }
                    Text(candidate.legend(orientation: orientation) + orderSuffix)
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .opacity(state == .uniform(candidate) ? 1 : 0)
            }

            HStack(alignment: .center, spacing: 5) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 11, alignment: .center)
                Text(L("Mixed styles legend") + orderSuffix)
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .opacity(state == .mixed ? 1 : 0)
        }
        .frame(maxWidth: .infinity, minHeight: 16, maxHeight: 16, alignment: .leading)
        .animation(ZMotion.micro(reduceMotion: reduceMotion), value: state)
    }

    private func styleTooltip(
        mode: StatusBarQuotaMode,
        orientation: StatusBarQuotaOrientation,
        isSample: Bool
    ) -> String {
        if isSample || mode.items.isEmpty {
            return mode.placeholderStyle.legend(orientation: orientation)
        }
        let allQuotas = store.quotas
        let hidePersonalInfo = store.quotaSettings.hidePersonalInfo
        if let uniform = mode.uniformStyle {
            let legend = uniform.legend(orientation: orientation)
            guard mode.items.count > 1 else { return legend }
            let names = mode.items
                .map { $0.quota.displayTitle(in: allQuotas, hidePersonalInfo: hidePersonalInfo) }
                .joined(separator: " → ")
            let orderLabel = prefersChinese ? "从左到右：\(names)" : "Left to right: \(names)"
            return "\(legend)\n\(orderLabel)"
        }
        let labeledNames = mode.items.map { item in
            let styleName = item.style.shortTitle
            let title = item.quota.displayTitle(in: allQuotas, hidePersonalInfo: hidePersonalInfo)
            return prefersChinese
                ? "\(title)（\(styleName)）"
                : "\(title) (\(styleName))"
        }.joined(separator: " → ")
        let orderLine = prefersChinese ? "从左到右：\(labeledNames)" : "Left to right: \(labeledNames)"

        var groups: [(style: StatusBarProviderStyle, providers: [String])] = []
        for item in mode.items {
            let title = item.quota.displayTitle(in: allQuotas, hidePersonalInfo: hidePersonalInfo)
            if let idx = groups.firstIndex(where: { $0.style == item.style }) {
                groups[idx].providers.append(title)
            } else {
                groups.append((style: item.style, providers: [title]))
            }
        }
        let sep = prefersChinese ? "：" : ": "
        let detailLines = groups.map { group in
            "\(group.providers.joined(separator: " / "))\(sep)\(group.style.legend(orientation: orientation))"
        }
        return ([orderLine] + detailLines).joined(separator: "\n")
    }

    enum ReorderDirection {
        case moveUp
        case moveDown
    }

    struct MenuBarRowAccessibilityInfo: Equatable {
        let label: String
        let value: String
        let hint: String
        let isSelected: Bool
    }

    struct RestoreSectionExpansion: Equatable {
        let expandMenuBarCandidates: Bool
        let expandAvailableTopBarProviders: Bool
    }

    static func previewQuotaMode(
        shownStatusBar: [ProviderQuota],
        hasAnyDetectedWindowQuota: Bool,
        hasVisibleWindowQuota: Bool,
        settings: QuotaDisplaySettings,
        now: Date
    ) -> (mode: StatusBarQuotaMode, isSample: Bool) {
        if shownStatusBar.isEmpty {
            if hasAnyDetectedWindowQuota, !hasVisibleWindowQuota {
                return (
                    StatusBarQuotaMode(items: [], placeholderStyle: settings.defaultProviderStyle),
                    false
                )
            }
            return (
                StatusBarQuotaMode(
                    items: samplePreviewQuotas(now: now).map {
                        StatusBarQuotaItem(quota: $0, style: settings.defaultProviderStyle)
                    },
                    placeholderStyle: settings.defaultProviderStyle
                ),
                true
            )
        }
        return (
            StatusBarQuotaMode.resolve(
                from: shownStatusBar,
                settings: settings,
                now: now
            ),
            false
        )
    }

    static func restoreSectionExpansion(
        restoredKeys: [String],
        detectedByKey: [String: ProviderQuota],
        shownStatusBarKeys: Set<String>
    ) -> RestoreSectionExpansion {
        var expandMenuBar = false
        var expandTopBar = false
        for rawKey in restoredKeys {
            let key = QuotaParser.canonicalKey(for: rawKey)
            guard !key.isEmpty, !shownStatusBarKeys.contains(key), let quota = detectedByKey[key] else {
                continue
            }
            if quota.hasWindowQuota {
                expandMenuBar = true
            } else if !quota.metrics.isEmpty {
                expandTopBar = true
            }
        }
        return RestoreSectionExpansion(
            expandMenuBarCandidates: expandMenuBar,
            expandAvailableTopBarProviders: expandTopBar
        )
    }

    static func reorderActionLabel(
        providerName: String,
        direction: ReorderDirection,
        chinese: Bool = prefersChinese
    ) -> String {
        let action = L(direction == .moveUp ? "Move up" : "Move down", chinese: chinese)
        return "\(action) \(providerName)"
    }

    static func hideActionLabel(providerName: String, chinese: Bool = prefersChinese) -> String {
        "\(L("Hide", chinese: chinese)) \(providerName)"
    }

    static func unhideActionLabel(providerName: String, chinese: Bool = prefersChinese) -> String {
        "\(L("Restore", chinese: chinese)) \(providerName)"
    }

    static func moreMenuBarCandidatesLabel(
        count: Int,
        atCapacity: Bool,
        chinese: Bool = prefersChinese
    ) -> String {
        if atCapacity {
            return chinese ? "其余 \(count) 项可用" : "\(count) more available"
        }
        return chinese ? "展开其余 \(count) 项" : "Show \(count) more"
    }

    static func topBarSummaryLabel(
        enabledCount: Int,
        availableCount: Int,
        hasMenuBarQuotas: Bool,
        chinese: Bool = prefersChinese
    ) -> String {
        if enabledCount > 0, availableCount > 0 {
            return chinese ? "可选 +\(availableCount)" : "+\(availableCount) more"
        }
        if enabledCount > 0 {
            return chinese ? "已开启 \(enabledCount)" : "\(enabledCount) active"
        }
        if availableCount > 0 {
            return chinese ? "\(availableCount) 项可选" : "\(availableCount) available"
        }
        return hasMenuBarQuotas
            ? L("All in menu bar", chinese: chinese)
            : L("None available", chinese: chinese)
    }

    static func hiddenProvidersLabel(count: Int, chinese: Bool = prefersChinese) -> String {
        chinese ? "已隐藏 \(count) 项" : "\(count) hidden"
    }

    static func unavailableProvidersFooter(
        _ providers: [String],
        chinese: Bool = prefersChinese
    ) -> String {
        let list = providers.joined(separator: " · ")
        let status = L("live quota unavailable", chinese: chinese)
        return chinese ? "\(list)：\(status)" : "\(list): \(status)"
    }

    static func menuBarRowAccessibility(
        providerName: String,
        subtitle: String,
        isSelected: Bool,
        cannotDeselect: Bool,
        atCapacity: Bool,
        chinese: Bool = prefersChinese
    ) -> MenuBarRowAccessibilityInfo {
        let hint: String = if cannotDeselect {
            L("Keep 1–3 providers in menu bar", chinese: chinese)
        } else if atCapacity {
            L("Max 3", chinese: chinese)
        } else {
            ""
        }
        return MenuBarRowAccessibilityInfo(
            label: providerName,
            value: subtitle,
            hint: hint,
            isSelected: isSelected
        )
    }

    private func menuBarRow(
        item: MenuBarCandidate,
        settings: QuotaDisplaySettings,
        selectedKeys: [String],
        selectedCount: Int,
        activeSelectedCount: Int
    ) -> some View {
        let selectedIndex = selectedKeys.firstIndex(of: item.key)
        let isOnlySelected = item.isSelected && selectedCount <= QuotaDisplaySettings.minStatusBarProviders
        let isLastActive = item.isSelected && item.quota != nil && activeSelectedCount <= 1
        let cannotDeselect = isOnlySelected || isLastActive
        let atCapacity = !item.isSelected && selectedCount >= QuotaDisplaySettings.maxStatusBarProviders
        let subtitle = windowSubtitle(for: item.quota, orientation: settings.quotaOrientation)
        let rowA11y = Self.menuBarRowAccessibility(
            providerName: item.displayName,
            subtitle: subtitle,
            isSelected: item.isSelected,
            cannotDeselect: cannotDeselect,
            atCapacity: atCapacity
        )

        let canReorder = item.isSelected && selectedCount > 1
        return HStack(alignment: .center, spacing: 7) {
            if canReorder { ProviderDragHandle() }
            menuBarRowSelectionButton(
                item: item, subtitle: subtitle, rowA11y: rowA11y, cannotDeselect: cannotDeselect, atCapacity: atCapacity
            )
            menuBarRowTrailingControls(
                item: item, settings: settings, selectedIndex: selectedIndex,
                selectedCount: selectedCount, atCapacity: atCapacity
            )
        }
        .hoverRowHighlight()
        .providerReorderable(
            enabled: canReorder, section: .menuBar, key: item.key, dropTargetKey: $dropTargetMenuBarKey
        ) { sourceKey in
            guard selectedKeys.contains(sourceKey) else { return false }
            performSettingsMicroAction(reduceMotion: reduceMotion) {
                store.moveStatusBarProvider(sourceKey, toPositionOf: item.key)
            }
            return true
        }
        .contextMenu { hideProviderContextMenuItem(key: item.key) }
    }

    private func menuBarRowSelectionButton(
        item: MenuBarCandidate,
        subtitle: String,
        rowA11y: MenuBarRowAccessibilityInfo,
        cannotDeselect: Bool,
        atCapacity: Bool
    ) -> some View {
        Button {
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                store.toggleStatusBarProvider(item.key)
            }
        } label: {
            HStack(alignment: .center, spacing: 7) {
                Image(systemName: item.isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13))
                    .foregroundStyle(
                        item.isSelected
                            ? Color.accentColor
                            : Color.secondary.opacity(atCapacity ? 0.35 : 0.7)
                    )
                providerMonogramBadge(
                    QuotaParser.monogram(forProvider: item.key),
                    isSelected: item.isSelected,
                    atCapacity: atCapacity
                )
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.displayName)
                        .font(item.isSelected ? ZType.rowTitleBold : ZType.rowTitle)
                        .foregroundStyle(atCapacity ? .secondary : .primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(ZType.micro.monospacedDigit())
                        .foregroundStyle(item.quota == nil ? ZColor.warning(for: colorScheme) : Color.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(cannotDeselect || atCapacity)
        .help(rowA11y.hint)
        .accessibilityLabel(rowA11y.label)
        .accessibilityValue(rowA11y.value)
        .accessibilityHint(rowA11y.hint)
        .accessibilityAddTraits(rowA11y.isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    private func providerMonogramBadge(
        _ monogram: String,
        isSelected: Bool,
        atCapacity: Bool
    ) -> some View {
        let fillOpacity: Double = colorScheme == .dark
            ? (isSelected ? 0.13 : 0.08)
            : (isSelected ? 0.085 : 0.055)
        let borderOpacity: Double = colorScheme == .dark ? 0.15 : 0.10
        return Text(monogram)
            .font(.system(size: 9.5, weight: .bold, design: .rounded))
            .foregroundStyle(atCapacity ? .secondary : .primary)
            .frame(width: 18, height: 18)
            .background(
                Color.primary.opacity(fillOpacity),
                in: RoundedRectangle(cornerRadius: 4.5, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .strokeBorder(Color.primary.opacity(borderOpacity), lineWidth: 0.5)
            }
            .accessibilityHidden(true)
    }

    private func menuBarRowTrailingControls(
        item: MenuBarCandidate,
        settings: QuotaDisplaySettings,
        selectedIndex: Int?,
        selectedCount: Int,
        atCapacity: Bool
    ) -> some View {
        HStack(alignment: .center, spacing: 4) {
            if item.isSelected {
                StatusBarReadoutMenuButton(
                    providerName: item.displayName,
                    customLayout: settings.customReadoutLayout(forProvider: item.key),
                    globalLayout: settings.effectiveReadoutLayout,
                    onSelect: { chosen in
                        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                            store.setStatusBarProviderReadoutLayout(chosen, forProvider: item.key)
                        }
                    }
                )
                StatusBarStyleMenuButton(
                    mode: .providerOverride(
                        providerName: item.displayName,
                        customStyle: settings.customStyle(forProvider: item.key),
                        defaultStyle: settings.defaultProviderStyle,
                        onSelect: { chosen in
                            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                                store.setStatusBarProviderStyle(chosen, forProvider: item.key)
                            }
                        }
                    )
                )
            }

            if let quota = item.quota, !quota.metrics.isEmpty {
                providerVisibleRowsButton(quota: quota, displayName: item.displayName, settings: settings)
            }

            if atCapacity {
                Text(L("Max 3"))
                    .font(ZType.micro)
                    .foregroundStyle(Color.secondary.opacity(0.75))
                    .accessibilityHidden(true)
            } else if let idx = selectedIndex, selectedCount > 1 {
                menuBarReorderButtons(item: item, index: idx, selectedCount: selectedCount)
            }

            hideProviderButton(key: item.key, displayName: item.displayName)
        }
    }

    private func menuBarOverflowButton(count: Int, atCapacity: Bool) -> some View {
        Button {
            performSettingsMicroAction(reduceMotion: reduceMotion) {
                showAllMenuBarCandidates.toggle()
            }
        } label: {
            HStack(alignment: .center, spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(showAllMenuBarCandidates ? 90 : 0))
                Text(
                    showAllMenuBarCandidates
                        ? L("Show less")
                        : Self.moreMenuBarCandidatesLabel(count: count, atCapacity: atCapacity)
                )
                .font(ZType.microMedium.monospacedDigit())
                .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .frame(height: 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverRowHighlight()
    }

    private func menuBarReorderButtons(
        item: MenuBarCandidate,
        index: Int,
        selectedCount: Int
    ) -> some View {
        let upDisabled = index == 0
        let downDisabled = index == selectedCount - 1
        return HStack(spacing: 2) {
            Button {
                let move = { store.moveStatusBarProvider(item.key, offset: -1) }
                if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                    withAnimation(anim, move)
                } else {
                    move()
                }
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(upDisabled ? Color.secondary.opacity(colorScheme == .dark ? 0.38 : 0.32) : Color
                        .secondary)
            }
            .buttonStyle(
                HoverPillButtonStyle(
                    horizontalPadding: 4,
                    verticalPadding: 3,
                    cornerRadius: 4,
                    baseOpacity: upDisabled ? 0.02 : 0.06
                )
            )
            .disabled(upDisabled)
            .accessibleIconButton(Self.reorderActionLabel(providerName: item.displayName, direction: .moveUp))

            Button {
                let move = { store.moveStatusBarProvider(item.key, offset: 1) }
                if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                    withAnimation(anim, move)
                } else {
                    move()
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(downDisabled ? Color.secondary.opacity(colorScheme == .dark ? 0.38 : 0.32) : Color
                        .secondary)
            }
            .buttonStyle(
                HoverPillButtonStyle(
                    horizontalPadding: 4,
                    verticalPadding: 3,
                    cornerRadius: 4,
                    baseOpacity: downDisabled ? 0.02 : 0.06
                )
            )
            .disabled(downDisabled)
            .accessibleIconButton(Self.reorderActionLabel(providerName: item.displayName, direction: .moveDown))
        }
    }

    private func topBarSection(
        enabledSupplementary: [ProviderQuota],
        availableSupplementary: [ProviderQuota],
        hasMenuBarQuotas: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            popoverOverviewSettingsSection()

            if enabledSupplementary.isEmpty, availableSupplementary.isEmpty {
                topBarEmptyHeader(hasMenuBarQuotas: hasMenuBarQuotas)
            } else if enabledSupplementary.isEmpty {
                topBarCollapsedOnlySection(
                    availableSupplementary: availableSupplementary,
                    hasMenuBarQuotas: hasMenuBarQuotas
                )
            } else {
                topBarActiveSection(
                    enabledSupplementary: enabledSupplementary,
                    availableSupplementary: availableSupplementary,
                    hasMenuBarQuotas: hasMenuBarQuotas
                )
            }
        }
    }

    private func topBarEmptyHeader(hasMenuBarQuotas: Bool) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text(L("POPOVER HEADER"))
                .font(ZType.microSemibold)
                .tracking(ZType.sectionTracking)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(Self.topBarSummaryLabel(
                enabledCount: 0,
                availableCount: 0,
                hasMenuBarQuotas: hasMenuBarQuotas
            ))
            .font(ZType.micro)
            .foregroundStyle(Color.secondary.opacity(0.85))
            .lineLimit(1)
        }
        .padding(.horizontal, 4)
        .frame(height: 18)
    }

    @ViewBuilder
    private func topBarCollapsedOnlySection(
        availableSupplementary: [ProviderQuota],
        hasMenuBarQuotas: Bool
    ) -> some View {
        let badgeTitle = showAvailableTopBarProviders
            ? L("Collapse")
            : Self.topBarSummaryLabel(
                enabledCount: 0,
                availableCount: availableSupplementary.count,
                hasMenuBarQuotas: hasMenuBarQuotas
            )
        if showAvailableTopBarProviders {
            SettingsGroupCard(L("POPOVER HEADER")) {
                topBarToggleMoreButton(title: badgeTitle)
            } content: {
                VStack(spacing: 4) {
                    ForEach(Array(availableSupplementary.enumerated()), id: \.element.id) { index, quota in
                        if index > 0 { CardHairline() }
                        todayCardRow(quota: quota, isOptedIn: false)
                    }
                }
            }
        } else {
            HStack(alignment: .center, spacing: 6) {
                Text(L("POPOVER HEADER"))
                    .font(ZType.microSemibold)
                    .tracking(ZType.sectionTracking)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                topBarToggleMoreButton(title: badgeTitle)
            }
            .padding(.horizontal, 4)
            .frame(height: 18)
        }
    }

    @ViewBuilder
    private func topBarActiveSection(
        enabledSupplementary: [ProviderQuota],
        availableSupplementary: [ProviderQuota],
        hasMenuBarQuotas: Bool
    ) -> some View {
        let summaryTitle = Self.topBarSummaryLabel(
            enabledCount: enabledSupplementary.count,
            availableCount: availableSupplementary.count,
            hasMenuBarQuotas: hasMenuBarQuotas
        )
        SettingsGroupCard(L("POPOVER HEADER")) {
            if !availableSupplementary.isEmpty {
                topBarToggleMoreButton(title: showAvailableTopBarProviders ? L("Collapse") : summaryTitle)
            } else {
                topBarCountBadge(summaryTitle)
            }
        } content: {
            VStack(spacing: 4) {
                ForEach(Array(enabledSupplementary.enumerated()), id: \.element.id) { index, quota in
                    if index > 0 { CardHairline() }
                    todayCardRow(
                        quota: quota,
                        isOptedIn: true,
                        enabledIndex: index,
                        enabledCount: enabledSupplementary.count
                    )
                }
                if store.quotaSettings.isTodayCardOrderCustomized(
                    detected: store.quotas,
                    context: store.quotaDefaultContext
                ) {
                    CardHairline()
                    restoreDefaultOrderRow()
                }
            }

            if showAvailableTopBarProviders, !availableSupplementary.isEmpty {
                CardHairline()
                VStack(spacing: 4) {
                    ForEach(Array(availableSupplementary.enumerated()), id: \.element.id) { index, quota in
                        if index > 0 { CardHairline() }
                        todayCardRow(quota: quota, isOptedIn: false)
                    }
                }
            }
        }
    }

    private func topBarCountBadge(_ title: String) -> some View {
        Text(title)
            .font(ZType.microMedium.monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(
                Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055),
                in: Capsule()
            )
    }

    private func topBarToggleMoreButton(title: String) -> some View {
        Button {
            performSettingsMicroAction(reduceMotion: reduceMotion) {
                showAvailableTopBarProviders.toggle()
            }
        } label: {
            HStack(spacing: 3) {
                Text(title)
                    .font(ZType.microMedium.monospacedDigit())
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .rotationEffect(.degrees(showAvailableTopBarProviders ? 90 : 0))
            }
            .foregroundStyle(.secondary)
        }
        .buttonStyle(
            HoverPillButtonStyle(
                horizontalPadding: 6,
                verticalPadding: 1.5,
                cornerRadius: 99,
                baseOpacity: 0.07
            )
        )
    }

    private func hiddenProvidersSection(
        items: [HiddenProviderItem],
        detectedByKey: [String: ProviderQuota]
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Button {
                    performSettingsMicroAction(reduceMotion: reduceMotion) {
                        showHiddenProviders.toggle()
                    }
                } label: {
                    HStack(alignment: .center, spacing: 5) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Color.secondary.opacity(0.85))
                            .rotationEffect(.degrees(showHiddenProviders ? 90 : 0))
                        Text(Self.hiddenProvidersLabel(count: items.count))
                            .font(ZType.microMedium.monospacedDigit())
                            .foregroundStyle(Color.secondary.opacity(0.85))
                    }
                    .frame(height: 18)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                if showHiddenProviders, items.count > 1 {
                    restoreAllHiddenProvidersButton(items: items, detectedByKey: detectedByKey)
                }
            }
            .padding(.horizontal, 4)

            if showHiddenProviders {
                VStack(spacing: 4) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { CardHairline() }
                        hiddenProviderRow(item: item, detectedByKey: detectedByKey)
                    }
                }
                .cardSurface(.quiet, verticalPadding: 9)
            }
        }
    }

    private func restoreAllHiddenProvidersButton(
        items: [HiddenProviderItem],
        detectedByKey: [String: ProviderQuota]
    ) -> some View {
        Button {
            performSettingsMicroAction(reduceMotion: reduceMotion) {
                let keysToCheck = items.map(\.key)
                store.unhideAllQuotaProviders()
                applyRestoreExpansion(for: keysToCheck, detectedByKey: detectedByKey)
            }
        } label: {
            Text(L("Restore all"))
                .font(ZType.microMedium)
                .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(
            HoverPillButtonStyle(horizontalPadding: 6, verticalPadding: 1.5, cornerRadius: 99, baseOpacity: 0.08)
        )
    }

    private func hiddenProviderRow(
        item: HiddenProviderItem,
        detectedByKey: [String: ProviderQuota]
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(item.name)
                .font(ZType.captionMedium)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 6)
            Button {
                performSettingsMicroAction(reduceMotion: reduceMotion) {
                    store.unhideQuotaProvider(item.key)
                    applyRestoreExpansion(for: [item.key], detectedByKey: detectedByKey)
                }
            } label: {
                Text(L("Restore"))
                    .font(ZType.microMedium)
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(
                HoverPillButtonStyle(horizontalPadding: 6, verticalPadding: 1.5, cornerRadius: 99, baseOpacity: 0.08)
            )
            .accessibilityLabel(Self.unhideActionLabel(providerName: item.name))
        }
        .hoverRowHighlight()
    }

    private func applyRestoreExpansion(
        for restoredKeys: [String],
        detectedByKey: [String: ProviderQuota]
    ) {
        let expansion = Self.restoreSectionExpansion(
            restoredKeys: restoredKeys,
            detectedByKey: detectedByKey,
            shownStatusBarKeys: Set(store.statusBarQuotas.map(\.accountKey))
        )
        if expansion.expandMenuBarCandidates {
            showAllMenuBarCandidates = true
        }
        if expansion.expandAvailableTopBarProviders {
            showAvailableTopBarProviders = true
        }
    }

    private func hideProviderButton(key: String, displayName: String) -> some View {
        Button {
            performSettingsMicroAction(reduceMotion: reduceMotion) {
                store.hideQuotaProvider(key)
            }
        } label: {
            Image(systemName: "eye.slash")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color.secondary.opacity(0.75))
        }
        .buttonStyle(
            HoverPillButtonStyle(horizontalPadding: 4, verticalPadding: 3, cornerRadius: 4, baseOpacity: 0.04)
        )
        .accessibleIconButton(
            Self.hideActionLabel(providerName: displayName),
            hint: L("Stop tracking and hide")
        )
    }

    private func hideProviderContextMenuItem(key: String) -> some View {
        Button {
            performSettingsMicroAction(reduceMotion: reduceMotion) {
                store.hideQuotaProvider(key)
            }
        } label: {
            Label(L("Stop tracking and hide"), systemImage: "eye.slash")
        }
    }

    private func todayCardRow(
        quota: ProviderQuota,
        isOptedIn: Bool,
        enabledIndex: Int? = nil,
        enabledCount: Int = 0
    ) -> some View {
        let settings = store.quotaSettings
        let displayTitle = quota.displayTitle(in: store.quotas, hidePersonalInfo: settings.hidePersonalInfo)
        let canReorder = isOptedIn && enabledCount > 1
        let summaryText = settings.visibleMetrics(for: quota).isEmpty && !quota.metrics.isEmpty
            ? L("All rows hidden")
            : Self.metricsSummary(for: quota, orientation: settings.quotaOrientation)
        return HStack(alignment: .center, spacing: 8) {
            if canReorder { ProviderDragHandle() }
            VStack(alignment: .leading, spacing: 1) {
                Text(displayTitle).font(ZType.rowTitle).foregroundStyle(.primary).lineLimit(1)
                Text(summaryText)
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(Color.secondary.opacity(0.9))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 6)
            if !quota.metrics.isEmpty {
                providerVisibleRowsButton(quota: quota, displayName: displayTitle, settings: settings)
            }
            if canReorder, let idx = enabledIndex {
                TodayCardReorderButtons(providerName: displayTitle, index: idx, count: enabledCount) { offset in
                    performSettingsMicroAction(reduceMotion: reduceMotion) {
                        store.moveTodayCardProvider(quota.accountKey, offset: offset)
                    }
                }
            }
            hideProviderButton(key: quota.accountKey, displayName: displayTitle)
            Toggle(displayTitle, isOn: Binding(
                get: { isOptedIn },
                set: { _ in store.toggleTodayCardProvider(quota.accountKey) }
            ))
            .labelsHidden().toggleStyle(ZSwitchStyle()).fixedSize().accessibilityLabel(displayTitle)
        }
        .hoverRowHighlight()
        .providerReorderable(
            enabled: canReorder, section: .todayCard, key: quota.accountKey, dropTargetKey: $dropTargetTodayCardKey
        ) { sourceKey in
            guard store.quotaSettings.todayCardProviderKeys.contains(sourceKey) else { return false }
            performSettingsMicroAction(reduceMotion: reduceMotion) {
                store.moveTodayCardProvider(sourceKey, toPositionOf: quota.accountKey)
            }
            return true
        }
        .contextMenu { hideProviderContextMenuItem(key: quota.accountKey) }
    }

    private func windowSubtitle(
        for quota: ProviderQuota?,
        orientation: StatusBarQuotaOrientation
    ) -> String {
        guard let quota else { return L("Unavailable") }
        var parts: [String] = []
        if let sessionPct = QuotaOrientationFormatter.roundedPercent(
            fromRemaining: quota.sessionRemainingPercent,
            orientation: orientation
        ) {
            parts.append("5h \(sessionPct)%")
        }
        if let weeklyPct = QuotaOrientationFormatter.roundedPercent(
            fromRemaining: quota.weeklyRemainingPercent,
            orientation: orientation
        ) {
            parts.append((prefersChinese ? "周 " : "weekly ") + "\(weeklyPct)%")
        }
        return parts.joined(separator: " · ")
    }

    static func metricsSummary(
        for quota: ProviderQuota,
        orientation: StatusBarQuotaOrientation,
        chinese: Bool = prefersChinese
    ) -> String {
        quota.metrics.compactMap { metric in
            if let label = metric.remainingLabel, !label.isEmpty {
                return "\(metric.label) \(label)"
            }
            if let labeled = QuotaOrientationFormatter.labeledPercent(
                fromRemaining: metric.remainingPercent,
                orientation: orientation,
                chinese: chinese
            ) {
                return "\(metric.label) \(labeled)"
            }
            return nil
        }.joined(separator: " · ")
    }

    fileprivate static func samplePreviewQuotas(now: Date) -> [ProviderQuota] {
        [
            ProviderQuota(
                provider: "Sample",
                plan: "",
                sessionRemainingPercent: 75,
                sessionResetsAt: now.addingTimeInterval(4 * 3600 + 20 * 60),
                weeklyRemainingPercent: 45,
                weeklyResetsAt: now.addingTimeInterval(2 * 86400),
                metrics: []
            )
        ]
    }
}

private struct QuotaSettingsPreviewWell: View {
    @ObservedObject var statusBarState: StatusBarState
    @Environment(\.colorScheme) private var colorScheme
    let shownStatusBar: [ProviderQuota]
    let hasAnyDetectedWindowQuota: Bool
    let hasVisibleWindowQuota: Bool
    let settings: QuotaDisplaySettings
    let tokens: String
    let spend: String
    let reduceMotion: Bool
    let tooltip: String

    var body: some View {
        let referenceDate = statusBarState.content.paceReferenceDate
        let previewNow = referenceDate == .distantPast ? Date() : referenceDate
        let preview = QuotaSettingsView.previewQuotaMode(
            shownStatusBar: shownStatusBar,
            hasAnyDetectedWindowQuota: hasAnyDetectedWindowQuota,
            hasVisibleWindowQuota: hasVisibleWindowQuota,
            settings: settings,
            now: previewNow
        )
        let useLiveMode = settings.statusBarSourceMode != .pinned && !statusBarState.content.mode.items.isEmpty
        let mode: StatusBarQuotaMode = useLiveMode ? statusBarState.content.mode : preview.mode
        let isSample = preview.isSample
        let effectiveLayout = settings.effectiveReadoutLayout
        let evaluationContext = StatusBarTokenEvaluationContext(
            tokens: tokens,
            spend: spend,
            quotaOrientation: settings.quotaOrientation,
            resetTimeDisplayStyle: settings.resetTimeDisplayStyle,
            paceSchedule: settings.paceSchedule,
            now: previewNow
        )
        let resolution = settings.statusBarLayoutMode.resolve(
            shownCount: mode.items.count,
            sourceMode: settings.statusBarSourceMode,
            readoutLayout: effectiveLayout
        )
        let readout = StatusBarView.readoutText(
            mode: mode,
            readoutLayout: effectiveLayout,
            providerReadoutLayouts: settings.providerReadoutLayouts,
            context: evaluationContext
        )
        let statusColorPreferences = StatusColorPreferences(
            highContrast: settings.highContrastStatusColors,
            overrides: settings.statusColorOverrides
        )
        let stripShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Menu bar preview"))
                .font(ZType.microMedium)
                .foregroundStyle(.secondary)
            HStack {
                Spacer(minLength: 0)
                previewContent(
                    mode: mode,
                    resolution: resolution,
                    readout: readout,
                    statusColorPreferences: statusColorPreferences,
                    now: previewNow
                )
                Spacer(minLength: 0)
            }
            .frame(minHeight: 26, alignment: .center)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.03),
            in: stripShape
        )
        .overlay {
            stripShape.strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.07),
                lineWidth: 0.5
            )
        }
        .statusColorPreferences(statusColorPreferences)
        .opacity(isSample ? 0.5 : 1.0)
        .animation(ZMotion.micro(reduceMotion: reduceMotion), value: mode)
        .animation(ZMotion.micro(reduceMotion: reduceMotion), value: settings.statusBarLayoutMode)
        .animation(ZMotion.micro(reduceMotion: reduceMotion), value: settings.effectiveReadoutLayout)
        .animation(ZMotion.micro(reduceMotion: reduceMotion), value: settings.providerReadoutLayouts)
        .animation(ZMotion.micro(reduceMotion: reduceMotion), value: settings.quotaOrientation)
        .animation(ZMotion.micro(reduceMotion: reduceMotion), value: settings.resetTimeDisplayStyle)
        .animation(ZMotion.micro(reduceMotion: reduceMotion), value: statusColorPreferences)
        .help(tooltip)
    }
}

private extension QuotaSettingsPreviewWell {
    func makeEvaluationContext(now previewNow: Date) -> StatusBarTokenEvaluationContext {
        StatusBarTokenEvaluationContext(
            tokens: tokens,
            spend: spend,
            quotaOrientation: settings.quotaOrientation,
            resetTimeDisplayStyle: settings.resetTimeDisplayStyle,
            paceSchedule: settings.paceSchedule,
            now: previewNow
        )
    }

    @ViewBuilder
    func previewContent(
        mode: StatusBarQuotaMode,
        resolution: StatusBarLayoutResolution,
        readout: String?,
        statusColorPreferences: StatusColorPreferences,
        now previewNow: Date
    ) -> some View {
        let stackedRows = StatusBarView.stackedRowReadouts(
            mode: mode,
            layoutMode: resolution.effectiveMode,
            readoutLayout: settings.effectiveReadoutLayout,
            providerReadoutLayouts: settings.providerReadoutLayouts,
            context: makeEvaluationContext(now: previewNow)
        )
        if resolution.effectiveMode == .separateItems, mode.items.count > 1 {
            separateItemsPreview(
                mode: mode,
                statusColorPreferences: statusColorPreferences,
                now: previewNow
            )
        } else if resolution.effectiveMode == .mergedStacked,
                  let stackedRows,
                  stackedRows.count == 2,
                  mode.items.count == 2
        {
            stackedPreview(
                mode: mode,
                stackedRows: stackedRows,
                statusColorPreferences: statusColorPreferences,
                now: previewNow
            )
        } else {
            mergedPreview(
                mode: mode,
                readout: readout,
                statusColorPreferences: statusColorPreferences,
                now: previewNow
            )
        }
    }

    func separateItemsPreview(
        mode: StatusBarQuotaMode,
        statusColorPreferences: StatusColorPreferences,
        now previewNow: Date
    ) -> some View {
        let evalContext = makeEvaluationContext(now: previewNow)
        return HStack(alignment: .center, spacing: 6) {
            ForEach(Array(mode.items.enumerated()), id: \.element.id) { index, item in
                let singleMode = StatusBarQuotaMode(
                    items: [item], placeholderStyle: mode.placeholderStyle,
                    quotaOrientation: mode.quotaOrientation, paceSchedule: mode.paceSchedule
                )
                let itemBaseLayout = StatusBarView.resolvedLayout(
                    for: item, baseLayout: settings.effectiveReadoutLayout,
                    providerLayouts: settings.providerReadoutLayouts
                )
                let effectiveItemLayout = StatusBarContent.separateItemReadoutLayout(
                    for: itemBaseLayout, includeGlobalReadout: index == 0
                )
                let itemReadout = StatusBarView.evaluateLayout(effectiveItemLayout, item: item, context: evalContext)
                MetricWell(horizontalPadding: 6, verticalPadding: 4, cornerRadius: 6) {
                    HStack(alignment: .center, spacing: 4) {
                        if effectiveItemLayout.includesGauge || itemReadout == nil {
                            StatusBarQuotaGauge(
                                mode: singleMode, quotaOrientation: settings.quotaOrientation,
                                paceSchedule: settings.paceSchedule, now: previewNow,
                                showMonogramForSingleItem: true, statusColorPreferences: statusColorPreferences
                            )
                        }
                        if let itemReadout {
                            Text(itemReadout)
                                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                    }
                    .frame(minHeight: 18, maxHeight: 18, alignment: .center)
                }
            }
        }
    }

    func stackedPreview(
        mode: StatusBarQuotaMode,
        stackedRows: [String],
        statusColorPreferences: StatusColorPreferences,
        now previewNow: Date
    ) -> some View {
        let gauge = StatusBarQuotaGauge(
            mode: mode,
            showsStaleBadge: false,
            quotaOrientation: settings.quotaOrientation,
            paceSchedule: settings.paceSchedule,
            now: previewNow,
            layoutMode: .mergedStacked,
            statusColorPreferences: statusColorPreferences
        )
        return MetricWell(horizontalPadding: 7, verticalPadding: 3, cornerRadius: 6) {
            VStack(alignment: .leading, spacing: 0.5) {
                ForEach(Array(zip(mode.items, stackedRows).enumerated()), id: \.element.0.id) { _, pair in
                    let rowLayout = StatusBarView.resolvedLayout(
                        for: pair.0,
                        baseLayout: settings.effectiveReadoutLayout,
                        providerLayouts: settings.providerReadoutLayouts
                    )
                    HStack(alignment: .center, spacing: 3) {
                        if rowLayout.includesGauge {
                            gauge.stackedRowGauge(for: pair.0)
                        }
                        Text(pair.1)
                            .font(.system(size: 9, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .frame(height: StatusBarQuotaGauge.stackedRowHeight, alignment: .center)
                }
            }
            .frame(minWidth: 56, minHeight: 20, maxHeight: 20, alignment: .center)
        }
    }

    func mergedPreview(
        mode: StatusBarQuotaMode,
        readout: String?,
        statusColorPreferences: StatusColorPreferences,
        now previewNow: Date
    ) -> some View {
        let activeLayout = StatusBarView.resolvedLayout(
            for: mode.items.first,
            baseLayout: settings.effectiveReadoutLayout,
            providerLayouts: settings.providerReadoutLayouts
        )
        return MetricWell(horizontalPadding: 7, verticalPadding: 4, cornerRadius: 6) {
            HStack(alignment: .center, spacing: 4) {
                if activeLayout.includesGauge || readout == nil {
                    StatusBarQuotaGauge(
                        mode: mode,
                        quotaOrientation: settings.quotaOrientation,
                        paceSchedule: settings.paceSchedule,
                        now: previewNow,
                        layoutMode: .mergedHorizontal,
                        statusColorPreferences: statusColorPreferences
                    )
                }
                if let readout {
                    Text(readout)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
            .frame(minWidth: 56, minHeight: 18, maxHeight: 18, alignment: .center)
        }
    }
}

@MainActor
private func renderStyleGlyphImage(
    for style: StatusBarProviderStyle,
    colorScheme: ColorScheme,
    colorSchemeContrast: ColorSchemeContrast = .standard,
    statusColorPreferences: StatusColorPreferences = .default
) -> NSImage? {
    let renderer = ImageRenderer(
        content: StatusBarStyleGlyph(
            style: style,
            highContrastStatusColors: statusColorPreferences.highContrast,
            statusColorOverrides: statusColorPreferences.overrides,
            contrastOverride: colorSchemeContrast
        )
        .foregroundStyle(.primary)
        .environment(\.colorScheme, colorScheme)
        .statusColorPreferences(statusColorPreferences)
    )
    renderer.scale = 2
    guard let image = renderer.nsImage else { return nil }
    image.size = NSSize(width: 12, height: 12)
    return image
}

private struct StatusBarStyleMenuButton: View {
    enum Mode {
        case defaultStyle(
            selectedStyle: StatusBarProviderStyle,
            onSelect: (StatusBarProviderStyle) -> Void
        )
        case providerOverride(
            providerName: String,
            customStyle: StatusBarProviderStyle?,
            defaultStyle: StatusBarProviderStyle,
            onSelect: (StatusBarProviderStyle?) -> Void
        )

        var isProviderOverride: Bool {
            if case .providerOverride = self { return true }
            return false
        }
    }

    let mode: Mode

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.statusColorPreferences) private var statusColorPreferences

    private var isProviderOverride: Bool { mode.isProviderOverride }

    private var effectiveStyle: StatusBarProviderStyle {
        switch mode {
        case let .defaultStyle(selectedStyle, _):
            selectedStyle
        case let .providerOverride(_, customStyle, defaultStyle, _):
            customStyle ?? defaultStyle
        }
    }

    private var selectedOption: StatusBarProviderStyle? {
        switch mode {
        case let .defaultStyle(selectedStyle, _):
            selectedStyle
        case let .providerOverride(_, customStyle, _, _):
            customStyle
        }
    }

    private var pillLabel: String {
        switch mode {
        case let .defaultStyle(selectedStyle, _):
            selectedStyle.menuTitle
        case let .providerOverride(_, customStyle, defaultStyle, _):
            customStyle?.shortTitle ?? String(format: L("Default · %@"), defaultStyle.shortTitle)
        }
    }

    private var tooltipText: String {
        switch mode {
        case let .defaultStyle(selectedStyle, _):
            "\(L("Default style")): \(selectedStyle.menuTitle)"
        case let .providerOverride(providerName, _, _, _):
            prefersChinese
                ? "\(providerName)：\(effectiveStyle.menuTitle)"
                : "\(providerName): \(effectiveStyle.menuTitle)"
        }
    }

    var body: some View {
        let tooltip = tooltipText

        NativeMenuPill(
            items: { menuItems() },
            yOffset: 4,
            animateHover: true,
            capsuleHitShape: true,
            accessibilityLabel: tooltip,
            label: { hovering in
                HStack(alignment: .center, spacing: isProviderOverride ? 4 : 5) {
                    StatusBarStyleGlyph(style: effectiveStyle)
                        .foregroundStyle(.primary)
                    Text(pillLabel)
                        .font(ZType.microMedium)
                        .foregroundStyle(isProviderOverride && !hovering ? Color.secondary : Color.primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 6.5, weight: .semibold))
                        .foregroundStyle(Color.secondary.opacity(isProviderOverride ? 0.75 : 0.8))
                }
                .padding(.horizontal, isProviderOverride ? 7 : 8)
                .frame(height: isProviderOverride ? 20 : 22, alignment: .center)
                .background(pillFillColor(hovering: hovering), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(pillBorderColor(hovering: hovering), lineWidth: 0.5)
                }
            }
        )
        .fixedSize()
        .help(tooltip)
    }

    private func pillFillColor(hovering: Bool) -> Color {
        let opacity: Double = switch (colorScheme == .dark, isProviderOverride) {
        case (true, false): hovering ? 0.14 : 0.09
        case (true, true): hovering ? 0.13 : 0.08
        case (false, _): hovering ? 0.09 : 0.055
        }
        return Color.primary.opacity(opacity)
    }

    private func pillBorderColor(hovering: Bool) -> Color {
        let opacity: Double = switch (colorScheme == .dark, isProviderOverride) {
        case (true, false): hovering ? 0.18 : 0.11
        case (true, true): hovering ? 0.16 : 0.09
        case (false, false): hovering ? 0.13 : 0.08
        case (false, true): hovering ? 0.12 : 0.07
        }
        return Color.primary.opacity(opacity)
    }

    @MainActor
    private func menuItems() -> [NativeMenuItem] {
        var items: [NativeMenuItem] = []
        if case let .providerOverride(_, customStyle, defaultStyle, onSelect) = mode {
            items = [
                NativeMenuItem(
                    title: String(format: L("Use Default (%@)"), defaultStyle.shortTitle),
                    isSelected: customStyle == nil,
                    image: renderStyleGlyphImage(
                        for: defaultStyle,
                        colorScheme: colorScheme,
                        colorSchemeContrast: colorSchemeContrast,
                        statusColorPreferences: statusColorPreferences
                    )
                ) {
                    onSelect(nil)
                },
                .separator
            ]
        }
        items.append(contentsOf: StatusBarProviderStyle.allCases.map { option in
            NativeMenuItem(
                title: option.menuTitle,
                isSelected: selectedOption == option,
                image: renderStyleGlyphImage(
                    for: option,
                    colorScheme: colorScheme,
                    colorSchemeContrast: colorSchemeContrast,
                    statusColorPreferences: statusColorPreferences
                )
            ) {
                switch mode {
                case let .defaultStyle(_, onSelect): onSelect(option)
                case let .providerOverride(_, _, _, onSelect): onSelect(option)
                }
            }
        })
        return items
    }
}

/// Equatable snapshot of the only store inputs that affect Settings search results.
struct SettingsSearchInputSnapshot: Equatable, Sendable {
    struct CustomProviderInput: Equatable, Sendable {
        let key: String
        let displayName: String
    }

    struct DetectedQuotaInput: Equatable, Sendable {
        let canonicalKey: String
        let provider: String
        let accountKey: String
    }

    let trimmedQuery: String
    let hasHiddenProviders: Bool
    let chinese: Bool
    let customProviders: [CustomProviderInput]
    let nonCatalogDetectedQuotas: [DetectedQuotaInput]

    init(
        trimmedQuery: String,
        hasHiddenProviders: Bool,
        chinese: Bool,
        customProviders: [CustomProviderEntry],
        detectedQuotas: [ProviderQuota]
    ) {
        self.trimmedQuery = trimmedQuery
        self.hasHiddenProviders = hasHiddenProviders
        self.chinese = chinese
        self.customProviders = customProviders.map {
            CustomProviderInput(key: $0.key, displayName: $0.displayName)
        }
        let catalogKeys = SettingsSearchIndex.catalogKeys
        nonCatalogDetectedQuotas = detectedQuotas.compactMap { quota in
            guard !catalogKeys.contains(quota.canonicalKey) else { return nil }
            return DetectedQuotaInput(
                canonicalKey: quota.canonicalKey,
                provider: quota.provider,
                accountKey: quota.accountKey
            )
        }
    }
}

/// Isolates Settings search evaluation behind `EquatableView` so unrelated
/// `SettingsStore` and `QuotaStore` mutations skip re-running `SettingsSearchIndex.search`.
private struct QuotaSettingsSearchContentView: View, Equatable {
    let input: SettingsSearchInputSnapshot
    let customProviders: [CustomProviderEntry]
    let detectedQuotas: [ProviderQuota]
    let onSearchEvaluation: (@MainActor () -> Void)?
    let onSelect: (SettingsSearchResult) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.input == rhs.input
    }

    var body: some View {
        onSearchEvaluation?()
        let results = SettingsSearchIndex.search(
            query: input.trimmedQuery,
            customProviders: customProviders,
            detectedQuotas: detectedQuotas,
            hasHiddenProviders: input.hasHiddenProviders,
            chinese: input.chinese
        )
        return SettingsSearchResultsView(results: results, onSelect: onSelect)
    }
}
